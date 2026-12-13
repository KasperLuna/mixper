import Foundation
import GRDB

/// Persists manual BPM corrections (×2/÷2, lock, mark-no-BPM) from Build mode
/// into the `audio_analysis` row fields `bpm_effective` / `bpm_state`.
///
/// `BeatGrid.applyOctaveShift` / `lockEffectiveBPM` / `markNoBPM` mutate an
/// in-memory `AudioAnalysis`; this helper writes the result. The queue's own
/// `.noBPM` preservation rule keeps a mark-no-BPM across a later reanalysis,
/// and `bpm_locked` pins a manual lock across analyzer-version bumps.
struct ManualBPMEditStore {
    let store: LibraryStore

    func persist(_ analysis: AudioAnalysis) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE audio_analysis
                SET bpm_effective = ?, bpm_state = ?, bpm_locked = ?,
                    octave_ambiguous = ?
                WHERE content_sha256 = ?
                """,
                arguments: [
                    analysis.bpmEffective,
                    Self.encoded(analysis.bpmState),
                    analysis.bpmLocked ? 1 : 0,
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
