import Foundation
import Combine

struct PlaylistPreflight: Equatable {
    let unavailableEntryIDs: [UUID]
    let playableEntryCount: Int

    var canContinueSkippingUnavailable: Bool {
        playableEntryCount > 0 && !unavailableEntryIDs.isEmpty
    }

    var blocksLive: Bool {
        playableEntryCount == 0
    }
}

enum WorkspaceMode: Equatable {
    case edit
    case live
}

struct PlaylistEntryPresentation: Equatable {
    let entryID: UUID
    let title: String
    let titleOverride: String?
    let subtitle: String
    let brief: String
    let defaultTitle: String

    var isTitleOverridden: Bool { titleOverride != nil }
}

struct PlaylistCueRow: Identifiable, Equatable {
    let cue: PlaylistCue
    let label: CueTimestampLabel

    var id: UUID { cue.id }
    var text: String { cue.text }
    var tag: AnnotationTag? { cue.tag }
}

struct PlaylistEditRow: Identifiable, Equatable {
    let edit: PlaylistEdit
    let title: String
    let rangeText: String
    let statusText: String?
    let gainText: String?
    let detailText: String
    let actionTitle: String

    var id: UUID { edit.id }
}

struct PlaylistTracklistRow: Identifiable, Equatable {
    let entry: PlaylistEntry
    let title: String
    let subtitle: String
    let effectiveDuration: Double
    let isUnavailable: Bool
    let cautionText: String?
    let join: Join
    let autoGainDB: Double?

    var id: UUID { entry.id }
}

struct PlaylistTracklistSection: Identifiable, Equatable {
    let role: PlaylistEntryRole
    let title: String
    let rows: [PlaylistTracklistRow]

    var id: String { role.rawValue }
}

extension PlaylistEntryRole {
    var displayName: String {
        switch self {
        case .walkIn: return "Walk-in"
        case .main: return "Main"
        case .walkOut: return "Walk-out"
        }
    }
}

/// Live workspace state for one Playlist: auto-saving mutations through
/// `AnnotationRules`/`PlaylistTiming`, shared track Segments, preflight, and
/// session-only undo/redo. No explicit Save step and no draft coordinator.
@MainActor
final class PlaylistWorkspaceViewModel: ObservableObject {
    @Published private(set) var snapshot: PlaylistSnapshot
    @Published var selectedEntryID: UUID?
    @Published var mode: WorkspaceMode = .edit
    @Published private(set) var tracksByID: [UUID: Track] = [:]
    @Published private(set) var errorMessage: String?

    /// Fired when this workspace changes track-level Segments, including via
    /// undo/redo, so other Playlists using the Track can refresh.
    var onSegmentsChanged: ((UUID, [TrackSegment]) -> Void)?

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    let playlistID: UUID

    private let repository: LibraryRepository
    private let playlistRepository: PlaylistRepository
    private let analysisStore: LibraryAnalysisStore
    private var analysesByTrack: [UUID: AudioAnalysis] = [:]
    private var history = PlaylistHistory<PlaylistSnapshot>()

    init(
        playlistID: UUID,
        store: LibraryStore,
        repository: LibraryRepository,
        playlistRepository: PlaylistRepository
    ) {
        self.playlistID = playlistID
        self.repository = repository
        self.playlistRepository = playlistRepository
        self.analysisStore = LibraryAnalysisStore(store: store)

        let now = Date()
        let fallback = PlaylistSnapshot(
            playlist: Playlist(
                id: playlistID,
                name: "",
                autoNormalize: true,
                createdAt: now,
                updatedAt: now
            ),
            entries: [],
            cues: [],
            edits: [],
            segmentsByTrack: [:]
        )
        if let loaded = try? playlistRepository.loadSnapshot(playlistID: playlistID) {
            snapshot = loaded
        } else {
            snapshot = fallback
            errorMessage = "Could not load Playlist."
        }
        reloadTracksAndAnalyses()
        snapshot = canonicalized(snapshot, loadSegments: true)
        selectedEntryID = nil
        mode = .edit
    }

    // MARK: - Loading

