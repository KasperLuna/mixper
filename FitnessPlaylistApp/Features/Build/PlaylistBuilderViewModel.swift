import Foundation
import Combine

/// Playlist builder: reorder, segments, target-duration/overrun, notes and the
/// Go Live preflight gate.
///
/// The preflight is the single authority Live uses to start. It blocks on
/// **any** `ResolveDiagnostic` (named) and on any track that is `.missing` or
/// whose resolved file is absent. Unmeasured/unanalyzed tracks are allowed
/// (placeholders); they never block by themselves.
@MainActor
final class PlaylistBuilderViewModel: ObservableObject {
    struct GoLivePreflight: Equatable {
        enum Blocker: Equatable {
            case diagnostic(String)
            case missingFile(trackName: String)
        }

        var blockers: [Blocker]

        var canGoLive: Bool { blockers.isEmpty }

        var names: [String] {
            blockers.map { blocker in
                switch blocker {
                case let .diagnostic(message): return message
                case let .missingFile(trackName): return "Missing file: \(trackName)"
                }
            }
        }
    }

    @Published private(set) var playlist: Playlist
    @Published private(set) var entries: [PlaylistEntry]
    @Published private(set) var cuts: [UUID: Cut]
    @Published private(set) var analyses: [String: AudioAnalysis]
    @Published var notes: String
    @Published private(set) var songDetails: [UUID: SongDetail]
    @Published private(set) var songSections: [UUID: [SongSection]]
    @Published var selectedTrackItemID: UUID?
    @Published private(set) var revision: Int
    /// `nil` = no target set; no overrun warning.
    @Published var targetDurationSeconds: Double? = nil

    private let repository: BuildRepository?
    private let fileExists: (URL) -> Bool

    init(
        playlist: Playlist,
        entries: [PlaylistEntry],
        cuts: [UUID: Cut],
        analyses: [String: AudioAnalysis],
        songDetails: [UUID: SongDetail] = [:],
        songSections: [UUID: [SongSection]] = [:],
        repository: BuildRepository? = nil,
        fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) {
        self.playlist = playlist
        self.entries = entries
        self.cuts = cuts
        self.analyses = analyses
        self.songDetails = songDetails
        self.songSections = songSections
        self.selectedTrackItemID = nil
        self.revision = 0
        self.notes = playlist.notes
        self.repository = repository
        self.fileExists = fileExists
    }

    convenience init(repository: BuildRepository, playlistID: UUID) throws {
        guard let playlist = try repository.loadPlaylist(id: playlistID) else {
            throw BuildRepositoryError.playlistNotFound(playlistID)
        }
        let entries = try repository.loadEntries(playlistID: playlistID)
        var cuts: [UUID: Cut] = [:]
        for id in Self.cutIDs(in: entries) {
            if let cut = try repository.loadCut(id: id) { cuts[id] = cut }
        }
        self.init(
            playlist: playlist,
            entries: entries,
            cuts: cuts,
            analyses: try repository.loadLatestAnalyses(),
            songDetails: try repository.loadSongDetails(playlistID: playlistID),
            songSections: try repository.loadSongSections(playlistID: playlistID),
            repository: repository
        )
        revision = 1
    }

    // MARK: - Song workspace selection and cue-sheet state

    var selectedTrackEntry: PlaylistEntry? {
        guard let id = selectedTrackItemID else { return nil }
        return entries.first { $0.item.id == id && Self.isTrack($0.item.kind) }
    }

    func selectTrack(itemID: UUID?) {
        guard let itemID,
              entries.contains(where: { $0.item.id == itemID && Self.isTrack($0.item.kind) }) else {
            selectedTrackItemID = nil
            return
        }
        selectedTrackItemID = itemID
    }

    func detail(for itemID: UUID) -> SongDetail {
        songDetails[itemID] ?? SongDetail(
            playlistItemID: itemID,
            titleOverride: nil,
            subtitle: "",
            brief: ""
        )
    }

    func sections(for itemID: UUID) -> [SongSection] {
        songSections[itemID] ?? []
    }

    func updateSongDetail(
        itemID: UUID,
        titleOverride: String?,
        subtitle: String,
        brief: String
    ) throws {
        guard let repository else { throw BuildRepositoryError.playlistNotFound(playlist.id) }
        try repository.updateSongDetail(
            playlistID: playlist.id,
            itemID: itemID,
            titleOverride: titleOverride,
            subtitle: subtitle,
            brief: brief
        )
        try refresh()
    }

