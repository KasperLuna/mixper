import XCTest
import AVFoundation
@testable import FitnessPlaylistApp

/// Beat-grid + detector tests. The fake `BeatInferenceEngine` replaces only the
/// ONNX inference step: PCM synthesis, chunk accumulation, post-processing,
/// confidence bucketing, octave heuristics, snapping and quantization all run
/// the production code.
final class BPMTests: XCTestCase {
    private let sampleRate: Double = 44_100

    // MARK: - Fake inference seam

    /// Returns a fixed grid regardless of the PCM. Records the requested model
    /// so the `final0` retry policy can be asserted.
    private final class FixedGridEngine: BeatInferenceEngine {
        private let lock = NSLock()
        private let smallGrid: [Beat]
        private let finalGrid: [Beat]
        private var requestedModels: [BeatModel] = []

        init(small: [Beat], final: [Beat]? = nil) {
            self.smallGrid = small
            self.finalGrid = final ?? small
        }

        var models: [BeatModel] {
            lock.lock()
            defer { lock.unlock() }
            return requestedModels
        }

        func infer(_ request: BeatInferenceRequest) throws -> [Beat] {
            lock.lock()
            requestedModels.append(request.model)
            lock.unlock()
            switch request.model {
            case .small0: return smallGrid
            case .final0: return finalGrid
            }
        }
    }

    // MARK: - Synthetic click tracks

    /// Beat times for a constant-tempo click grid, `downbeatEvery` beats.
    private func clickGrid(
        bpm: Double,
        beats: Int,
        firstTime: Double = 0.5,
        downbeatEvery: Int = 4
    ) -> [Beat] {
        let interval = 60.0 / bpm
        return (0..<beats).map { index in
            Beat(
                timeSeconds: firstTime + Double(index) * interval,
                isDownbeat: index % downbeatEvery == 0
            )
        }
    }

    /// Mono float32 PCM with a short 1 kHz decaying burst at every supplied
    /// time. Split into small chunks so the detector's accumulator is exercised.
    private func synthesizeClicks(
        at times: [Double],
        duration: Double,
        chunkFrames: AVAudioFrameCount = 4_096
    ) throws -> [AVAudioPCMBuffer] {
        let totalFrames = Int((duration * sampleRate).rounded(.up))
        var samples = [Float](repeating: 0, count: totalFrames)
        let burstFrames = Int(0.005 * sampleRate)
        for time in times {
            let start = Int((time * sampleRate).rounded())
            for frame in 0..<burstFrames {
                let index = start + frame
                guard index >= 0 && index < totalFrames else { continue }
                let decay = 1.0 - Double(frame) / Double(burstFrames)
                let value = sin(2.0 * .pi * 1_000.0 * Double(frame) / sampleRate) * decay
                samples[index] += Float(value * 0.8)
            }
        }

        let format = try XCTUnwrap(
            AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        )
        var buffers: [AVAudioPCMBuffer] = []
        var offset = 0
        while offset < totalFrames {
            let count = min(Int(chunkFrames), totalFrames - offset)
            let buffer = try XCTUnwrap(
                AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            )
            buffer.frameLength = AVAudioFrameCount(count)
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            for frame in 0..<count {
                channel[frame] = samples[offset + frame]
            }
            buffers.append(buffer)
            offset += count
        }
        return buffers
    }

    private func run(
        _ detector: BeatThisBPMDetector,
        buffers: [AVAudioPCMBuffer],
        sampleRate: Double
    ) throws -> BPMResult {
        for buffer in buffers {
            try detector.consume(pcm: buffer, sampleRate: sampleRate)
        }
        return try detector.finish()
    }