    /// External re-sync: re-reads persisted Playlist, Tracks/analyses and
    /// shared Track Segments from the repository, and clears session undo/redo
    /// so stale history can never overwrite shared Segments.
    func reload() {
        do {
            var loaded = try playlistRepository.loadSnapshot(playlistID: playlistID)
            for trackID in Set(loaded.entries.map(\.trackID)) {
                loaded.segmentsByTrack[trackID] = try repository.loadSegments(trackID: trackID)
            }
            reloadTracksAndAnalyses()
            let refreshed = canonicalized(loaded, loadSegments: true)
            history = PlaylistHistory<PlaylistSnapshot>()
            snapshot = refreshed
            if let selectedEntryID, !refreshed.entries.contains(where: { $0.id == selectedEntryID }) {
                self.selectedEntryID = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = "Could not load Playlist: \(error.localizedDescription)"
        }
    }

    private func reloadTracksAndAnalyses() {
        do {
            let tracks = try repository.loadTracks(includeUnavailable: true)
            tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        } catch {
            errorMessage = "Could not load Tracks: \(error.localizedDescription)"
        }
        do {
            let analysesByHash = try analysisStore.loadLatestAnalyses()
            var mapped: [UUID: AudioAnalysis] = [:]
            for track in tracksByID.values {
                if let analysis = analysesByHash[track.contentSHA256] {
                    mapped[track.id] = analysis
                }
            }
            analysesByTrack = mapped
        } catch {
            analysesByTrack = [:]
        }
    }

    // MARK: - History / saving

    func save() {
        var payload = snapshot
        for trackID in snapshot.segmentsByTrack.keys {
            if let persisted = try? repository.loadSegments(trackID: trackID) {
                payload.segmentsByTrack[trackID] = persisted
            }
        }
        do {
            try playlistRepository.saveSnapshot(payload)
            errorMessage = nil
        } catch {
            errorMessage = "Could not save Playlist: \(error.localizedDescription)"
        }
    }

    func undo() {
        guard mode == .edit else { return }
        guard !resyncExternalSegmentsIfDrifted() else { return }
        guard let restored = history.undo(current: snapshot) else { return }
        let previous = snapshot
        let changedSegments = changedSegmentTrackIDs(from: previous, to: restored)
        do {
            try playlistRepository.saveSnapshot(
                persistencePayload(restored, changingSegments: changedSegments)
            )
        } catch {
            _ = history.redo(current: snapshot)
            errorMessage = "Could not undo: \(error.localizedDescription)"
            return
        }
        snapshot = restored
        notifySegmentsChanged(from: previous, to: restored)
        errorMessage = nil
    }

    func redo() {
        guard mode == .edit else { return }
        guard !resyncExternalSegmentsIfDrifted() else { return }
        guard let restored = history.redo(current: snapshot) else { return }
        let previous = snapshot
        let changedSegments = changedSegmentTrackIDs(from: previous, to: restored)
        do {
            try playlistRepository.saveSnapshot(
                persistencePayload(restored, changingSegments: changedSegments)
            )
        } catch {
            _ = history.undo(current: snapshot)
            errorMessage = "Could not redo: \(error.localizedDescription)"
            return
        }
        snapshot = restored
        notifySegmentsChanged(from: previous, to: restored)
        errorMessage = nil
    }

    private func apply(_ candidate: PlaylistSnapshot) -> Bool {
        let intentionalSegments = changedSegmentTrackIDs(from: snapshot, to: candidate)
        var nextInput = candidate
        var persistedSegments: [UUID: [TrackSegment]] = [:]
        let trackIDs = Set(snapshot.segmentsByTrack.keys)
            .union(candidate.segmentsByTrack.keys)
        for trackID in trackIDs {
            guard let persisted = try? repository.loadSegments(trackID: trackID) else { continue }
            persistedSegments[trackID] = persisted
            if !intentionalSegments.contains(trackID), nextInput.segmentsByTrack[trackID] != nil {
                nextInput.segmentsByTrack[trackID] = persisted
            }
        }
        let drifted = snapshot.segmentsByTrack.contains { trackID, old in
            if let persisted = persistedSegments[trackID] { return old != persisted }
            return false
        }
        let baseline = drifted
            ? refreshedForExternalSegments(snapshot, persisted: persistedSegments)
            : snapshot
        let next = canonicalized(nextInput, loadSegments: true)
        guard next != baseline else {
            if drifted {
                snapshot = baseline
                history = PlaylistHistory<PlaylistSnapshot>()
            }
            return false
        }
        let changedSegments = changedSegmentTrackIDs(from: baseline, to: next)
        do {
            try playlistRepository.saveSnapshot(
                persistencePayload(next, changingSegments: changedSegments)
            )
        } catch {
            errorMessage = "Could not save Playlist: \(error.localizedDescription)"
            return false
        }
        if drifted {
            history = PlaylistHistory<PlaylistSnapshot>()
        }
        snapshot = next
        history.record(baseline)
        notifySegmentsChanged(from: baseline, to: next)
        errorMessage = nil
        return true
    }

    /// External Segment edits are a resync boundary: refresh the shared lists
    /// and drop stale history rather than letting a later undo overwrite them.
    private func resyncExternalSegmentsIfDrifted() -> Bool {
        var refreshed = snapshot
        var drifted = false
        for (trackID, old) in snapshot.segmentsByTrack {
            guard let persisted = try? repository.loadSegments(trackID: trackID) else { continue }
            if persisted != old {
                refreshed.segmentsByTrack[trackID] = persisted
                drifted = true
            }
        }
        guard drifted else { return false }
        snapshot = refreshed
        history = PlaylistHistory<PlaylistSnapshot>()
        return true
    }

    private func refreshedForExternalSegments(
        _ input: PlaylistSnapshot,
        persisted: [UUID: [TrackSegment]]
    ) -> PlaylistSnapshot {
        var refreshed = input
        for (trackID, segments) in persisted where refreshed.segmentsByTrack[trackID] != nil {
            refreshed.segmentsByTrack[trackID] = segments
        }
        return refreshed
    }

    private func changedSegmentTrackIDs(
        from previous: PlaylistSnapshot,
        to next: PlaylistSnapshot
    ) -> Set<UUID> {
        var changed = Set<UUID>()
        for (trackID, old) in previous.segmentsByTrack {
            guard let new = next.segmentsByTrack[trackID], old != new else { continue }
            changed.insert(trackID)
        }
        return changed
    }

    private func persistencePayload(
        _ snapshot: PlaylistSnapshot,
        changingSegments changed: Set<UUID>
    ) -> PlaylistSnapshot {
        var payload = snapshot
        payload.segmentsByTrack = snapshot.segmentsByTrack.filter { changed.contains($0.key) }
        return payload
    }

    private func notifySegmentsChanged(from previous: PlaylistSnapshot, to next: PlaylistSnapshot) {
        for trackID in previous.segmentsByTrack.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let old = previous.segmentsByTrack[trackID],
                  let new = next.segmentsByTrack[trackID],
                  old != new else { continue }
            onSegmentsChanged?(trackID, new)
        }
    }

