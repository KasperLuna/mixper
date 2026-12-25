import Foundation

struct TrackInspectorDraft: Equatable {
    var title: String
    var artist: String
    var genre: String
    var comment: String
    var playCountText: String
    var bpmText: String

    init(track: Track?, analysis: AudioAnalysis?) {
        title = track?.title ?? ""
        artist = track?.artist ?? ""
        genre = track?.genre ?? ""
        comment = track?.comment ?? ""
        playCountText = String(track?.playCount ?? 0)
        bpmText = Self.effectiveBPMText(analysis: analysis)
    }

    func hasUnsavedChanges(comparedTo saved: TrackInspectorDraft) -> Bool {
        self != saved
    }

    /// Trimmed non-negative whole number.
    var parsedPlayCount: Int? {
        let trimmed = playCountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return Int(trimmed)
    }

    /// Trimmed finite value above zero; empty text is nil.
    var parsedBPM: Double? {
        let trimmed = bpmText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let value = Double(trimmed),
              value.isFinite,
              value > 0 else { return nil }
        return value
    }

    private static func effectiveBPMText(analysis: AudioAnalysis?) -> String {
        guard let analysis, case .measured = analysis.bpmState,
              let bpm = analysis.bpmEffective ?? analysis.bpmDetected else {
            return ""
        }
        if abs(bpm.rounded() - bpm) < 0.005 {
            return String(format: "%.0f", bpm)
        }
        return String(format: "%.1f", bpm)
    }
}
