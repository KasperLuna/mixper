import Foundation
import Combine

/// Analysis review queue: the low-confidence shortlist (weak BPM confidence,
/// octave ambiguity, peak-limited loudness) with one-click ×2/÷2, manual lock
/// and mark-no-BPM. Every correction is persisted to `audio_analysis` through
/// `ManualBPMEditStore`; the `.noBPM` state is the queue's own preservation
/// rule, so a later reanalysis will not overwrite it.
@MainActor
final class ReviewQueueViewModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        let track: Track
        var analysis: AudioAnalysis

        var id: UUID { track.id }

        var isLowConfidence: Bool {
            if analysis.octaveAmbiguous { return true }
            if analysis.peakLimited { return true }
            if let shortfall = analysis.loudnessShortfallLU, shortfall > 0 { return true }
            if case .measured(.low) = analysis.bpmState { return true }
            return false
        }

        var bpmText: String {
            switch analysis.bpmState {
            case .noBPM:
                return "No BPM"
            case .unmeasured:
                return "Unmeasured"
            case .measured:
                guard let value = analysis.bpmEffective ?? analysis.bpmDetected else {
                    return "Unmeasured"
                }
                return String(format: "%.1f", value)
            }
        }

        var confidenceText: String {
            switch analysis.bpmState {
            case .measured(.high): return "high"
            case .measured(.medium): return "medium"
            case .measured(.low): return "low"
            case .noBPM: return "no BPM"
            case .unmeasured: return "—"
            }
        }

        var loudnessText: String {
            guard let lufs = analysis.integratedLUFS else { return "Unmeasured" }
            var text = String(format: "%.1f LUFS", lufs)
            if let shortfall = analysis.loudnessShortfallLU, shortfall > 0 {
                text += String(format: " · peak-capped −%.1f LU", shortfall)
            }
            return text
        }
    }

    @Published private(set) var rows: [Row]
    @Published private(set) var lastError: String? = nil

    private let bpmStore: ManualBPMEditStore?

    init(rows: [Row], bpmStore: ManualBPMEditStore? = nil) {
        self.rows = rows
        self.bpmStore = bpmStore
    }

    convenience init(repository: BuildRepository) throws {
        let tracks = try repository.loadTracks()
        let analyses = try repository.loadLatestAnalyses()
        var rows: [Row] = []
        for track in tracks {
            guard let analysis = analyses[track.contentSHA256] else { continue }
            let row = Row(track: track, analysis: analysis)
            if row.isLowConfidence { rows.append(row) }
        }
        self.init(rows: rows, bpmStore: ManualBPMEditStore(store: repository.store))
    }

    // MARK: - Manual edits (explicit, never silent)

    func octaveShift(id: UUID, factor: Double) {
        mutate(id: id) { analysis in
            BeatGrid.applyOctaveShift(&analysis, factor: factor)
        }
    }

    func lock(id: UUID, bpm: Double) {
        mutate(id: id) { analysis in
            BeatGrid.lockEffectiveBPM(&analysis, bpm)
        }
    }

    func markNoBPM(id: UUID) {
        mutate(id: id) { analysis in
            BeatGrid.markNoBPM(&analysis)
        }
    }

    private func mutate(id: UUID, _ body: (inout AudioAnalysis) -> Void) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        var analysis = rows[index].analysis
        body(&analysis)
        do {
            try bpmStore?.persist(analysis)
            rows[index].analysis = analysis
            lastError = nil
        } catch {
            lastError = "Could not save BPM correction: \(error)"
        }
    }
}
