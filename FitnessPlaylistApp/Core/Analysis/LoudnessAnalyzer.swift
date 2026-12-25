import Foundation
import AVFoundation
import Accelerate

// MARK: - Errors

enum LoudnessAnalyzerError: Error, Equatable {
    case invalidSampleRate
    case sampleRateChanged
    case unsupportedPCMFormat
    case noAudioFrames
}

// MARK: - Gain policy

/// Static per-track gain derived from a BS.1770 measurement.
///
/// `appliedGain` returns `min(target − integratedLUFS, ceiling − truePeakDBTP)`:
/// raise the track toward `target` but never so far that the source true peak
/// would cross `ceiling`. When the ceiling is the binding constraint the track
/// lands below target; `shortfallLU` reports that gap and `peakLimited` flags it,
/// so a capped track is surfaced rather than silently quiet.
///
/// ## Ceiling enforcement is this policy's job, not the engine's
/// The playback engine PCM-bakes positive gain without re-checking peaks (see
/// `PlaybackEngine`). Therefore `gainDB` only guarantees `truePeakDBTP + gainDB
/// <= ceiling` when it was produced by this function; a hand-picked gain can
/// clip. Negative gains are always safe.
enum GainPolicy {
    static let defaultTargetLUFS = -16.0
    static let defaultCeilingDBTP = -1.5

    static func appliedGain(
        integratedLUFS: Double,
        truePeakDBTP: Double,
        target: Double = defaultTargetLUFS,
        ceiling: Double = defaultCeilingDBTP
    ) -> (gainDB: Double, peakLimited: Bool, shortfallLU: Double) {
        // An unmeasurable programme (e.g. digital silence, where BS.1770 yields
        // −∞) must never turn into an infinite boost. Unity gain, unflagged.
        guard integratedLUFS.isFinite, truePeakDBTP.isFinite else {
            return (0, false, 0)
        }
        let desired = target - integratedLUFS
        let headroom = ceiling - truePeakDBTP
        let applied = min(desired, headroom)
        let shortfall = max(0, desired - applied)
        return (applied, shortfall > 0, shortfall)
    }
}

// MARK: - Analyzer

/// Streaming ITU-R BS.1770-5 loudness + true-peak measurement in Swift,
/// with Accelerate vDSP for the true-peak convolution.
///
/// ## Loudness
/// - **K-weighting:** a high-shelf pre-filter followed by an RLB high-pass. The
///   biquad coefficients are derived for the *input* sample rate from the
///   analog prototypes (bilinear transform) rather than fixed at 48 kHz, so the
///   filter is correct at any decoded rate. At 48 kHz the derived coefficients
///   reproduce the canonical BS.1770 table exactly; at 44.1 kHz they differ
///   only in the last decimals.
/// - **Blocks/gating:** 400 ms blocks on a 100 ms hop. Each block is gated by
///   the −70 LUFS absolute gate, then by the relative gate 10 LU below the
///   ungated mean of the surviving blocks. Integrated loudness is the gate-mean
///   energy mapped through `−0.691 + 10·log10(Σ G_i·meanSquare_i)`.
/// - **Channels:** stereo L/R and mono use the BS.1770 weight 1.0; energies are
///   summed. (Multichannel LFE/surround weighting is out of v1 scope; every
///   channel is summed at unity here.)
///
/// ## True peak
/// ≥4× oversampling by zero-stuffing ×4 and a 33-tap Hamming-windowed sinc
/// low-pass (interpolation factor 4, 8 input samples per side). The reported
/// value is the maximum `|sample|` over the oversampled stream in dBTP.
/// ⚠️ This is a windowed-sinc approximation, not the ITU/libebur128 reference
/// interpolator; expect ~0.1–0.3 dB agreement, which the −1.5 dBTP ceiling
/// margin absorbs.
///
/// ## Streaming
/// State is bounded: per-channel biquads, the last 32 zero-stuffed true-peak
/// samples per channel, four rolling hop-segment energies, and one `Double`
/// per gated block (10/s). No per-track PCM is retained.
///
/// ## Silence / short input
/// A track with no block above the absolute gate (digital silence, or shorter
/// than one 400 ms block) yields `integratedLUFS = −∞` and
/// `truePeakDBTP = −∞`. Callers must treat non-finite values as "not
/// measurable" (the queue stores NULL and applies unity gain).
final class LoudnessAnalyzer: LoudnessMeasuring {
    var analyzerVersion: String { "bs1770-swift-v1" }

