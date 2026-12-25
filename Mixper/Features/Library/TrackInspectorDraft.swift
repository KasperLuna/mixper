import Foundation

enum TrackInspectorDraftField: Hashable {
    case metadata
    case comment
    case playCount
    case bpm
}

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
        metadataChanged(comparedTo: saved)
            || commentChanged(comparedTo: saved)
            || playCountText != saved.playCountText
            || bpmChanged(comparedTo: saved)
    }

    func metadataChanged(comparedTo saved: TrackInspectorDraft) -> Bool {
        title != saved.title || artist != saved.artist || genre != saved.genre
    }

    func commentChanged(comparedTo saved: TrackInspectorDraft) -> Bool {
        comment != saved.comment
    }

    func bpmChanged(comparedTo saved: TrackInspectorDraft) -> Bool {
        if let current = parsedBPM, let previous = saved.parsedBPM {
            return current != previous
        }
        return bpmText.trimmingCharacters(in: .whitespacesAndNewlines)
            != saved.bpmText.trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// Empty BPM is only valid when there was no saved BPM to clear.
    func hasInvalidBPM(comparedTo saved: TrackInspectorDraft) -> Bool {
        let trimmed = bpmText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return !saved.bpmText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return parsedBPM == nil
    }

    /// Merges a persisted snapshot back into draft/saved pairs while preserving
    /// user-entered values for fields whose save failed or was not attempted.
    func mergingAfterSave(
        synced: TrackInspectorDraft,
        saved: TrackInspectorDraft,
        failedFields: Set<TrackInspectorDraftField>
    ) -> (draft: TrackInspectorDraft, savedDraft: TrackInspectorDraft) {
        var nextDraft = synced
        var nextSaved = synced
        if failedFields.contains(.metadata) {
            nextDraft.title = title
            nextDraft.artist = artist
            nextDraft.genre = genre
            nextSaved.title = saved.title
            nextSaved.artist = saved.artist
            nextSaved.genre = saved.genre
        }
        if failedFields.contains(.comment) {
            nextDraft.comment = comment
            nextSaved.comment = saved.comment
        }
        if failedFields.contains(.playCount) {
            nextDraft.playCountText = playCountText
            nextSaved.playCountText = saved.playCountText
        }
        if failedFields.contains(.bpm) {
            nextDraft.bpmText = bpmText
            nextSaved.bpmText = saved.bpmText
        }
        return (nextDraft, nextSaved)
    }

    static func formattedBPM(_ bpm: Double) -> String {
        if abs(bpm.rounded() - bpm) < 0.005 {
            return String(format: "%.0f", bpm)
        }
        return String(format: "%.1f", bpm)
    }

    private static func effectiveBPMText(analysis: AudioAnalysis?) -> String {
        guard let analysis, case .measured = analysis.bpmState,
              let bpm = analysis.bpmEffective ?? analysis.bpmDetected else {
            return ""
        }
        return formattedBPM(bpm)
    }
}