    /// Role-orders entries, normalizes global positions, sorts cues/edits like
    /// storage, and keeps one segment list per entry Track.
    private func canonicalized(_ input: PlaylistSnapshot, loadSegments: Bool) -> PlaylistSnapshot {
        var result = input
        result.entries = normalizeEntries(result.entries).map { entry in
            var normalized = entry
            normalized.join = normalizedJoin(entry.join)
            return normalized
        }
        result.cues.sort { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        result.edits.sort { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let trackIDs = Set(result.entries.map(\.trackID))
        var segments: [UUID: [TrackSegment]] = [:]
        for trackID in trackIDs {
            if let existing = result.segmentsByTrack[trackID] {
                segments[trackID] = existing
            } else if loadSegments, let loaded = try? repository.loadSegments(trackID: trackID) {
                segments[trackID] = loaded
            } else {
                segments[trackID] = []
            }
        }
        result.segmentsByTrack = segments
        return result
    }

    private func normalizeEntries(_ entries: [PlaylistEntry]) -> [PlaylistEntry] {
        let ordered = entries.sorted { lhs, rhs in
            let leftRank = roleRank(lhs.role)
            let rightRank = roleRank(rhs.role)
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        var positioned = ordered
        for index in positioned.indices {
            positioned[index].position = index
        }
        return positioned
    }

    private func roleRank(_ role: PlaylistEntryRole) -> Int {
        switch role {
        case .walkIn: return 0
        case .main: return 1
        case .walkOut: return 2
        }
    }

    // MARK: - Selection / commands

    func selectEntry(id: UUID?) {
        guard let id else {
            selectedEntryID = nil
            return
        }
        guard snapshot.entries.contains(where: { $0.id == id }) else { return }
        selectedEntryID = id
    }

    func selectEntry(_ id: UUID?) {
        selectEntry(id: id)
    }

    @discardableResult
    func addTracks(_ trackIDs: [UUID], role: PlaylistEntryRole = .main) -> Bool {
        guard !trackIDs.isEmpty else { return false }
        var next = snapshot
        let newEntries = trackIDs.map { trackID in
            PlaylistEntry(
                id: UUID(),
                playlistID: snapshot.playlist.id,
                trackID: trackID,
                role: role,
                position: 0,
                titleOverride: nil,
                subtitle: "",
                brief: "",
                join: .crossfade1s
            )
        }
        let ordered = normalizeEntries(next.entries)
        var result: [PlaylistEntry] = []
        var inserted = false
        for existingRole in [PlaylistEntryRole.walkIn, .main, .walkOut] {
            result.append(contentsOf: ordered.filter { $0.role == existingRole })
            if existingRole == role {
                result.append(contentsOf: newEntries)
                inserted = true
            }
        }
        if !inserted {
            result.append(contentsOf: newEntries)
        }
        for index in result.indices {
            result[index].position = index
        }
        next.entries = result
        return apply(next)
    }

    @discardableResult
    func removeEntries(ids: [UUID]) -> Bool {
        let idSet = Set(ids)
        guard snapshot.entries.contains(where: { idSet.contains($0.id) }) else { return false }
        var next = snapshot
        next.entries.removeAll { idSet.contains($0.id) }
        next.cues.removeAll { idSet.contains($0.entryID) }
        next.edits.removeAll { idSet.contains($0.entryID) }
        return apply(next)
    }

    @discardableResult
    func moveEntry(id: UUID, toRole role: PlaylistEntryRole, index: Int) -> Bool {
        var ordered = normalizeEntries(snapshot.entries)
        guard let currentIndex = ordered.firstIndex(where: { $0.id == id }) else { return false }
        var moved = ordered.remove(at: currentIndex)
        moved.role = role
        let roleEntries = ordered.filter { $0.role == role }
        let insertion = min(max(index, 0), roleEntries.count)

        var result: [PlaylistEntry] = []
        for existingRole in [PlaylistEntryRole.walkIn, .main, .walkOut] {
            var group = ordered.filter { $0.role == existingRole }
            if existingRole == role {
                group.insert(moved, at: insertion)
            }
            result.append(contentsOf: group)
        }
        for index in result.indices {
            result[index].position = index
        }
        var next = snapshot
        next.entries = result
        return apply(next)
    }

    @discardableResult
    func setPresentation(
        entryID: UUID,
        title: String?,
        subtitle: String,
        brief: String
    ) -> Bool {
        guard let index = snapshot.entries.firstIndex(where: { $0.id == entryID }) else {
            errorMessage = "Playlist Entry not found."
            return false
        }
        var next = snapshot
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        next.entries[index].titleOverride = (trimmedTitle?.isEmpty ?? true) ? nil : trimmedTitle
        next.entries[index].subtitle = subtitle
        next.entries[index].brief = brief
        return apply(next)
    }

    @discardableResult
    func setJoin(entryID: UUID, join: Join) -> Bool {
        guard let index = snapshot.entries.firstIndex(where: { $0.id == entryID }) else {
            errorMessage = "Playlist Entry not found."
            return false
        }
        var next = snapshot
        next.entries[index].join = normalizedJoin(join)
        return apply(next)
    }

    private func normalizedJoin(_ join: Join) -> Join {
        var result = join
        result.outSeconds = finiteNonNegative(join.outSeconds)
        result.inSeconds = finiteNonNegative(join.inSeconds)
        switch result.mode {
        case .hardCut:
            result.outSeconds = 0
            result.inSeconds = 0
        case .crossfade:
            result.inSeconds = result.outSeconds
        case .fadeOutIn:
            break
        }
        return result
    }

    private func finiteNonNegative(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(value, 0)
    }

    @discardableResult
    func setAutoNormalize(_ enabled: Bool) -> Bool {
        var next = snapshot
        next.playlist.autoNormalize = enabled
        return apply(next)
    }

    // MARK: - Cues

    @discardableResult
    func insertCue(_ cue: PlaylistCue) -> Bool {
        guard let entry = snapshot.entries.first(where: { $0.id == cue.entryID }) else {
            errorMessage = "Playlist Entry not found."
            return false
        }
        let duration = trackDuration(for: entry)
        guard duration > 0 else {
            errorMessage = "Track duration is unavailable."
            return false
        }
        var candidate = cue
        candidate.playlistID = snapshot.playlist.id
        let existing = snapshot.cues.filter { $0.entryID == entry.id }
        do {
            let merged = try AnnotationRules.insertingCue(
                candidate,
                into: existing,
                entryDuration: duration
            )
            var next = snapshot
            next.cues.removeAll { $0.entryID == entry.id }
            next.cues.append(contentsOf: merged)
            return apply(next)
        } catch {
            errorMessage = "Could not add Cue: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func insertCue(
        entryID: UUID,
        startSeconds: Double,
        endSeconds: Double?,
        text: String,
        tag: AnnotationTag?
    ) -> Bool {
        insertCue(
            PlaylistCue(
                id: UUID(),
                playlistID: snapshot.playlist.id,
                entryID: entryID,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                text: text,
                tag: tag
            )
        )
    }

    @discardableResult
    func updateCue(_ cue: PlaylistCue) -> Bool {
        guard let existing = snapshot.cues.first(where: { $0.id == cue.id }),
              let entry = snapshot.entries.first(where: { $0.id == existing.entryID }) else {
            errorMessage = "Cue not found."
            return false
        }
        let duration = trackDuration(for: entry)
        guard duration > 0 else {
            errorMessage = "Track duration is unavailable."
            return false
        }
        var candidate = cue
        candidate.playlistID = snapshot.playlist.id
        candidate.entryID = existing.entryID
        let otherCues = snapshot.cues.filter { $0.entryID == entry.id && $0.id != cue.id }
        do {
            let merged = try AnnotationRules.insertingCue(
                candidate,
                into: otherCues,
                entryDuration: duration
            )
            var next = snapshot
            next.cues.removeAll { $0.entryID == entry.id }
            next.cues.append(contentsOf: merged)
            return apply(next)
        } catch {
            errorMessage = "Could not update Cue: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func deleteCue(id: UUID) -> Bool {
        guard snapshot.cues.contains(where: { $0.id == id }) else { return false }
        var next = snapshot
        next.cues.removeAll { $0.id == id }
        return apply(next)
    }

    func cues(for entryID: UUID) -> [PlaylistCue] {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return [] }
        let duration = trackDuration(for: entry)
        return AnnotationRules.normalizedCues(
            snapshot.cues.filter { $0.entryID == entryID },
            entryDuration: duration
        )
    }

    func cueLabels(for entryID: UUID) -> [CueTimestampLabel] {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return [] }
        let duration = trackDuration(for: entry)
        let mapping = PlaylistTiming.mapping(
            trackDuration: duration,
            edits: edits(for: entryID)
        )
        return cues(for: entryID).map { PlaylistTiming.cueLabel($0, mapping: mapping) }
    }

    // MARK: - Segments (shared track-level)

    @discardableResult
    func insertSegment(_ segment: TrackSegment) -> Bool {
        guard let duration = trackDuration(forTrackID: segment.trackID), duration > 0 else {
            errorMessage = "Track duration is unavailable."
            return false
        }
        let existing = segments(forTrackID: segment.trackID, preferRepository: true)
        do {
            let merged = try AnnotationRules.insertingSegment(
                segment,
                into: existing,
                trackDuration: duration
            )
            var next = snapshot
            next.segmentsByTrack[segment.trackID] = merged
            return apply(next)
        } catch {
            errorMessage = "Could not add Segment: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func updateSegment(_ segment: TrackSegment) -> Bool {
        guard let duration = trackDuration(forTrackID: segment.trackID), duration > 0 else {
            errorMessage = "Track duration is unavailable."
            return false
        }
        let existing = segments(forTrackID: segment.trackID, preferRepository: true)
        guard existing.contains(where: { $0.id == segment.id }) else {
            errorMessage = "Segment not found."
            return false
        }
        let remaining = existing.filter { $0.id != segment.id }
        do {
            let merged = try AnnotationRules.insertingSegment(
                segment,
                into: remaining,
                trackDuration: duration
            )
            var next = snapshot
            next.segmentsByTrack[segment.trackID] = merged
            return apply(next)
        } catch {
            errorMessage = "Could not update Segment: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func deleteSegment(id: UUID, trackID: UUID) -> Bool {
        let existing = segments(forTrackID: trackID, preferRepository: true)
        guard existing.contains(where: { $0.id == id }) else { return false }
        var next = snapshot
        next.segmentsByTrack[trackID] = existing.filter { $0.id != id }
        return apply(next)
    }

    @discardableResult
    func deleteSegment(id: UUID) -> Bool {
        let candidateTrackIDs = Set(snapshot.segmentsByTrack.keys)
            .union(snapshot.entries.map(\.trackID))
        for trackID in candidateTrackIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
            if snapshot.segmentsByTrack[trackID]?.contains(where: { $0.id == id }) == true
                || segments(forTrackID: trackID, preferRepository: true).contains(where: { $0.id == id }) {
                return deleteSegment(id: id, trackID: trackID)
            }
        }
        return false
    }

    func segments(for entryID: UUID) -> [TrackSegment] {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return [] }
        return segments(forTrackID: entry.trackID)
    }

    func segments(forTrack trackID: UUID) -> [TrackSegment] {
        segments(forTrackID: trackID)
    }

    private func segments(
        forTrackID trackID: UUID,
        preferRepository: Bool = false
    ) -> [TrackSegment] {
        let stored: [TrackSegment]
        if preferRepository, let persisted = try? repository.loadSegments(trackID: trackID) {
            stored = persisted
        } else {
            stored = snapshot.segmentsByTrack[trackID]
                ?? (try? repository.loadSegments(trackID: trackID))
                ?? []
        }
        guard let duration = trackDuration(forTrackID: trackID), duration > 0 else {
            return stored.sorted { lhs, rhs in
                if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
        return AnnotationRules.normalizedSegments(stored, trackDuration: duration)
    }

    // MARK: - Edits

    @discardableResult
    func insertHardCut(_ edit: PlaylistEdit) -> Bool {
        insertEdit(edit, requireKind: .hardCut)
    }

    @discardableResult
    func insertHardCut(entryID: UUID, startSeconds: Double, endSeconds: Double) -> Bool {
        insertHardCut(
            PlaylistEdit(
                id: UUID(),
                playlistID: snapshot.playlist.id,
                entryID: entryID,
                kind: .hardCut,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                gainDB: 0
            )
        )
    }

    @discardableResult
    func insertHardCut(entryID: UUID, range: TimeRange) -> Bool {
        insertHardCut(
            entryID: entryID,
            startSeconds: range.start,
            endSeconds: range.end
        )
    }

    @discardableResult
    func insertLevel(_ edit: PlaylistEdit) -> Bool {
        insertEdit(edit, requireKind: .level)
    }

    @discardableResult
    func insertLevel(
        entryID: UUID,
        startSeconds: Double = 0,
        endSeconds: Double? = nil,
        gainDB: Double
    ) -> Bool {
        insertLevel(
            PlaylistEdit(
                id: UUID(),
                playlistID: snapshot.playlist.id,
                entryID: entryID,
                kind: .level,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                gainDB: gainDB
            )
        )
    }

    private func insertEdit(_ edit: PlaylistEdit, requireKind kind: PlaylistEditKind) -> Bool {
        guard edit.kind == kind else {
            errorMessage = "Edit kind mismatch."
            return false
        }
        return upsertEdit(edit)
    }

    @discardableResult
    func updateEdit(_ edit: PlaylistEdit) -> Bool {
        guard let existing = snapshot.edits.first(where: { $0.id == edit.id }) else {
            errorMessage = "Edit not found."
            return false
        }
        guard edit.entryID == existing.entryID, edit.kind == existing.kind else {
            errorMessage = "Edit cannot move between entries or change kind."
            return false
        }
        return upsertEdit(edit)
    }

    /// "Restore" for a cut/edit row: removes the edit, restoring cut audio while
    /// leaving the entry's Cues intact. Same persistence effect as `deleteEdit`.
    @discardableResult
    func restoreEdit(id: UUID) -> Bool {
        deleteEdit(id: id)
    }

    @discardableResult
    func deleteEdit(id: UUID) -> Bool {
        guard snapshot.edits.contains(where: { $0.id == id }) else { return false }
        var next = snapshot
        next.edits.removeAll { $0.id == id }
        return apply(next)
    }

    private func upsertEdit(_ edit: PlaylistEdit) -> Bool {
        guard let entry = snapshot.entries.first(where: { $0.id == edit.entryID }) else {
            errorMessage = "Playlist Entry not found."
            return false
        }
        let duration = trackDuration(for: entry)
        guard duration > 0 else {
            errorMessage = "Track duration is unavailable."
            return false
        }
        var candidate = edit
        candidate.playlistID = snapshot.playlist.id
        let existing = snapshot.edits.filter { $0.entryID == entry.id && $0.id != candidate.id }
        let normalized: [PlaylistEdit]
        do {
            switch candidate.kind {
            case .hardCut:
                normalized = try AnnotationRules.insertingHardCut(
                    candidate,
                    into: existing,
                    entryDuration: duration
                )
            case .level:
                let merged = AnnotationRules.normalizedEdits(
                    existing + [candidate],
                    entryDuration: duration
                )
                guard merged.contains(where: { $0.id == candidate.id }) else {
                    throw AnnotationRuleError.invalidRange
                }
                normalized = merged
            }
        } catch {
            errorMessage = "Could not update Edit: \(error.localizedDescription)"
            return false
        }
        var next = snapshot
        next.edits.removeAll { $0.entryID == entry.id }
        next.edits.append(contentsOf: normalized)
        return apply(next)
    }

    func edits(for entryID: UUID) -> [PlaylistEdit] {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return [] }
        let duration = trackDuration(for: entry)
        return AnnotationRules.normalizedEdits(
            snapshot.edits.filter { $0.entryID == entryID },
            entryDuration: duration
        )
    }

    // MARK: - Derived state

    func presentation(for entryID: UUID) -> PlaylistEntryPresentation? {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return nil }
        let trackTitle = tracksByID[entry.trackID]?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultTitle: String
        if let trackTitle, !trackTitle.isEmpty {
            defaultTitle = trackTitle
        } else {
            defaultTitle = tracksByID[entry.trackID] == nil ? "Unavailable Track" : "Untitled Track"
        }
        let override = entry.titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveOverride = (override?.isEmpty ?? true) ? nil : override
        return PlaylistEntryPresentation(
            entryID: entryID,
            title: effectiveOverride ?? defaultTitle,
            titleOverride: effectiveOverride,
            subtitle: entry.subtitle,
            brief: entry.brief,
            defaultTitle: defaultTitle
        )
    }

    func cueRows(for entryID: UUID) -> [PlaylistCueRow] {
        let cues = cues(for: entryID)
        let labels = cueLabels(for: entryID)
        return zip(cues, labels).map { PlaylistCueRow(cue: $0, label: $1) }
    }

    func editRows(for entryID: UUID) -> [PlaylistEditRow] {
        edits(for: entryID).map { edit in
            let startText = PlaylistTiming.timeText(edit.startSeconds)
            switch edit.kind {
            case .hardCut:
                let endText = PlaylistTiming.timeText(edit.endSeconds ?? edit.startSeconds)
                let rangeText = "\(startText)–\(endText)"
                return PlaylistEditRow(
                    edit: edit,
                    title: "Hard Cut",
                    rangeText: rangeText,
                    statusText: "In cut",
                    gainText: nil,
                    detailText: "\(rangeText) · In cut",
                    actionTitle: "Restore"
                )
            case .level:
                let rangeText: String
                if let end = edit.endSeconds {
                    rangeText = "\(startText)–\(PlaylistTiming.timeText(end))"
                } else {
                    rangeText = "Whole entry"
                }
                let gainText = String(format: "%+.1f dB", edit.gainDB)
                return PlaylistEditRow(
                    edit: edit,
                    title: "Level",
                    rangeText: rangeText,
                    statusText: nil,
                    gainText: gainText,
                    detailText: "\(rangeText) · \(gainText)",
                    actionTitle: "Delete"
                )
            }
        }
    }

    var tracklistSections: [PlaylistTracklistSection] {
        let ordered = snapshot.entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return [PlaylistEntryRole.walkIn, .main, .walkOut].map { role in
            let rows = ordered.filter { $0.role == role }.map { entry in
                let track = tracksByID[entry.trackID]
                let unavailable = track?.status != .present
                let autoGain: Double? = snapshot.playlist.autoNormalize
                    ? analysesByTrack[entry.trackID]?.appliedGainDB
                    : nil
                return PlaylistTracklistRow(
                    entry: entry,
                    title: presentation(for: entry.id)?.title ?? "Unavailable Track",
                    subtitle: entry.subtitle,
                    effectiveDuration: effectiveDuration(for: entry.id),
                    isUnavailable: unavailable,
                    cautionText: unavailable ? "Unavailable" : nil,
                    join: entry.join,
                    autoGainDB: autoGain
                )
            }
            return PlaylistTracklistSection(role: role, title: role.displayName, rows: rows)
        }
    }

    func classClock(for entryID: UUID?, effectivePosition: Double = 0) -> PlaylistClassClock {
        let ordered = snapshot.entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let durations = Dictionary(uniqueKeysWithValues: ordered.map { entry in
            let available = tracksByID[entry.trackID]?.status == .present
            return (entry.id, available ? effectiveDuration(for: entry.id) : 0)
        })
        return PlaylistTiming.classClock(
            entries: ordered,
            effectiveDurations: durations,
            currentEntryID: entryID,
            effectivePosition: effectivePosition
        )
    }

    func classRemaining(for entryID: UUID?, effectivePosition: Double = 0) -> Double {
        classClock(for: entryID, effectivePosition: effectivePosition).remaining
    }

    func effectiveDuration(for entryID: UUID) -> Double {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return 0 }
        return PlaylistTiming.effectiveDuration(
            trackDuration: trackDuration(for: entry),
            edits: snapshot.edits.filter { $0.entryID == entryID }
        )
    }

    var mainDuration: Double {
        playbackProgram(skipUnavailable: true).mainDuration
    }

    var catalogSummary: PlaylistCatalogCard {
        let ordered = snapshot.entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let coverTrackIDs = Array(
            ordered.filter { $0.role == .main }.prefix(4).map(\.trackID)
        )
        return PlaylistCatalogCard(
            playlist: snapshot.playlist,
            coverTrackIDs: coverTrackIDs,
            duration: mainDuration,
            entryCount: snapshot.entries.count,
            hasUnavailable: !preflight().unavailableEntryIDs.isEmpty
        )
    }

    func preflight() -> PlaylistPreflight {
        let ordered = normalizeEntries(snapshot.entries)
        var unavailable: [UUID] = []
        var playableCount = 0
        for entry in ordered {
            guard let track = tracksByID[entry.trackID], track.status == .present else {
                unavailable.append(entry.id)
                continue
            }
            playableCount += 1
        }
        return PlaylistPreflight(
            unavailableEntryIDs: unavailable,
            playableEntryCount: playableCount
        )
    }

    func playbackProgram(skipUnavailable: Bool = true) -> PlaybackProgram {
        PlaybackProgramBuilder.build(
            playlist: snapshot.playlist,
            entries: snapshot.entries,
            tracks: tracksByID,
            segments: snapshot.segmentsByTrack,
            cues: snapshot.cues,
            edits: snapshot.edits,
            analyses: analysesByTrack,
            skipUnavailable: skipUnavailable
        )
    }

    func track(for entryID: UUID) -> Track? {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return nil }
        return tracksByID[entry.trackID]
    }

    func track(for entry: PlaylistEntry) -> Track? {
        tracksByID[entry.trackID]
    }

    func track(forTrackID trackID: UUID) -> Track? {
        tracksByID[trackID]
    }

    // MARK: - Duration helpers

    private func trackDuration(for entry: PlaylistEntry) -> Double {
        trackDuration(forTrackID: entry.trackID) ?? 0
    }

    private func trackDuration(forTrackID trackID: UUID) -> Double? {
        var track = tracksByID[trackID]
        if track == nil {
            track = try? repository.loadTrack(id: trackID)
            if let loaded = track {
                tracksByID[trackID] = loaded
            }
        }
        guard let track,
              track.sampleRate.isFinite,
              track.sampleRate > 0,
              track.durationFrames > 0 else {
            return nil
        }
        let seconds = Double(track.durationFrames) / track.sampleRate
        guard seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }
}