    // BS.1770 gating constants: 400 ms blocks on a 100 ms hop.
    private static let hopSeconds = 0.1
    private static let absoluteGateLUFS = -70.0
    private static let relativeGateLU = -10.0

    // True-peak interpolation: L=4 (≥4×), K=8 input samples per side.
    private static let interpolationFactor = 4
    private static let halfTaps = 8
    private static let truePeakTaps: [Float] = {
        let L = LoudnessAnalyzer.interpolationFactor
        let K = LoudnessAnalyzer.halfTaps
        let count = L * K + 1
        let center = Double(count - 1) / 2
        var taps = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let offset = Double(index) - center
            let argument = offset / Double(L)
            let sinc = argument == 0 ? 1.0 : sin(.pi * argument) / (.pi * argument)
            let window = 0.54 - 0.46 * cos(2 * .pi * Double(index) / Double(count - 1))
            taps[index] = Float(sinc * window)
        }
        return taps
    }()
    private static let truePeakTapsReversed: [Float] = {
        Array(LoudnessAnalyzer.truePeakTaps.reversed())
    }()

    private var sampleRate: Double = 0
    private var channelCount = 0
    private var didConsume = false
    private var didFinish = false

    private var shelfFilters: [Biquad] = []
    private var highPassFilters: [Biquad] = []

    private var hopFrames = 0
    private var framesInSegment = 0
    private var currentSegmentEnergy = 0.0
    private var recentSegments: [Double] = []
    private var gatedBlockEnergies: [Double] = []

    private var truePeakHistory: [[Float]] = []
    private var maxTruePeak: Float = 0

    init() {}

    // MARK: - Consume

    func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {
        guard sampleRate > 0 else { throw LoudnessAnalyzerError.invalidSampleRate }
        if self.sampleRate == 0 {
            self.sampleRate = sampleRate
            configure(for: pcm, sampleRate: sampleRate)
        } else if abs(self.sampleRate - sampleRate) > 0.001 {
            throw LoudnessAnalyzerError.sampleRateChanged
        }

        guard let channelData = pcm.floatChannelData else {
            throw LoudnessAnalyzerError.unsupportedPCMFormat
        }
        guard Int(pcm.format.channelCount) == channelCount else {
            throw LoudnessAnalyzerError.unsupportedPCMFormat
        }
        let frames = Int(pcm.frameLength)
        guard frames > 0 else { return }

        for channel in 0..<channelCount {
            let samples = UnsafeBufferPointer(start: channelData[channel], count: frames)
            processTruePeak(samples: samples, channel: channel)
        }

        for frame in 0..<frames {
            var energy = 0.0
            for channel in 0..<channelCount {
                let raw = Double(channelData[channel][frame])
                let weighted = highPassFilters[channel].process(shelfFilters[channel].process(raw))
                energy += weighted * weighted
            }
            currentSegmentEnergy += energy
            framesInSegment += 1
            if framesInSegment == hopFrames {
                closeSegment()
            }
        }
        didConsume = true
    }

    // MARK: - Finish

    func finish() throws -> LoudnessResult {
        guard didConsume else { throw LoudnessAnalyzerError.noAudioFrames }
        if !didFinish {
            didFinish = true
            flushTruePeak()
        }

        let truePeakDBTP = maxTruePeak > 0
            ? 20 * log10(Double(maxTruePeak))
            : -Double.infinity

        guard !gatedBlockEnergies.isEmpty else {
            return LoudnessResult(integratedLUFS: -Double.infinity, truePeakDBTP: truePeakDBTP)
        }

        let ungatedMean = gatedBlockEnergies.reduce(0, +) / Double(gatedBlockEnergies.count)
        let relativeThreshold = Self.loudness(ofMeanSquare: ungatedMean) + Self.relativeGateLU
        let surviving = gatedBlockEnergies.filter {
            Self.loudness(ofMeanSquare: $0) >= relativeThreshold
        }
        let gatedMean = surviving.isEmpty
            ? ungatedMean
            : surviving.reduce(0, +) / Double(surviving.count)
        return LoudnessResult(
            integratedLUFS: Self.loudness(ofMeanSquare: gatedMean),
            truePeakDBTP: truePeakDBTP
        )
    }

    // MARK: - Configuration

    private func configure(for pcm: AVAudioPCMBuffer, sampleRate: Double) {
        channelCount = max(Int(pcm.format.channelCount), 1)
        hopFrames = max(1, Int((Self.hopSeconds * sampleRate).rounded()))
        let coefficients = Self.kWeightingCoefficients(sampleRate: sampleRate)
        shelfFilters = Array(
            repeating: Biquad(coefficients: coefficients.shelf),
            count: channelCount
        )
        highPassFilters = Array(
            repeating: Biquad(coefficients: coefficients.highPass),
            count: channelCount
        )
        let historyCount = Self.truePeakTaps.count - 1
        truePeakHistory = Array(
            repeating: [Float](repeating: 0, count: historyCount),
            count: channelCount
        )
    }

    // MARK: - Block accumulation

    private func closeSegment() {
        recentSegments.append(currentSegmentEnergy)
        currentSegmentEnergy = 0
        framesInSegment = 0
        if recentSegments.count > 4 {
            recentSegments.removeFirst(recentSegments.count - 4)
        }
        guard recentSegments.count == 4 else { return }

        let blockFrames = Double(4 * hopFrames)
        let blockMeanSquare = recentSegments.reduce(0, +) / blockFrames
        if Self.loudness(ofMeanSquare: blockMeanSquare) >= Self.absoluteGateLUFS {
            gatedBlockEnergies.append(blockMeanSquare)
        }
    }

    private static func loudness(ofMeanSquare meanSquare: Double) -> Double {
        -0.691 + 10 * log10(max(meanSquare, Double.leastNonzeroMagnitude))
    }

    // MARK: - True peak

    /// Zero-stuff by the interpolation factor (one real sample followed by
    /// `L−1` zeros), convolve with the windowed-sinc kernel using Accelerate,
    /// and retain the last kernel-length zero-stuffed samples so chunk
    /// boundaries produce the same result as one continuous pass.
    private func processTruePeak(samples: [Float], channel: Int) {
        let frames = samples.count
        guard frames > 0 else { return }
        let zeroCount = frames * Self.interpolationFactor
        var zeroStuffed = [Float](repeating: 0, count: zeroCount)
        for frame in 0..<frames {
            zeroStuffed[frame * Self.interpolationFactor] = samples[frame]
        }
        processZeroStuffed(&zeroStuffed, channel: channel)
    }

    private func processTruePeak(samples: UnsafeBufferPointer<Float>, channel: Int) {
        let frames = samples.count
        guard frames > 0 else { return }
        let zeroCount = frames * Self.interpolationFactor
        var zeroStuffed = [Float](repeating: 0, count: zeroCount)
        for frame in 0..<frames {
            zeroStuffed[frame * Self.interpolationFactor] = samples[frame]
        }
        processZeroStuffed(&zeroStuffed, channel: channel)
    }

    private func processZeroStuffed(_ zeroStuffed: inout [Float], channel: Int) {
        let tapsCount = Self.truePeakTaps.count
        let historyCount = tapsCount - 1
        let outputCount = zeroStuffed.count
        guard outputCount > 0 else { return }

        var extended = [Float]()
        extended.reserveCapacity(historyCount + outputCount)
        extended.append(contentsOf: truePeakHistory[channel])
        extended.append(contentsOf: zeroStuffed)

        var output = [Float](repeating: 0, count: outputCount)
        let taps = Self.truePeakTapsReversed
        vDSP_conv(
            extended,
            1,
            taps,
            1,
            &output,
            1,
            vDSP_Length(outputCount),
            vDSP_Length(tapsCount)
        )
        var chunkMax: Float = 0
        vDSP_maxmgv(output, 1, &chunkMax, vDSP_Length(outputCount))
        if chunkMax > maxTruePeak { maxTruePeak = chunkMax }

        let suffixStart = extended.count - historyCount
        truePeakHistory[channel] = Array(extended[suffixStart...])
    }

    private func flushTruePeak() {
        let zeroFrames = (Self.truePeakTaps.count + Self.interpolationFactor - 1)
            / Self.interpolationFactor
        let zeros = [Float](repeating: 0, count: zeroFrames)
        for channel in 0..<channelCount {
            processTruePeak(samples: zeros, channel: channel)
        }
    }

    // MARK: - K-weighting coefficients

    /// Biquad coefficients derived per sample rate from the BS.1770 analog
    /// prototypes via the bilinear transform (frequency-pre-warped `tan`), using
    /// the shelf/high-pass parameters documented by De Man. At `fs = 48 kHz`
    /// these evaluate to the canonical BS.1770 coefficient table.
    private static func kWeightingCoefficients(
        sampleRate: Double
    ) -> (shelf: BiquadCoefficients, highPass: BiquadCoefficients) {
        let shelfFrequency = 1681.974450955533
        let shelfGainDB = 3.999843853973347
        let shelfQ = 0.7071752369554196
        let shelfK = tan(.pi * shelfFrequency / sampleRate)
        let vh = pow(10.0, shelfGainDB / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let shelfA0 = 1.0 + shelfK / shelfQ + shelfK * shelfK
        let shelf = BiquadCoefficients(
            b0: (vh + vb * shelfK / shelfQ + shelfK * shelfK) / shelfA0,
            b1: 2 * (shelfK * shelfK - vh) / shelfA0,
            b2: (vh - vb * shelfK / shelfQ + shelfK * shelfK) / shelfA0,
            a1: 2 * (shelfK * shelfK - 1) / shelfA0,
            a2: (1 - shelfK / shelfQ + shelfK * shelfK) / shelfA0
        )

        let highPassFrequency = 38.13547087602444
        let highPassQ = 0.5003270373238773
        let highPassK = tan(.pi * highPassFrequency / sampleRate)
        let highPassA0 = 1.0 + highPassK / highPassQ + highPassK * highPassK
        let highPass = BiquadCoefficients(
            b0: 1,
            b1: -2,
            b2: 1,
            a1: 2 * (highPassK * highPassK - 1) / highPassA0,
            a2: (1 - highPassK / highPassQ + highPassK * highPassK) / highPassA0
        )
        return (shelf, highPass)
    }
}

// MARK: - Biquad

private struct BiquadCoefficients {
    var b0, b1, b2, a1, a2: Double
}

private struct Biquad {
    let coefficients: BiquadCoefficients
    private var x1 = 0.0
    private var x2 = 0.0
    private var y1 = 0.0
    private var y2 = 0.0

    init(coefficients: BiquadCoefficients) {
        self.coefficients = coefficients
    }

    mutating func process(_ x: Double) -> Double {
        let c = coefficients
        let y = c.b0 * x + c.b1 * x1 + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
        x2 = x1
        x1 = x
        y2 = y1
        y1 = y
        return y
    }
}
