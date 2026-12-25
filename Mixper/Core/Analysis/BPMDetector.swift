import Foundation
import AVFoundation
import Accelerate

// MARK: - Inference seam

/// Which BeatThis! checkpoint to run. `small0` is the default first pass;
/// `final0` is the heavier accuracy pass used on low confidence.
enum BeatModel: String, Equatable {
    case small0
    case final0
}

/// One inference request. `samples` is mono float32 at `sampleRate`.
struct BeatInferenceRequest {
    var samples: [Float]
    var sampleRate: Double
    var model: BeatModel
}

/// The single seam that replaces ONNX inference in tests. Implementations
/// return beats (with downbeats) for the supplied mono PCM.
protocol BeatInferenceEngine {
    func infer(_ request: BeatInferenceRequest) throws -> [Beat]
}

enum BeatInferenceError: Error, Equatable {
    /// A bundled ONNX model resource could not be found.
    case modelUnavailable(String)
    /// Input audio could not be prepared for inference.
    case invalidInput(reason: String)
    /// ONNX Runtime failed while running a model.
    case inferenceFailed(String)
    /// The model returned an unexpected or invalid tensor.
    case invalidModelOutput(reason: String)
}

enum BPMDetectorError: Error, Equatable {
    case invalidSampleRate
    case sampleRateChanged
    case unsupportedPCMFormat
    case noAudioFrames
    case noUsableBeats
}

// MARK: - Detector

/// Accumulates the decoded track's mono samples chunk by chunk, runs BeatThis!
/// once (plus a `final0` retry on low confidence), then derives tempo,
/// confidence and octave ambiguity from the raw beat grid.
///
/// Memory: it retains mono float32 PCM for the whole track because BeatThis!
/// is a whole-track model — roughly 4 bytes x 44.1 kHz = **~10.6 MB per minute**
/// of audio (~53 MB for a 5-minute track). The queue decodes one track at a
/// time, so this is bounded per track and released when the detector is.
final class BeatThisBPMDetector: BPMDetecting {
    /// Pinned model identity. The ONNX Runtime version is part of the cache
    /// key so a runtime/model change invalidates prior analysis.
    var analyzerVersion: String {
        "beatthis-small0+final0-ort-\(BeatThisONNXEngine.runtimeVersion)"
    }

    private let engine: BeatInferenceEngine
    private let usesFinalOnLowConfidence: Bool

    private var samples: [Float] = []
    private var sampleRate: Double = 0
    private var didConsume = false

    init(
        engine: BeatInferenceEngine = BeatThisONNXEngine(),
        usesFinalOnLowConfidence: Bool = true
    ) {
        self.engine = engine
        self.usesFinalOnLowConfidence = usesFinalOnLowConfidence
    }

    func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {
        guard sampleRate > 0 else { throw BPMDetectorError.invalidSampleRate }
        if self.sampleRate == 0 {
            self.sampleRate = sampleRate
        } else if abs(self.sampleRate - sampleRate) > 0.001 {
            throw BPMDetectorError.sampleRateChanged
        }

        guard let mono = Self.monoSamples(from: pcm) else {
            throw BPMDetectorError.unsupportedPCMFormat
        }
        samples.append(contentsOf: mono)
        if pcm.frameLength > 0 { didConsume = true }
    }

