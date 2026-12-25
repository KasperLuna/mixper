import XCTest
import AVFoundation
import GRDB
@testable import FitnessPlaylistApp

/// Task 7: BS.1770 gated integrated loudness + true peak, and the capped gain
/// policy. The two gain-formula tests are the brief's, verbatim.
final class LoudnessTests: XCTestCase {

    // MARK: - Gain policy (brief Step 1, verbatim)

    func testGainFormulaCapsAtCeiling() {
        let r = GainPolicy.appliedGain(integratedLUFS: -28, truePeakDBTP: -2.0)
        XCTAssertEqual(r.gainDB, 0.5, accuracy: 0.01)        // ceiling −1.5 − TP(−2.0) = 0.5, not 12
        XCTAssertTrue(r.peakLimited); XCTAssertEqual(r.shortfallLU, 11.5, accuracy: 0.01)
    }

    func testGainFormulaUncapped() {
        let r = GainPolicy.appliedGain(integratedLUFS: -20, truePeakDBTP: -6)
        XCTAssertEqual(r.gainDB, 4.0, accuracy: 0.01); XCTAssertFalse(r.peakLimited)
    }

    // MARK: - Analyzer identity

    func testAnalyzerVersionIsPinned() {
        XCTAssertEqual(LoudnessAnalyzer().analyzerVersion, "bs1770-swift-v1")
    }

    // MARK: - Known-tone loudness

    /// Derivation of the expected value (BS.1770, mono/stereo weights = 1):
    ///
    /// - A 1 kHz sine of peak amplitude `A`, identical in both channels, has
    ///   mean square `A²/2` per channel.
    /// - K-weighting = high-shelf ∘ RLB high-pass. With per-rate coefficients
    ///   derived below, the combined magnitude at 1 kHz is ≈ +0.663 dB, so
    ///   `|H(1k)|² ≈ 1.164` (48 kHz: shelf +0.667 dB, RLB −0.004 dB;
    ///   44.1 kHz is within 0.02 dB).
    /// - Channel-weighted sum of mean squares: `Σ = 2·(A²/2)·|H|² = A²·1.164`.
    /// - Gated loudness = `−0.691 + 10·log10(Σ)`
    ///   `= 20·log10(A) + 10·log10(1.164) − 0.691 ≈ 20·log10(A) − 0.029 LUFS`.
    /// - For `A = 0.1` (−20 dBFS peak) the reference is ≈ **−20.03 LUFS**.
    ///   A constant tone keeps every 400 ms block within 10 LU of the ungated
    ///   mean, so both gates pass and integrated equals this value.
    func testKnownToneMeasuresExpectedLUFS() throws {
        let referenceLUFS = 20 * log10(0.1) - 0.029 // ≈ −20.03
        for sampleRate in [48_000.0, 44_100.0] {
            let analyzer = LoudnessAnalyzer()
            let buffers = try stereoBuffers(
                sampleRate: sampleRate,
                seconds: 2.0,
                chunkFrames: 4_096
            ) { frame in
                Float(0.1 * sin(2 * .pi * 1_000 * Double(frame) / sampleRate))
            }
            for buffer in buffers {
                try analyzer.consume(pcm: buffer, sampleRate: sampleRate)
            }
            let result = try analyzer.finish()
            XCTAssertEqual(
                result.integratedLUFS,
                referenceLUFS,
                accuracy: 0.5,
                "1 kHz tone at \(sampleRate) Hz should measure ≈ \(referenceLUFS) LUFS"
            )
        }
    }

    // MARK: - Digital silence

