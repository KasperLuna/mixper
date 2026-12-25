import Foundation
import Combine

struct PlaylistCatalogCard: Identifiable, Equatable {
    let playlist: Playlist
    let coverTrackIDs: [UUID]
    let duration: Double
    let entryCount: Int
    let hasUnavailable: Bool
    let trackTitles: [String]

    var id: UUID { playlist.id }
}

/// Backs the Playlists tab: builds cover-card summaries from persisted
/// snapshots and owns catalog actions. Card duration uses the same scheduled
/// Main wall-clock rule as the Playlist workspace (effective Main durations
/// minus Main→Main crossfade overlaps; Walk-in/out and tombstones excluded).
@MainActor
final class PlaylistCatalogViewModel: ObservableObject {
    @Published private(set) var cards: [PlaylistCatalogCard] = []
    @Published var searchText: String = ""
    @Published private(set) var pendingDeletion: Playlist?
    @Published private(set) var pendingReAdd: PendingReAddRequest?
    @Published private(set) var addNotice: String?
    @Published private(set) var errorMessage: String?

    var onOpenPlaylist: ((UUID) -> Void)?
    var onPlaylistsChanged: (() -> Void)?

    private let store: LibraryStore
    private let repository: LibraryRepository
    private let playlistRepository: PlaylistRepository
    private let artworkCache: ArtworkCache?
    private var tracksByID: [UUID: Track] = [:]
    private var beatsByTrack: [UUID: [Beat]] = [:]

    init(
        store: LibraryStore,
        repository: LibraryRepository,
        playlistRepository: PlaylistRepository
    ) {
        self.store = store
        self.repository = repository
        self.playlistRepository = playlistRepository
        let path = store.dbWriter.path
        if path.hasPrefix("/") {
            self.artworkCache = ArtworkCache(
                libraryRoot: URL(fileURLWithPath: path).deletingLastPathComponent()
            )
        } else {
            self.artworkCache = nil
        }
        reload()
    }

    // MARK: - Loading

