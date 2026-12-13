import Foundation
import GRDB

/// Persists manual BPM corrections (×2/÷2, lock, mark-no-BPM) from Build mode
/// into the `audio_analysis` row fields `bpm_effective` / `bpm_state`.
///
/// `BeatGrid.applyOctaveShift` / `lockEffectiveBPM` / `markNoBPM` mutate an
/// in-memory `AudioAnalysis`; this helper writes the result. The queue's own
/// `.noBPM` preservation rule keeps a mark-no-BPM across a later reanalysis
/// (the lock-gap across analyzer-version bumps remains the known deferred
/// schema gap — nothing invented here).
struct ManualBPMEditStore {
    let store: LibraryStore

    func persist(_ analysis: AudioAnalysis) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE audio_analysis
                SET bpm_effective = ?, bpm_state = ?, octave_ambiguous = ?
                WHERE content_sha256 = ?
                """,
                arguments: [
                    analysis.bpmEffective,
                    Self.encoded(analysis.bpmState),
                    analysis.octaveAmbiguous ? 1 : 0,
                    analysis.contentSHA256
                ]
            )
        }
    }

    static func encoded(_ state: BPMState) -> String {
        switch state {
        case .unmeasured:
            return "unmeasured"
        case .noBPM:
            return "no_bpm"
        case let .measured(confidence):
            switch confidence {
            case .high: return "measured_high"
            case .medium: return "measured_medium"
            case .low: return "measured_low"
            }
        }
    }
}