    /// Digital silence has no block above the −70 LUFS absolute gate, so the
    /// integrated loudness is undefined. The analyzer reports −∞ (never NaN);
    /// the gain policy maps a non-finite measurement to unity gain so nothing
    /// unmeasurable ever becomes an infinite boost.
    func testDigitalSilenceIsUnmeasurableAndGainIsUnity() throws {
        let sampleRate = 48_000.0
        let analyzer = LoudnessAnalyzer()
        let buffers = try stereoBuffers(sampleRate: sampleRate, seconds: 1.0, chunkFrames: 4_096) { _ in 0 }
        for buffer in buffers {
            try analyzer.consume(pcm: buffer, sampleRate: sampleRate)
        }
        let result = try analyzer.finish()
        XCTAssertFalse(result.integratedLUFS.isFinite)
        XCTAssertFalse(result.integratedLUFS.isNaN)
        XCTAssertFalse(result.truePeakDBTP.isFinite)
        XCTAssertFalse(result.truePeakDBTP.isNaN)

        let gain = GainPolicy.appliedGain(
            integratedLUFS: result.integratedLUFS,
            truePeakDBTP: result.truePeakDBTP
        )
        XCTAssertEqual(gain.gainDB, 0, "silence must not be boosted")
        XCTAssertFalse(gain.peakLimited)
        XCTAssertEqual(gain.shortfallLU, 0)
        XCTAssertFalse(gain.gainDB.isNaN)
    }

    // MARK: - True peak

    /// A sine at fs/4 offset by 45° lands every sample at ±A/√2 while the true
    /// (inter-sample) peak is A: sample peak ≈ −9.03 dBFS, true peak ≈ −6.02 dBTP
    /// for A = 0.5. The 4× windowed-sinc interpolator must recover the
    /// inter-sample peak: above the sample peak and within 0.5 dB of theory.
    func testTruePeakExceedsSamplePeakForIntersampleSignal() throws {
        let sampleRate = 48_000.0
        let amplitude = 0.5
        let analyzer = LoudnessAnalyzer()
        var samplePeak = 0.0
        let buffers = try monoBuffers(sampleRate: sampleRate, seconds: 0.5, chunkFrames: 4_096) { frame in
            let value = amplitude * sin(2 * .pi * (sampleRate / 4) * Double(frame) / sampleRate + .pi / 4)
            samplePeak = max(samplePeak, abs(value))
            return Float(value)
        }
        for buffer in buffers {
            try analyzer.consume(pcm: buffer, sampleRate: sampleRate)
        }
        let result = try analyzer.finish()

        let samplePeakDBTP = 20 * log10(samplePeak)
        let expectedTruePeakDBTP = 20 * log10(amplitude) // −6.02
        XCTAssertGreaterThan(result.truePeakDBTP, samplePeakDBTP + 2.0,
                             "inter-sample peak must rise above the sample peak")
        XCTAssertEqual(result.truePeakDBTP, expectedTruePeakDBTP, accuracy: 0.5)
    }

    func testTruePeakConsistentAcrossChunkBoundaries() throws {
        let sampleRate = 48_000.0
        let sample: (Int) -> Float = { frame in
            let t = Double(frame) / sampleRate
            return Float(0.4 * sin(2 * .pi * 997 * t) + 0.2 * sin(2 * .pi * 8_000 * t))
        }
        var results: [LoudnessResult] = []
        for chunkFrames in [AVAudioFrameCount(4_096), AVAudioFrameCount(257)] {
            let analyzer = LoudnessAnalyzer()
            let buffers = try monoBuffers(
                sampleRate: sampleRate,
                seconds: 0.75,
                chunkFrames: chunkFrames,
                sample: sample
            )
            for buffer in buffers {
                try analyzer.consume(pcm: buffer, sampleRate: sampleRate)
            }
            results.append(try analyzer.finish())
        }

        XCTAssertEqual(results[0].truePeakDBTP, results[1].truePeakDBTP, accuracy: 1e-6)
        XCTAssertEqual(results[0].integratedLUFS, results[1].integratedLUFS, accuracy: 1e-6)
    }

    // MARK: - Queue wiring: silence persists unity gain, never NaN