    private func analysis(
        detected: Double,
        effective: Double? = nil,
        state: BPMState = .measured(confidence: .high)
    ) -> AudioAnalysis {
        AudioAnalysis(
            contentSHA256: "hash",
            analyzerVersion: "v1",
            bpmTag: nil,
            bpmDetected: detected,
            bpmEffective: effective ?? detected,
            bpmState: state,
            bpmLocked: false,
            octaveAmbiguous: false,
            integratedLUFS: nil,
            truePeakDBTP: nil,
            appliedGainDB: nil,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
    }

    // MARK: - Step 1 tests

    func testClickTrack128PostProcessingWithin2BPM() throws {
        let grid = clickGrid(bpm: 128, beats: 24)
        let buffers = try synthesizeClicks(
            at: grid.map(\.timeSeconds),
            duration: grid.last!.timeSeconds + 0.5
        )
        let engine = FixedGridEngine(small: grid)
        let detector = BeatThisBPMDetector(engine: engine, usesFinalOnLowConfidence: true)

        let result = try run(detector, buffers: buffers, sampleRate: sampleRate)

        XCTAssertGreaterThanOrEqual(result.bpmDetected, 126)
        XCTAssertLessThanOrEqual(result.bpmDetected, 130)
        XCTAssertNotEqual(result.confidence, .low)
        XCTAssertFalse(result.octaveAmbiguous, "steady 128 with silent off-beats is not ambiguous")
        XCTAssertEqual(engine.models, [.small0], "high-confidence first pass needs no retry")
    }

    func testHalfTimePatternFlaggedAmbiguousNeverFolded() throws {
        // Audio is 128 BPM; the fake detector reports every other click (64 BPM).
        // The omitted off-beat clicks carry energy, so the grid is ambiguous.
        let full = clickGrid(bpm: 128, beats: 24)
        let half = full.enumerated()
            .filter { $0.offset % 2 == 0 }
            .map { $0.element }
        let buffers = try synthesizeClicks(
            at: full.map(\.timeSeconds),
            duration: full.last!.timeSeconds + 0.5
        )
        let detector = BeatThisBPMDetector(engine: FixedGridEngine(small: half))

        let result = try run(detector, buffers: buffers, sampleRate: sampleRate)

        XCTAssertEqual(result.bpmDetected, 64, accuracy: 1.0, "bpmDetected is as-measured, never folded")
        XCTAssertTrue(result.octaveAmbiguous, "energy on the omitted 128 BPM off-beats flags ambiguity")

        // Manual x2 is explicit and moves only the effective value.
        var stored = analysis(detected: result.bpmDetected)
        BeatGrid.applyOctaveShift(&stored, factor: 2)
        XCTAssertEqual(stored.bpmDetected ?? 0, 64, accuracy: 0.001)
        XCTAssertEqual(stored.bpmEffective ?? 0, 128, accuracy: 0.001)
        XCTAssertFalse(stored.octaveAmbiguous)
    }

    func testNoBPMStateExcludesFromFixedBandFilter() {
        var stored = analysis(detected: 128, effective: 128)
        XCTAssertEqual(BeatGrid.fixedBandMatch(stored, targetBPM: 128), .exact)

        BeatGrid.markNoBPM(&stored)
        XCTAssertEqual(stored.bpmState, .noBPM)
        XCTAssertNil(stored.bpmEffective)
        XCTAssertFalse(BeatGrid.matchesFixedBand(stored, targetBPM: 128))
        XCTAssertNil(BeatGrid.fixedBandMatch(stored, targetBPM: 128))

        // Octave equivalents match but are surfaced as such, not as exact.
        let half = analysis(detected: 64, effective: 64)
        XCTAssertEqual(BeatGrid.fixedBandMatch(half, targetBPM: 128), .doubled)
        let double = analysis(detected: 256, effective: 256)
        XCTAssertEqual(BeatGrid.fixedBandMatch(double, targetBPM: 128), .halved)
    }

    func testStaleUnmeasuredRowWithDetectedValueDoesNotMatch() {
        let stale = analysis(detected: 128, effective: 128, state: .unmeasured)
        XCTAssertNil(BeatGrid.fixedBandMatch(stale, targetBPM: 128))
        XCTAssertFalse(BeatGrid.matchesFixedBand(stale, targetBPM: 128))
    }

    func testSnapAndQuantize() {
        let grid = clickGrid(bpm: 128, beats: 12, firstTime: 0.1)
        // Downbeats at 0.1, 1.975 (= 0.1 + 4 * 0.46875), 3.85.
        XCTAssertEqual(
            BeatGrid.snapToDownbeat(1.3, beats: grid),
            1.975,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            BeatGrid.snapToDownbeat(3.8, beats: grid),
            3.85,
            accuracy: 1e-9
        )
        // 4.0 s / (60/128) = 8.5333 -> nearest whole beat = 9 * 0.46875.
        XCTAssertEqual(
            BeatGrid.quantizeCrossfade(seconds: 4.0, beats: grid),
            4.21875,
            accuracy: 1e-9
        )
        XCTAssertEqual(BeatGrid.medianBPM(beats: grid), 128, accuracy: 1e-9)
        XCTAssertEqual(BeatGrid.medianBPM(beats: []), 0)
    }

    // MARK: - Additional coverage

    func testLowConfidenceRetriesWithFinal0() throws {
        // Erratic first-pass grid with no downbeats -> .low -> final0 pass.
        let erratic = [
            Beat(timeSeconds: 0.0, isDownbeat: false),
            Beat(timeSeconds: 0.3, isDownbeat: false),
            Beat(timeSeconds: 1.1, isDownbeat: false),
            Beat(timeSeconds: 1.3, isDownbeat: false),
            Beat(timeSeconds: 2.5, isDownbeat: false),
            Beat(timeSeconds: 2.7, isDownbeat: false),
            Beat(timeSeconds: 4.2, isDownbeat: false)
        ]
        let final = clickGrid(bpm: 128, beats: 16)
        let engine = FixedGridEngine(small: erratic, final: final)
        let detector = BeatThisBPMDetector(engine: engine, usesFinalOnLowConfidence: true)
        let buffers = try synthesizeClicks(
            at: final.map(\.timeSeconds),
            duration: final.last!.timeSeconds + 0.5
        )

        let result = try run(detector, buffers: buffers, sampleRate: sampleRate)

        XCTAssertEqual(engine.models, [.small0, .final0])
        XCTAssertEqual(result.bpmDetected, 128, accuracy: 1e-9)
        XCTAssertNotEqual(result.confidence, .low)
    }

    func testRetryDisabledSkipsFinal0() throws {
        let erratic = [
            Beat(timeSeconds: 0.0, isDownbeat: false),
            Beat(timeSeconds: 0.2, isDownbeat: false),
            Beat(timeSeconds: 1.4, isDownbeat: false),
            Beat(timeSeconds: 1.5, isDownbeat: false),
            Beat(timeSeconds: 3.3, isDownbeat: false),
            Beat(timeSeconds: 3.35, isDownbeat: false)
        ]
        let engine = FixedGridEngine(small: erratic)
        let detector = BeatThisBPMDetector(engine: engine, usesFinalOnLowConfidence: false)
        let buffers = try synthesizeClicks(at: [], duration: 4.0)

        let result = try run(detector, buffers: buffers, sampleRate: sampleRate)

        XCTAssertEqual(engine.models, [.small0])
        XCTAssertEqual(result.confidence, .low)
    }

    func testApplyOctaveShiftGuardsNoBPM() {
        var stored = analysis(detected: 128, effective: 128)
        BeatGrid.markNoBPM(&stored)
        BeatGrid.applyOctaveShift(&stored, factor: 2)
        XCTAssertEqual(stored.bpmState, .noBPM)
        XCTAssertNil(stored.bpmEffective)
        XCTAssertEqual(stored.bpmDetected, 128)
    }

    func testApplyOctaveShiftRejectsArbitraryFactor() {
        var stored = analysis(detected: 128, effective: 128)
        stored.octaveAmbiguous = true
        BeatGrid.applyOctaveShift(&stored, factor: 3)
        XCTAssertEqual(stored.bpmEffective ?? 0, 128, accuracy: 1e-9)
        XCTAssertEqual(stored.bpmDetected ?? 0, 128, accuracy: 1e-9)
        XCTAssertTrue(stored.octaveAmbiguous, "a rejected shift must not clear ambiguity")
    }

    func testLockEffectiveBPMOverridesNoBPM() {
        var stored = analysis(detected: 123.4, effective: 123.4)
        BeatGrid.markNoBPM(&stored)
        BeatGrid.lockEffectiveBPM(&stored, 90)
        XCTAssertEqual(stored.bpmEffective ?? 0, 90, accuracy: 1e-9)
        XCTAssertEqual(stored.bpmDetected ?? 0, 123.4, accuracy: 1e-9)
        XCTAssertEqual(stored.bpmState, .measured(confidence: .high))
    }

    func testMissingModelResourcesSurfaceNamedError() throws {
        let missingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-beat-models-\(UUID().uuidString)", isDirectory: true)
        let detector = BeatThisBPMDetector(
            engine: BeatThisONNXEngine(modelDirectory: missingDirectory)
        )
        let buffers = try synthesizeClicks(at: [], duration: 1.0)
        for buffer in buffers {
            XCTAssertNoThrow(try detector.consume(pcm: buffer, sampleRate: sampleRate))
        }
        XCTAssertThrowsError(try detector.finish()) { error in
            guard case .modelUnavailable? = error as? BeatInferenceError else {
                XCTFail("expected modelUnavailable, got \(error)")
                return
            }
        }
    }

    func testAnalyzerVersionPinsModelsAndRuntime() {
        let detector = BeatThisBPMDetector(engine: FixedGridEngine(small: []))
        XCTAssertEqual(
            detector.analyzerVersion,
            "beatthis-small0+final0-ort-1.24.2"
        )
    }

    func testONNXEngineReturnsBeatsForSmallAndFinalModels() throws {
        let grid = clickGrid(bpm: 120, beats: 12, firstTime: 0.5)
        let buffers = try synthesizeClicks(
            at: grid.map(\.timeSeconds),
            duration: 8.0
        )
        let samples = try XCTUnwrap(monoSamples(from: buffers))
        let engine = BeatThisONNXEngine()

        for model in [BeatModel.small0, .final0] {
            let beats = try engine.infer(
                BeatInferenceRequest(samples: samples, sampleRate: sampleRate, model: model)
            )
            XCTAssertGreaterThanOrEqual(beats.count, 8, "\(model) should emit a beat grid")
            XCTAssertEqual(
                BeatGrid.medianBPM(beats: beats),
                120,
                accuracy: 2.0,
                "\(model) should track the 120 BPM click grid"
            )
        }
    }

    func testONNXEngineFeedsRealDetectorEndToEnd() throws {
        let grid = clickGrid(bpm: 120, beats: 12, firstTime: 0.5)
        let buffers = try synthesizeClicks(
            at: grid.map(\.timeSeconds),
            duration: 8.0
        )
        let detector = BeatThisBPMDetector(
            engine: BeatThisONNXEngine(),
            usesFinalOnLowConfidence: false
        )

        let result = try run(detector, buffers: buffers, sampleRate: sampleRate)

        XCTAssertEqual(result.bpmDetected, 120, accuracy: 2.0)
        XCTAssertGreaterThanOrEqual(result.beats.count, 8)
    }

    private func monoSamples(from buffers: [AVAudioPCMBuffer]) -> [Float]? {
        var samples: [Float] = []
        for buffer in buffers {
            guard let channel = buffer.floatChannelData?[0] else { return nil }
            let count = Int(buffer.frameLength)
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
        }
        return samples
    }
}