    @discardableResult
    func addSongSection(
        itemID: UUID,
        startSeconds: Double,
        endSeconds: Double?,
        tag: CueTag,
        note: String
    ) throws -> SongSection {
        guard let repository else { throw BuildRepositoryError.playlistNotFound(playlist.id) }
        let section = try repository.addSongSection(
            playlistID: playlist.id,
            itemID: itemID,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            tag: tag,
            note: note
        )
        try refresh()
        return section
    }

    func updateSongSection(
        itemID: UUID,
        sectionID: UUID,
        startSeconds: Double,
        endSeconds: Double?,
        tag: CueTag,
        note: String
    ) throws {
        guard let repository else { throw BuildRepositoryError.playlistNotFound(playlist.id) }
        try repository.updateSongSection(
            playlistID: playlist.id,
            itemID: itemID,
            sectionID: sectionID,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            tag: tag,
            note: note
        )
        try refresh()
    }

    func deleteSongSection(itemID: UUID, sectionID: UUID) throws {
        guard let repository else { throw BuildRepositoryError.playlistNotFound(playlist.id) }
        try repository.deleteSongSection(
            playlistID: playlist.id,
            itemID: itemID,
            sectionID: sectionID
        )
        try refresh()
    }

    // MARK: - Ordering helpers for the view

    /// Items that are not contained by a segment, in playlist order.
    var topLevelEntries: [PlaylistEntry] {
        let children = segmentChildIDs
        return entries
            .filter { !children.contains($0.item.id) }
            .sorted { $0.item.position < $1.item.position }
    }