    func finish() throws -> BPMResult {
        guard didConsume, !samples.isEmpty, sampleRate > 0 else {
            throw BPMDetectorError.noAudioFrames
        }

        let capturedSamples = samples
        let capturedRate = sampleRate
        func request(_ model: BeatModel) -> BeatInferenceRequest {
            BeatInferenceRequest(samples: capturedSamples, sampleRate: capturedRate, model: model)
        }

        var beats = try engine.infer(request(.small0))
        var confidence = BeatConfidenceHeuristics.bucket(for: beats)

        if usesFinalOnLowConfidence, confidence == .low {
            // Second pass on the heavier checkpoint. A retry that is still low
            // confidence is discarded so we never regress on the first result.
            if let retried = try? engine.infer(request(.final0)),
               !retried.isEmpty {
                let retriedConfidence = BeatConfidenceHeuristics.bucket(for: retried)
                if retriedConfidence != .low {
                    beats = retried
                    confidence = retriedConfidence
                }
            }
        }

        let bpm = BeatGrid.medianBPM(beats: beats)
        guard bpm > 0 else { throw BPMDetectorError.noUsableBeats }

        // Ambiguity is measured against the retained PCM, never inferred from
        // the grid alone; `bpmDetected` stays exactly as measured.
        let ambiguous = OctaveAmbiguity.isAmbiguous(
            beats: beats,
            samples: capturedSamples,
            sampleRate: capturedRate
        )

        return BPMResult(
            beats: beats,
            bpmDetected: bpm,
            confidence: confidence,
            octaveAmbiguous: ambiguous
        )
    }

    // MARK: - PCM downmix

    /// Averages all float channels to mono. The queue's decode format is
    /// non-interleaved float32, so `floatChannelData` is always populated.
    private static func monoSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let channels = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return [] }
        let channelCount = max(Int(buffer.format.channelCount), 1)
        var mono = Array(UnsafeBufferPointer(start: channels[0], count: frames))
        guard channelCount > 1 else { return mono }
        let count = vDSP_Length(frames)
        for channel in 1..<channelCount {
            vDSP_vadd(mono, 1, channels[channel], 1, &mono, 1, count)
        }
        var scale = 1 / Float(channelCount)
        vDSP_vsmul(mono, 1, &scale, &mono, 1, count)
        return mono
    }
}

// MARK: - Confidence heuristics (deterministic, test-locked)

/// Buckets confidence from beat-interval stability plus downbeat presence and
/// spacing agreement. Thresholds are deliberate and pinned by tests:
///
/// - Stability is MAD(interval) / median(interval) — robust to a lone outlier.
/// - `high`: stability <= 0.02, at least 8 intervals, at least one downbeat,
///   and every downbeat gap is a near-integer multiple (within 25%) of the
///   median beat interval.
/// - `medium`: stability <= 0.06 (downbeats not required).
/// - `low`: everything else, including fewer than 4 intervals.
enum BeatConfidenceHeuristics {
    static func bucket(for beats: [Beat]) -> Confidence {
        let intervals = BeatGrid.intervals(beats: beats)
        guard intervals.count >= 4 else { return .low }
        let median = BeatGrid.median(intervals)
        guard median > 0 else { return .low }

        let mad = BeatGrid.median(intervals.map { abs($0 - median) })
        let stability = mad / median

        if stability <= 0.02,
           intervals.count >= 8,
           beats.contains(where: \.isDownbeat),
           downbeatSpacingAgrees(beats: beats, medianInterval: median) {
            return .high
        }
        if stability <= 0.06 {
            return .medium
        }
        return .low
    }

    /// True when successive downbeats are spaced a near-integer multiple of the
    /// beat interval (a 4/4 bar is 4), allowing 25% error on each gap.
    private static func downbeatSpacingAgrees(beats: [Beat], medianInterval: Double) -> Bool {
        let downbeatTimes = beats.filter(\.isDownbeat).map(\.timeSeconds).sorted()
        guard downbeatTimes.count >= 2 else { return false }
        for index in 1..<downbeatTimes.count {
            let gap = downbeatTimes[index] - downbeatTimes[index - 1]
            let multiple = (gap / medianInterval).rounded()
            guard multiple >= 1 else { return false }
            if abs(gap - multiple * medianInterval) > 0.25 * medianInterval {
                return false
            }
        }
        return true
    }
}

// MARK: - Octave ambiguity heuristics (deterministic, test-locked)

