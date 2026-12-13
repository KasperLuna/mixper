import Foundation

/// Beat-grid math and manual BPM operations.
///
/// Tempo is always derived from the *median* beat interval, which is robust to
/// the occasional dropped or doubled beat that a beat tracker emits. Nothing
/// here ever silently folds an octave: `bpmDetected` is left untouched by all
/// manual operations; only `bpmEffective` moves.
enum BeatGrid {
    /// Intervals between consecutive beats, in file order. Beats are sorted by
    /// time first so a slightly unordered tracker output cannot corrupt the
    /// median. Non-positive gaps are dropped.
    static func intervals(beats: [Beat]) -> [Double] {
        let times = beats.map(\.timeSeconds).sorted()
        guard times.count >= 2 else { return [] }
        var result: [Double] = []
        result.reserveCapacity(times.count - 1)
        for index in 1..<times.count {
            let gap = times[index] - times[index - 1]
            if gap > 0 { result.append(gap) }
        }
        return result
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    /// Median-interval tempo. Returns `0` when fewer than two beats exist; a
    /// caller must treat `0` as "no usable BPM", never as a real value.
    static func medianBPM(beats: [Beat]) -> Double {
        let interval = median(intervals(beats: beats))
        guard interval > 0 else { return 0 }
        return 60.0 / interval
    }

    /// Snaps a time to the nearest downbeat. Falls back to the nearest ordinary
    /// beat when the grid carries no downbeats, and returns the input unchanged
    /// for an empty grid.
    static func snapToDownbeat(_ seconds: Double, beats: [Beat]) -> Double {
        let downbeats = beats.filter(\.isDownbeat)
        let candidates = downbeats.isEmpty ? beats : downbeats
        guard !candidates.isEmpty else { return seconds }
        var best = candidates[0].timeSeconds
        var bestDistance = abs(best - seconds)
        for beat in candidates.dropFirst() {
            let distance = abs(beat.timeSeconds - seconds)
            if distance < bestDistance {
                best = beat.timeSeconds
                bestDistance = distance
            }
        }
        return best
    }

    /// Quantizes a crossfade length to a whole number of beats of the outgoing
    /// track (nearest beat, minimum one). Returns `seconds` unchanged when the
    /// grid cannot yield a tempo.
    static func quantizeCrossfade(seconds: Double, beats: [Beat]) -> Double {
        let bpm = medianBPM(beats: beats)
        guard bpm > 0 else { return seconds }
        let interval = 60.0 / bpm
        let wholeBeats = max(1, (seconds / interval).rounded())
        return wholeBeats * interval
    }

    // MARK: - Manual operations (explicit, visible, never silent)

    /// Explicit x2 / ÷2 correction (only those two factors — the spec forbids
    /// arbitrary scaling). Moves `bpmEffective` only; `bpmDetected` stays as
    /// measured. A `.noBPM` track is immune — marking it no-BPM was an explicit
    /// user decision that an octave shift must not quietly undo.
    static func applyOctaveShift(_ analysis: inout AudioAnalysis, factor: Double) {
        guard factor == 2.0 || factor == 0.5, analysis.bpmState != .noBPM else { return }
        guard let base = analysis.bpmEffective ?? analysis.bpmDetected else { return }
        analysis.bpmEffective = base * factor
        analysis.octaveAmbiguous = false
    }

    /// Explicitly mark a track as having no meaningful BPM (warmup, voice,
    /// ambient). Detection output is preserved; the effective value is cleared
    /// so fixed-BPM filters and playlist math skip it.
    static func markNoBPM(_ analysis: inout AudioAnalysis) {
        analysis.bpmState = .noBPM
        analysis.bpmEffective = nil
    }

    /// Manual lock: the user's number wins. Promotes a no-BPM track to measured
    /// at high confidence rather than force-fitting the detector's value.
    ///
    /// Known gap: the schema has no dedicated lock field, so a subsequent
    /// reanalysis under a new analyzer version can overwrite a lock whose value
    /// differs from detection. `markNoBPM` is preserved by the queue; locks are
    /// not. See task-6 report.
    static func lockEffectiveBPM(_ analysis: inout AudioAnalysis, _ bpm: Double) {
        guard bpm > 0 else { return }
        analysis.bpmEffective = bpm
        if case .noBPM = analysis.bpmState {
            analysis.bpmState = .measured(confidence: .high)
        }
        analysis.octaveAmbiguous = false
    }

    enum FixedBandMatch: Equatable {
        /// Effective BPM is inside the band.
        case exact
        /// Effective BPM must be halved (÷2) to land in the band.
        case halved
        /// Effective BPM must be doubled (×2) to land in the band.
        case doubled
    }

    /// Fixed-BPM band membership (`targetBPM ± tolerance`) for the class
    /// builder, with the metrical relationship made explicit so the UI can flag
    /// an octave-equivalent instead of presenting it as an exact match.
    ///
    /// `.unmeasured` and `.noBPM` tracks never match — even if a stale row still
    /// carries a detected value. A measured track matches at its effective
    /// value, or at a metrical octave (×2/÷2) per the spec.
    static func fixedBandMatch(
        _ analysis: AudioAnalysis,
        targetBPM: Double,
        tolerance: Double = 2
    ) -> FixedBandMatch? {
        guard analysis.bpmState != .noBPM, analysis.bpmState != .unmeasured,
              let effective = analysis.bpmEffective ?? analysis.bpmDetected,
              effective > 0
        else { return nil }

        if abs(effective - targetBPM) <= tolerance { return .exact }
        if abs(effective * 2 - targetBPM) <= tolerance { return .doubled }
        if abs(effective / 2 - targetBPM) <= tolerance { return .halved }
        return nil
    }

    /// Boolean convenience wrapper over `fixedBandMatch`.
    static func matchesFixedBand(
        _ analysis: AudioAnalysis,
        targetBPM: Double,
        tolerance: Double = 2
    ) -> Bool {
        fixedBandMatch(analysis, targetBPM: targetBPM, tolerance: tolerance) != nil
    }
}