    func testSilentTrackPersistsUnityGainWithoutNaN() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistLoudness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let url = root.appendingPathComponent("silence.wav")
        try writeWAV(at: url, sampleRate: 48_000, channels: 2, frames: 96_000) { _ in 0 }
        let importer = Importer(store: store, libraryRoot: root)
        let track = try importer.importFile(at: url, mode: .reference)

        let queue = AnalysisQueue(
            store: store,
            libraryRoot: root,
            analyzerVersion: "loudness-silence-test",
            bpmDetectorFactory: { StationaryBPMDetector() },
            loudnessMeasurerFactory: { LoudnessAnalyzer() }
        )
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let row = try store.dbWriter.read { db in
            try Row.fetchOne(
                db,
                sql: """
                SELECT integrated_lufs, true_peak_dbtp, applied_gain_db,
                       peak_limited, loudness_shortfall_lu
                FROM audio_analysis WHERE content_sha256 = ?
                """,
                arguments: [track.contentSHA256]
            )
        }
        let stored = try XCTUnwrap(row)
        let integrated: Double? = stored["integrated_lufs"]
        let truePeak: Double? = stored["true_peak_dbtp"]
        let appliedGain: Double? = stored["applied_gain_db"]
        let peakLimited: Int? = stored["peak_limited"]
        XCTAssertNil(integrated, "unmeasurable loudness is stored as NULL")
        XCTAssertNil(truePeak)
        let gainValue = try XCTUnwrap(appliedGain)
        XCTAssertEqual(gainValue, 0, "silence keeps unity gain")
        XCTAssertFalse(gainValue.isNaN)
        XCTAssertEqual(peakLimited, 0)
    }

    // MARK: - Fixtures

    private struct StationaryBPMDetector: BPMDetecting {
        var analyzerVersion: String { "fixture-bpm" }
        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {}
        func finish() throws -> BPMResult {
            BPMResult(
                beats: [Beat(timeSeconds: 0.5, isDownbeat: true)],
                bpmDetected: 120,
                confidence: .high,
                octaveAmbiguous: false
            )
        }
    }

    private func monoBuffers(
        sampleRate: Double,
        seconds: Double,
        chunkFrames: AVAudioFrameCount,
        sample: (Int) -> Float
    ) throws -> [AVAudioPCMBuffer] {
        try buffers(sampleRate: sampleRate, seconds: seconds, channels: 1, chunkFrames: chunkFrames) { frame, _ in
            sample(frame)
        }
    }

    private func stereoBuffers(
        sampleRate: Double,
        seconds: Double,
        chunkFrames: AVAudioFrameCount,
        sample: (Int) -> Float
    ) throws -> [AVAudioPCMBuffer] {
        try buffers(sampleRate: sampleRate, seconds: seconds, channels: 2, chunkFrames: chunkFrames) { frame, _ in
            sample(frame)
        }
    }

    private func buffers(
        sampleRate: Double,
        seconds: Double,
        channels: AVAudioChannelCount,
        chunkFrames: AVAudioFrameCount,
        sample: (Int, Int) -> Float
    ) throws -> [AVAudioPCMBuffer] {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let totalFrames = Int((seconds * sampleRate).rounded())
        var result: [AVAudioPCMBuffer] = []
        var offset = 0
        while offset < totalFrames {
            let count = min(Int(chunkFrames), totalFrames - offset)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = AVAudioFrameCount(count)
            let channelData = try XCTUnwrap(buffer.floatChannelData)
            for channel in 0..<Int(channels) {
                for frame in 0..<count {
                    channelData[channel][frame] = sample(offset + frame, channel)
                }
            }
            result.append(buffer)
            offset += count
        }
        return result
    }

    private func writeWAV(
        at url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        frames: AVAudioFrameCount,
        sample: (Int) -> Float
    ) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channelData = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<Int(channels) {
            for frame in 0..<Int(frames) {
                channelData[channel][frame] = sample(frame)
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
    }
}