    var filteredCards: [PlaylistCatalogCard] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return cards }
        return cards.filter { card in
            if card.playlist.name.lowercased().contains(needle) { return true }
            return card.trackTitles.contains { $0.lowercased().contains(needle) }
        }
    }

    func reload() {
        do {
            let snapshots = try playlistRepository.loadAllSnapshots()
            let tracks = try repository.loadTracks(includeUnavailable: true)
            tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
            var beats: [UUID: [Beat]] = [:]
            for track in tracks {
                if let trackBeats = try? repository.loadBeats(
                    contentSHA256: track.contentSHA256
                ), !trackBeats.isEmpty {
                    beats[track.id] = trackBeats
                }
            }
            beatsByTrack = beats
            cards = snapshots.sorted { lhs, rhs in
                if lhs.playlist.createdAt != rhs.playlist.createdAt {
                    return lhs.playlist.createdAt > rhs.playlist.createdAt
                }
                return lhs.playlist.id.uuidString < rhs.playlist.id.uuidString
            }.map(makeCard)
            errorMessage = nil
        } catch {
            errorMessage = "Could not load Playlists: \(error.localizedDescription)"
        }
    }

    private func makeCard(from snapshot: PlaylistSnapshot) -> PlaylistCatalogCard {
        let ordered = snapshot.entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let coverTrackIDs = Array(
            ordered.filter { $0.role == .main }.prefix(4).map(\.trackID)
        )
        let hasUnavailable = ordered.contains { entry in
            guard let track = tracksByID[entry.trackID] else { return true }
            return track.status != .present
        }
        let program = PlaybackProgramBuilder.build(
            playlist: snapshot.playlist,
            entries: snapshot.entries,
            tracks: tracksByID,
            segments: snapshot.segmentsByTrack,
            cues: snapshot.cues,
            edits: snapshot.edits,
            analyses: [:],
            beatsByTrack: beatsByTrack,
            skipUnavailable: true
        )
        return PlaylistCatalogCard(
            playlist: snapshot.playlist,
            coverTrackIDs: coverTrackIDs,
            duration: program.mainDuration,
            entryCount: snapshot.entries.count,
            hasUnavailable: hasUnavailable,
            trackTitles: ordered.map { entry in
                tracksByID[entry.trackID]?.title ?? ""
            }
        )
    }

    // MARK: - Catalog actions

    @discardableResult
    func createPlaylist() -> UUID {
        do {
            let playlist = try playlistRepository.createPlaylist(name: nextPlaylistName())
            reload()
            onPlaylistsChanged?()
            return playlist.id
        } catch {
            errorMessage = "Could not create Playlist: \(error.localizedDescription)"
            return UUID()
        }
    }

    func open(playlistID: UUID) {
        onOpenPlaylist?(playlistID)
    }

    func rename(playlistID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try playlistRepository.renamePlaylist(id: playlistID, name: trimmed)
            reload()
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not rename Playlist: \(error.localizedDescription)"
        }
    }

    func duplicate(playlistID: UUID) {
        do {
            _ = try playlistRepository.duplicatePlaylist(id: playlistID)
            reload()
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not duplicate Playlist: \(error.localizedDescription)"
        }
    }

    func delete(playlistID: UUID) {
        guard let playlist = cards.first(where: { $0.id == playlistID })?.playlist
            ?? (try? playlistRepository.loadPlaylist(id: playlistID)) else { return }
        pendingDeletion = playlist
    }

    func cancelDelete() {
        pendingDeletion = nil
    }

    func confirmDelete() {
        guard let playlist = pendingDeletion else { return }
        pendingDeletion = nil
        do {
            try playlistRepository.deletePlaylist(id: playlist.id)
            reload()
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not delete Playlist: \(error.localizedDescription)"
        }
    }

    func setAutoNormalize(playlistID: UUID, enabled: Bool) {
        do {
            try playlistRepository.setAutoNormalize(playlistID: playlistID, enabled: enabled)
            reload()
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not update Auto Normalize: \(error.localizedDescription)"
        }
    }

    // MARK: - Adding Tracks

    func addTracks(trackIDs: [UUID], to playlistID: UUID) {
        guard !trackIDs.isEmpty else { return }
        do {
            let titleMap = Dictionary(
                uniqueKeysWithValues: trackIDs.map { id in
                    (id, tracksByID[id]?.title ?? "")
                }
            )
            let playlistName = cards.first(where: { $0.id == playlistID })?.playlist.name
                ?? (try? playlistRepository.loadPlaylist(id: playlistID))?.name
                ?? "Playlist"
            let assessment = try ReAddCopyPlanner.assess(
                trackIDs: trackIDs,
                playlistID: playlistID,
                trackTitles: titleMap,
                repository: playlistRepository
            )
            if let request = ReAddCopyPlanner.pendingRequest(
                from: assessment,
                playlistID: playlistID,
                playlistName: playlistName,
                trackIDs: trackIDs
            ) {
                pendingReAdd = request
                return
            }
            try playlistRepository.appendMainTracks(trackIDs: trackIDs, playlistID: playlistID)
            reload()
            addNotice = ReAddCopyPlanner.duplicateNotice(
                for: assessment.alreadyInPlaylistTitles,
                playlistName: playlistName
            )
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not add Tracks to Playlist: \(error.localizedDescription)"
        }
    }

    func confirmReAdd(selections: [UUID: UUID]) {
        guard let request = pendingReAdd else { return }
        var copies: [UUID: UUID] = [:]
        for candidate in request.candidates {
            if let chosen = selections[candidate.trackID],
               candidate.occurrences.contains(where: { $0.id == chosen }) {
                copies[candidate.trackID] = chosen
            }
        }
        do {
            try playlistRepository.appendMainTracks(
                trackIDs: request.trackIDs,
                playlistID: request.playlistID,
                copies: copies
            )
            pendingReAdd = nil
            reload()
            addNotice = ReAddCopyPlanner.duplicateNotice(
                for: request.alreadyInPlaylistTitles,
                playlistName: request.playlistName
            )
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not add Tracks to Playlist: \(error.localizedDescription)"
        }
    }

    func cancelReAdd() {
        pendingReAdd = nil
    }

    func dismissAddNotice() {
        addNotice = nil
    }

    func handleDrop(tracks: [UUID], playlistID: UUID) {
        addTracks(trackIDs: tracks, to: playlistID)
    }

    func handleDrop(payloads: [LibraryTrackDragPayload], playlistID: UUID) {
        handleDrop(tracks: payloads.flatMap(\.trackIDs), playlistID: playlistID)
    }

    // MARK: - Cover / status helpers

    func artworkURL(for trackID: UUID) -> URL? {
        guard let track = tracksByID[trackID], track.status == .present else { return nil }
        return artworkCache?.cachedURL(contentSHA256: track.contentSHA256)
    }

    func isTrackUnavailable(_ trackID: UUID) -> Bool {
        guard let track = tracksByID[trackID] else { return true }
        return track.status != .present
    }

    private func nextPlaylistName() -> String {
        let base = "New Playlist"
        let existing = Set((try? playlistRepository.loadPlaylists())?.map(\.name) ?? [])
        guard existing.contains(base) else { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)") {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }
}
