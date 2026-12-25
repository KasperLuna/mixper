import Foundation

struct ReAddCandidate: Identifiable, Equatable {
    let trackID: UUID
    let trackTitle: String
    let occurrences: [PreviousEntryOccurrence]

    var id: UUID { trackID }
}

struct PendingReAddRequest: Identifiable, Equatable {
    let id: UUID
    let playlistID: UUID
    let playlistName: String
    let trackIDs: [UUID]
    let role: PlaylistEntryRole
    let candidates: [ReAddCandidate]
    let alreadyInPlaylistTitles: [String]
}

struct ReAddAssessment: Equatable {
    let candidates: [ReAddCandidate]
    let alreadyInPlaylistTitles: [String]

    var needsPrompt: Bool {
        candidates.contains { !$0.occurrences.isEmpty }
    }
}

enum ReAddCopyPlanner {
    static func assess(
        trackIDs: [UUID],
        playlistID: UUID,
        trackTitles: [UUID: String],
        repository: PlaylistRepository
    ) throws -> ReAddAssessment {
        var seen = Set<UUID>()
        var candidates: [ReAddCandidate] = []
        var already: [String] = []
        for trackID in trackIDs where seen.insert(trackID).inserted {
            let title = trackTitles[trackID] ?? ""
            if try repository.entryExists(trackID: trackID, inPlaylistID: playlistID) {
                already.append(title)
                continue
            }
            let occurrences = try repository.previousOccurrences(
                forTrackID: trackID,
                excludingPlaylistID: playlistID
            )
            if !occurrences.isEmpty {
                candidates.append(
                    ReAddCandidate(
                        trackID: trackID,
                        trackTitle: title,
                        occurrences: occurrences
                    )
                )
            }
        }
        return ReAddAssessment(candidates: candidates, alreadyInPlaylistTitles: already)
    }

    static func pendingRequest(
        from assessment: ReAddAssessment,
        playlistID: UUID,
        playlistName: String,
        trackIDs: [UUID],
        role: PlaylistEntryRole = .main
    ) -> PendingReAddRequest? {
        guard assessment.needsPrompt else { return nil }
        return PendingReAddRequest(
            id: UUID(),
            playlistID: playlistID,
            playlistName: playlistName,
            trackIDs: trackIDs,
            role: role,
            candidates: assessment.candidates,
            alreadyInPlaylistTitles: assessment.alreadyInPlaylistTitles
        )
    }

    static func duplicateNotice(for titles: [String], playlistName: String) -> String? {
        guard !titles.isEmpty else { return nil }
        let list = titles.joined(separator: ", ")
        return "Already in \(playlistName) — added \(list) again."
    }
}