/// Detects when a half- or double-time reading is also plausible, using onset
/// energy in the retained PCM at the detected beats versus the skipped
/// positions. It never changes the detected tempo.
///
/// - Onset envelope: 10 ms non-overlapping energy frames, positive energy flux.
/// - Double-tempo plausible: mean onset energy at beat midpoints (t + m/2) is
///   at least 50% of the energy at the beats — the tracker likely missed an
///   interleaved beat, so the true tempo could be 2x.
/// - Half-tempo plausible: downbeats recur every two beats (bar spacing
///   ~2m) while non-downbeat beats carry at most 50% of downbeat energy — the
///   tracked beats may be subdivisions, so the true tempo could be m/2.
enum OctaveAmbiguity {
    private static let hopSeconds = 0.01

    static func isAmbiguous(beats: [Beat], samples: [Float], sampleRate: Double) -> Bool {
        guard sampleRate > 0, !samples.isEmpty else { return false }
        let intervals = BeatGrid.intervals(beats: beats)
        guard intervals.count >= 3 else { return false }
        let medianInterval = BeatGrid.median(intervals)
        guard medianInterval > 0 else { return false }

        let onset = onsetEnvelope(samples: samples, sampleRate: sampleRate)
        guard !onset.isEmpty else { return false }
        let hop = max(1, Int(hopSeconds * sampleRate))
        let duration = Double(samples.count) / sampleRate

        func strength(at time: Double) -> Double {
            guard time >= 0, time <= duration else { return 0 }
            let center = Int((time * sampleRate).rounded()) / hop
            var maximum: Float = 0
            for offset in -2...2 {
                let index = center + offset
                if index >= 0 && index < onset.count {
                    maximum = max(maximum, onset[index])
                }
            }
            return Double(maximum)
        }

        let beatTimes = beats.map(\.timeSeconds).filter { $0 >= 0 && $0 <= duration }
        guard beatTimes.count >= 3 else { return false }
        let onGrid = mean(beatTimes.map(strength))
        guard onGrid > 0 else { return false }

        // Double tempo: energy where an interleaved beat would fall.
        let midpoints = beatTimes.map { $0 + medianInterval / 2 }.filter { $0 <= duration }
        if !midpoints.isEmpty, mean(midpoints.map(strength)) / onGrid >= 0.5 {
            return true
        }

        // Half tempo: bar-length downbeat spacing with weak intermediate beats.
        let downbeats = beats.filter(\.isDownbeat)
        let downbeatTimes = downbeats.map(\.timeSeconds).filter { $0 >= 0 && $0 <= duration }
        if downbeatTimes.count >= 2 {
            let gaps = zip(downbeatTimes.dropFirst(), downbeatTimes).map { pair in
                pair.0 - pair.1
            }
            let barSpacing = BeatGrid.median(gaps)
            if abs(barSpacing - 2 * medianInterval) <= 0.15 * medianInterval {
                let downbeatEnergy = mean(downbeatTimes.map(strength))
                let downbeatSet = Set(downbeatTimes)
                let otherTimes = beatTimes.filter { !downbeatSet.contains($0) }
                let otherEnergy = mean(otherTimes.map(strength))
                if downbeatEnergy > 0, otherEnergy / downbeatEnergy <= 0.5 {
                    return true
                }
            }
        }

        return false
    }

    private static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    private static func onsetEnvelope(samples: [Float], sampleRate: Double) -> [Float] {
        let hop = max(1, Int(hopSeconds * sampleRate))
        let frameCount = samples.count / hop
        guard frameCount >= 2 else { return [] }
        var energy = [Float](repeating: 0, count: frameCount)
        let hopCount = vDSP_Length(hop)
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for frame in 0..<frameCount {
                var sum: Float = 0
                vDSP_svesq(base + frame * hop, 1, &sum, hopCount)
                energy[frame] = sum
            }
        }
        var onset = [Float](repeating: 0, count: frameCount)
        for frame in 1..<frameCount {
            onset[frame] = max(0, energy[frame] - energy[frame - 1])
        }
        return onset
    }
}