    /// A segment's children in declared order.
    func children(of segmentID: UUID) -> [PlaylistEntry] {
        guard let segment = entries.first(where: { $0.item.id == segmentID }),
              case let .segment(_, _, _, childIDs) = segment.item.kind else {
            return []
        }
        let byID = Dictionary(entries.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        return childIDs.compactMap { byID[$0] }
    }

    private var segmentChildIDs: Set<UUID> {
        Set(entries.flatMap { entry -> [UUID] in
            guard case let .segment(_, _, _, ids) = entry.item.kind else { return [] }
            return ids
        })
    }

    // MARK: - Resolution / duration

    var program: [ResolvedItem] {
        PlaylistScheduler.resolveWithDiagnostics(
            playlist: playlist,
            items: entries,
            cuts: cuts,
            analyses: analyses
        ).items
    }

    var diagnostics: [ResolveDiagnostic] {
        PlaylistScheduler.resolveWithDiagnostics(
            playlist: playlist,
            items: entries,
            cuts: cuts,
            analyses: analyses
        ).diagnostics
    }

    /// Sum of resolved items, including segment containers and their silence
    /// remainders (the spec's class clock).
    var computedDurationSeconds: Double {
        program.reduce(0) { $0 + $1.durationSeconds }
    }

    var hasOverrun: Bool {
        guard let target = targetDurationSeconds, target > 0 else { return false }
        return computedDurationSeconds > target + 0.000_001
    }

    // MARK: - Go Live preflight

    func preflight() -> GoLivePreflight {
        var blockers: [GoLivePreflight.Blocker] = diagnostics.map {
            .diagnostic($0.message)
        }

        var trackMap: [UUID: Track] = [:]
        for entry in entries {
            if let track = entry.track { trackMap[track.id] = track }
        }

        var seen = Set<UUID>()
        for item in program where !item.isSilence {
            guard let trackID = item.trackID else { continue }
            guard seen.insert(trackID).inserted else { continue }
            guard let track = trackMap[trackID] else { continue }
            let url = item.url
            let absent = url.map { !fileExists($0) } ?? true
            if track.status == .missing || absent {
                let name = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
                blockers.append(.missingFile(
                    trackName: name.isEmpty
                        ? (url?.lastPathComponent ?? "Untitled track")
                        : name
                ))
            }
        }

        return GoLivePreflight(blockers: blockers)
    }

    /// Live never starts from a blocked preflight; the caller receives `nil`.
    func makeLiveProgram() -> [ResolvedItem]? {
        preflight().canGoLive ? program : nil
    }

    // MARK: - Mutations (persist + append undo event via the repository)

    func addTrack(_ track: Track, at index: Int? = nil) throws {
        guard let repository else { return }
        try repository.addTrack(
            playlistID: playlist.id,
            trackID: track.id,
            at: index
        )
        try refresh()
    }

    /// Append a track to an existing segment container (the repo call is the
    /// same one used by the segment builder affordance).
    func addTrack(_ trackID: UUID, toSegmentID segmentID: UUID) throws {
        guard let repository else { return }
        try repository.addTrackToSegment(
            playlistID: playlist.id,
            segmentID: segmentID,
            trackID: trackID
        )
        try refresh()
    }

    func addSegment(name: String, durationSeconds: Double, at index: Int? = nil) throws {
        guard let repository else { return }
        try repository.addSegment(
            playlistID: playlist.id,
            name: name,
            durationSeconds: durationSeconds,
            at: index
        )
        try refresh()
    }

    func resizeSegment(id: UUID, durationSeconds: Double) throws {
        guard let repository else { return }
        try repository.resizeSegment(
            playlistID: playlist.id,
            segmentID: id,
            durationSeconds: durationSeconds
        )
        try refresh()
    }

    func removeItem(id: UUID) throws {
        guard let repository else { return }
        try repository.removeItem(playlistID: playlist.id, itemID: id)
        try refresh()
    }

    func moveItem(id: UUID, to index: Int) throws {
        guard let repository else { return }
        try repository.moveItem(playlistID: playlist.id, itemID: id, to: index)
        try refresh()
    }

    func updateNotes(_ newNotes: String) throws {
        notes = newNotes
        guard let repository else { return }
        try repository.updateNotes(playlistID: playlist.id, notes: newNotes)
        try refresh()
    }

    @discardableResult
    func undo() throws -> Bool {
        guard let repository else { return false }
        let didUndo = try repository.undo(playlistID: playlist.id)
        if didUndo { try refresh() }
        return didUndo
    }

    /// Whether the next undo would remove the selected song from the playlist
    /// (and therefore invalidate `selectedTrackItemID`).
    func undoWouldClearSelection() -> Bool {
        guard let repository, let selectedTrackItemID else { return false }
        return (try? repository.undoWouldRemoveItem(
            playlistID: playlist.id,
            itemID: selectedTrackItemID
        )) ?? false
    }

    func refresh() throws {
        guard let repository else { return }
        playlist = try repository.loadPlaylist(id: playlist.id) ?? playlist
        entries = try repository.loadEntries(playlistID: playlist.id)
        var reloadedCuts: [UUID: Cut] = [:]
        for id in Self.cutIDs(in: entries) {
            if let cut = try repository.loadCut(id: id) { reloadedCuts[id] = cut }
        }
        cuts = reloadedCuts
        analyses = try repository.loadLatestAnalyses()
        notes = playlist.notes
        songDetails = try repository.loadSongDetails(playlistID: playlist.id)
        songSections = try repository.loadSongSections(playlistID: playlist.id)
        if let selectedTrackItemID,
           !entries.contains(where: {
               $0.item.id == selectedTrackItemID && Self.isTrack($0.item.kind)
           }) {
            self.selectedTrackItemID = nil
        }
        revision += 1
    }

    // MARK: - Analysis callbacks (hop to main before publishing)

    nonisolated func handleAnalysisProgress(trackID: UUID, analysis: AudioAnalysis?) {
        Task { @MainActor in
            self.applyAnalysis(trackID: trackID, analysis: analysis)
        }
    }

    func applyAnalysis(trackID: UUID, analysis: AudioAnalysis?) {
        guard let analysis,
              let hash = entries.compactMap(\.track).first(where: { $0.id == trackID })?.contentSHA256
        else { return }
        analyses[hash] = analysis
        if selectedTrackEntry?.track?.id == trackID {
            revision += 1
        }
    }

    // MARK: - Editor presentation seams

    /// Builds the cut editor for a track row. An uncut row starts from a
    /// whole-track cut so the first save writes a real fork.
    func makeCutEditorViewModel(for entry: PlaylistEntry) -> CutEditorViewModel? {
        guard entries.contains(where: { $0.item.id == entry.item.id }) else { return nil }
        guard let repository, let track = entry.track,
              case let .track(_, cutID, _) = entry.item.kind else { return nil }
        let cut: Cut
        if let cutID, let existing = cuts[cutID] {
            cut = existing
        } else {
            cut = Cut(
                id: UUID(),
                inFrame: 0,
                outFrame: track.durationFrames,
                fadeInSeconds: 2,
                fadeOutSeconds: 2
            )
        }
        return CutEditorViewModel(
            playlistID: playlist.id,
            item: entry.item,
            track: track,
            cut: cut,
            repository: repository
        )
    }

    func makeReviewQueueViewModel() -> ReviewQueueViewModel? {
        guard let repository else { return nil }
        return try? ReviewQueueViewModel(repository: repository)
    }

    // MARK: - Helpers

    private static func isTrack(_ kind: PlaylistItem.Kind) -> Bool {
        if case .track = kind { return true }
        return false
    }

    private static func cutIDs(in entries: [PlaylistEntry]) -> Set<UUID> {
        Set(entries.compactMap { entry -> UUID? in
            if case let .track(_, cutID, _) = entry.item.kind { return cutID }
            return nil
        })
    }
}
