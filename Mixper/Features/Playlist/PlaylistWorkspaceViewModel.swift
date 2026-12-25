import Foundation
import Combine

struct PlaylistPreflight: Equatable {
    let unavailableEntryIDs: [UUID]
    let playableEntryCount: Int
    let totalEntryCount: Int

    var isEmptyPlaylist: Bool {
        totalEntryCount == 0
    }

    var canContinueSkippingUnavailable: Bool {
        playableEntryCount > 0 && !unavailableEntryIDs.isEmpty
    }

    var blocksLive: Bool {
        playableEntryCount == 0
    }
}

struct PlaylistPreflightUnavailableEntry: Identifiable, Equatable {
    let entryID: UUID
    let title: String
    let role: PlaylistEntryRole
    let roleLabel: String

    var id: UUID { entryID }
    var cautionText: String { "Unavailable" }
}

struct PlaylistPreflightDialog: Identifiable, Equatable {
    enum Kind: Equatable {
        case emptyPlaylist
        case allUnavailable
        case partialUnavailable
    }

    let playlistID: UUID
    let preflight: PlaylistPreflight
    let unavailableEntries: [PlaylistPreflightUnavailableEntry]
    let playableEntryCount: Int

    var id: UUID { playlistID }
    var blocksLive: Bool { preflight.blocksLive }
    var canContinueWithoutUnavailable: Bool { preflight.canContinueSkippingUnavailable }
    var backButtonTitle: String { "Back to Edit" }

    var kind: Kind {
        if preflight.totalEntryCount == 0 { return .emptyPlaylist }
        if playableEntryCount == 0 { return .allUnavailable }
        return .partialUnavailable
    }

    var title: String {
        switch kind {
        case .emptyPlaylist:
            return "Add Tracks to Go Live"
        case .allUnavailable:
            return "Tracks Are Unavailable"
        case .partialUnavailable:
            return "Some Tracks Are Unavailable"
        }
    }

    var message: String {
        switch kind {
        case .emptyPlaylist:
            return "This Playlist is empty. Add Tracks, then go Live."
        case .allUnavailable:
            return "Every Track in this Playlist is unavailable. Relink or remove them in Edit Mode before going Live."
        case .partialUnavailable:
            let count = unavailableEntries.count
            let noun = count == 1 ? "entry is" : "entries are"
            return "\(count) unavailable \(noun) skipped if you continue. They stay in the Live tracklist marked Unavailable."
        }
    }

    var addTracksButtonTitle: String? {
        kind == .emptyPlaylist ? "Add Tracks" : nil
    }

    var continueButtonTitle: String? {
        canContinueWithoutUnavailable ? "Continue Without Unavailable Tracks" : nil
    }
}

struct LiveLaunchPlan: Equatable {
    let playlistID: UUID
    let playlistName: String
    let notes: String
    let program: PlaybackProgram
    let traversal: LiveTraversal
    let seed: LivePosition?
    let skippedUnavailableCount: Int

    var info: LiveProgramInfo {
        LiveProgramInfo(playlistName: playlistName, notes: notes, traversal: traversal)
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

enum WaveformSelectionOption: String, CaseIterable, Identifiable, Equatable {
    case cue
    case segment
    case edit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cue: return "Cue"
        case .segment: return "Segment"
        case .edit: return "Edit"
        }
    }

    var subtitle: String {
        switch self {
        case .cue: return "Note/time marker for this playlist"
        case .segment: return "Reusable range saved to this track"
        case .edit: return "Cut or volume change"
        }
    }

    var systemImage: String {
        switch self {
        case .cue: return "flag"
        case .segment: return "rectangle.split.3x1"
        case .edit: return "scissors"
        }
    }
}

enum WaveformEditOption: String, CaseIterable, Identifiable, Equatable {
    case cut
    case level

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cut: return "Hard Cut"
        case .level: return "Volume (Level)"
        }
    }

    var subtitle: String {
        switch self {
        case .cut: return "Remove audio range from playback"
        case .level: return "Changes loudness over a range or the whole track"
        }
    }

    var systemImage: String {
        switch self {
        case .cut: return "scissors"
        case .level: return "slider.horizontal.3"
        }
    }
}

enum InlineAnnotationAction: Equatable {
    case cue
    case segment
    case cut
    case volume
}

enum InlineAnnotationOutcome: Equatable {
    case presented
    case created
    case needsRange
    case rejected
    case unavailable
}

enum WaveformLevelScope: String, Equatable {
    case range
    case wholeTrack

    var title: String {
        switch self {
        case .range: return "Range"
        case .wholeTrack: return "Whole track"
        }
    }
}

enum WaveformSelectionAction: Equatable {
    case cue(text: String, tag: AnnotationTag?)
    case segment(name: String, tag: AnnotationTag)
    case hardCut
    case level(gainDB: Double, scope: WaveformLevelScope)
}

enum WorkspaceAnnotationSelection: Equatable {
    case cue(UUID)
    case segment(UUID)
    case edit(UUID)
}

enum WorkspaceWaveformPopover: Equatable {
    case selection(SelectionRequest)
    case editChoice(SelectionRequest)
    case cueForm(range: TimeRange, cueID: UUID?)
    case segmentForm(range: TimeRange, segmentID: UUID?)
    case levelForm(range: TimeRange?, editID: UUID?, scope: WaveformLevelScope)
    case cutForm(range: TimeRange, editID: UUID)
}

extension WorkspaceWaveformPopover: Identifiable {
    var id: String {
        switch self {
        case let .selection(request):
            return "selection-\(request.id.uuidString)"
        case let .editChoice(request):
            return "edit-\(request.id.uuidString)"
        case let .cueForm(range, cueID):
            return "cue-\(cueID?.uuidString ?? "new")-\(range.start)-\(range.end)"
        case let .segmentForm(range, segmentID):
            return "segment-\(segmentID?.uuidString ?? "new")-\(range.start)-\(range.end)"
        case let .levelForm(range, editID, scope):
            return "level-\(editID?.uuidString ?? "new")-\(range?.start ?? -1)-\(range?.end ?? -1)-\(scope.rawValue)"
        case let .cutForm(range, editID):
            return "cut-\(editID.uuidString)-\(range.start)-\(range.end)"
        }
    }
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

    var classTimeExplanation: String {
        switch self {
        case .walkIn:
            return "Walk-in plays before class and is not counted in class time."
        case .main:
            return "Main plays during class and counts toward class time."
        case .walkOut:
            return "Walk-out plays after class and is not counted in class time."
        }
    }
}

typealias LiveSessionFactory = @MainActor (LiveLaunchPlan) -> LiveViewModel

/// Live workspace state for one Playlist: auto-saving mutations through
/// `AnnotationRules`/`PlaylistTiming`, shared track Segments, preflight, and
/// session-only undo/redo. No explicit Save step and no draft coordinator.
@MainActor
final class PlaylistWorkspaceViewModel: ObservableObject {
    static let sharedSegmentHint =
        "Saving a Segment updates this track everywhere it is used, including other Playlists."

    @Published private(set) var snapshot: PlaylistSnapshot
    @Published var searchText: String = ""
    @Published var selectedEntryID: UUID?
    @Published var mode: WorkspaceMode = .edit {
        didSet {
            guard mode != oldValue else { return }
            if mode != .edit {
                editPreview.pause()
            }
            if mode == .edit {
                refreshOutput()
            }
            syncWaveformEditor()
            onModeChanged?(mode)
        }
    }
    @Published private(set) var tracksByID: [UUID: Track] = [:]
    @Published private(set) var errorMessage: String?
    @Published private(set) var pendingReAdd: PendingReAddRequest?
    @Published private(set) var addNotice: String?
    @Published var waveformPopover: WorkspaceWaveformPopover?
    @Published private(set) var selectedAnnotation: WorkspaceAnnotationSelection?
    @Published private(set) var preflightDialog: PlaylistPreflightDialog?
    @Published private(set) var pendingLiveExitConfirmation: LiveExitAction?
    @Published var isAddTracksPickerPresented = false
    @Published private(set) var liveViewModel: LiveViewModel?
    @Published private(set) var output: LiveOutputInfo = LiveOutputInfo()

    let waveformEditor: WaveformEditorViewModel
    let editPreview: EditPreviewController

    /// Fired when this workspace changes track-level Segments, including via
    /// undo/redo, so other Playlists using the Track can refresh.
    var onSegmentsChanged: ((UUID, [TrackSegment]) -> Void)?
    /// Fired on Edit↔Live transitions so the owning shell can coordinate
    /// engines, analysis pause, and Source Folder imports.
    var onModeChanged: ((WorkspaceMode) -> Void)?
    /// Set by the owning shell so a confirmed Live Back closes the workspace.
    var onRequestCloseWorkspace: (() -> Void)?

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    let playlistID: UUID

    private let store: LibraryStore
    private let repository: LibraryRepository
    private let playlistRepository: PlaylistRepository
    private let analysisStore: LibraryAnalysisStore
    private let playbackEngine: PlaybackControlling
    private let outputProvider: LiveOutputProviding
    private let liveSessionFactory: LiveSessionFactory?
    private var analysesByTrack: [UUID: AudioAnalysis] = [:]
    private var beatsByTrack: [UUID: [Beat]] = [:]
    private var peaksByContentSHA: [String: WaveformPeaks] = [:]
    private var history = PlaylistHistory<PlaylistSnapshot>()
    private var analysisMonitorCancellable: AnyCancellable?
    private var waveformAvailabilityCancellable: AnyCancellable?
    private var previewCancellable: AnyCancellable?
    private var waveformPlayheadCancellable: AnyCancellable?
    private var previewSourceCancellable: AnyCancellable?
    private var previewEntryCancellable: AnyCancellable?
    private var isFollowingPreviewEntry = false
    private var isSyncingPlayhead = false
    private var livePlanProgram: PlaybackProgram?
    private var livePlanTraversal: LiveTraversal?
    private var livePlanPlaylistName: String?
    private var livePlanSkipUnavailable: Bool?
    private var pendingRestoreHold = false
    private var editReturnBaseline: (entryID: UUID, sourceSeconds: Double)?

    init(
        playlistID: UUID,
        store: LibraryStore,
        repository: LibraryRepository,
        playlistRepository: PlaylistRepository,
        analysisMonitor: AnalysisMonitor? = nil,
        waveformAvailabilityPublisher: AnyPublisher<Void, Never>? = nil,
        playbackEngine: PlaybackControlling = PlaybackEngine(),
        liveSessionFactory: LiveSessionFactory? = nil,
        outputProvider: LiveOutputProviding = SystemOutputDeviceProvider()
    ) {
        self.playlistID = playlistID
        self.store = store
        self.repository = repository
        self.playlistRepository = playlistRepository
        self.analysisStore = LibraryAnalysisStore(store: store)
        self.playbackEngine = playbackEngine
        self.outputProvider = outputProvider
        self.liveSessionFactory = liveSessionFactory
        self.waveformEditor = WaveformEditorViewModel(interactionMode: .playlist)
        self.editPreview = EditPreviewController(engine: playbackEngine)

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
        refreshOutput()
        syncWaveformEditor()
        previewCancellable = editPreview.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                self?.objectWillChange.send()
            }
        }
        waveformPlayheadCancellable = waveformEditor.$playheadSourceSeconds.sink { [weak self] source in
            self?.waveformPlayheadDidChange(source)
        }
        previewSourceCancellable = editPreview.$sourcePosition.sink { [weak self] source in
            self?.previewSourceDidChange(source)
        }
        previewEntryCancellable = editPreview.$currentEntryID.sink { [weak self] entryID in
            self?.previewEntryDidChange(entryID)
        }
        if let analysisMonitor {
            analysisMonitorCancellable = analysisMonitor.objectWillChange.sink { [weak self] _ in
                Task { @MainActor in
                    self?.refreshTrackCatalog()
                }
            }
        }
        if let waveformAvailabilityPublisher {
            waveformAvailabilityCancellable = waveformAvailabilityPublisher.sink { [weak self] _ in
                Task { @MainActor in
                    self?.refreshTrackCatalog()
                }
            }
        }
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
            peaksByContentSHA = [:]
            let refreshed = canonicalized(loaded, loadSegments: true)
            history = PlaylistHistory<PlaylistSnapshot>()
            snapshot = refreshed
            if let selectedEntryID, !refreshed.entries.contains(where: { $0.id == selectedEntryID }) {
                self.selectedEntryID = nil
            }
            errorMessage = nil
            syncWaveformEditor()
            refreshEditPreview()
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
            var beats: [UUID: [Beat]] = [:]
            for track in tracksByID.values {
                if let analysis = analysesByHash[track.contentSHA256] {
                    mapped[track.id] = analysis
                }
                if let trackBeats = try? repository.loadBeats(
                    contentSHA256: track.contentSHA256
                ), !trackBeats.isEmpty {
                    beats[track.id] = trackBeats
                }
            }
            analysesByTrack = mapped
            beatsByTrack = beats
        } catch {
            analysesByTrack = [:]
            beatsByTrack = [:]
        }
    }

    /// Refreshes Tracks/analyses/beat grids while keeping Playlist snapshot,
    /// session undo/redo history, selection, popover, and playhead intact.
    func refreshTrackCatalog() {
        reloadTracksAndAnalyses()
        refreshSelectedWaveformFromCatalog()
    }

    private func refreshSelectedWaveformFromCatalog() {
        guard let entryID = selectedEntryID,
              let entry = snapshot.entries.first(where: { $0.id == entryID }) else { return }
        guard let track = tracksByID[entry.trackID] else { return }
        if waveformEditor.track != track {
            waveformEditor.track = track
        }
        let peaks = loadPeaks(for: track)
        if waveformEditor.peaks != peaks {
            waveformEditor.peaks = peaks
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
            _ = history.redo(current: restored)
            errorMessage = "Could not undo: \(error.localizedDescription)"
            return
        }
        snapshot = restored
        notifySegmentsChanged(from: previous, to: restored)
        syncWaveformEditor()
        refreshEditPreview()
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
            _ = history.undo(current: restored)
            errorMessage = "Could not redo: \(error.localizedDescription)"
            return
        }
        snapshot = restored
        notifySegmentsChanged(from: previous, to: restored)
        syncWaveformEditor()
        refreshEditPreview()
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
                syncWaveformEditor()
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
        syncWaveformEditor()
        refreshEditPreview()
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
            resetWaveformInteraction()
            editPreview.reset()
            syncWaveformEditor()
            return
        }
        guard snapshot.entries.contains(where: { $0.id == id }) else { return }
        if selectedEntryID != id {
            resetWaveformInteraction()
            selectedEntryID = id
            syncWaveformEditor()
            loadPreviewForSelection(preservingSourcePosition: false)
        }
    }

    func selectEntry(_ id: UUID?) {
        selectEntry(id: id)
    }

    func selectPreviousEntry() {
        selectAdjacentEntry(offset: -1)
    }

    func selectNextEntry() {
        selectAdjacentEntry(offset: 1)
    }

    func pausePreview() {
        editPreview.pause()
    }

    /// Restores the Edit preview program after another preview surface
    /// (Track Inspector) temporarily used the shared preview engine.
    func reloadPreviewAfterExternalEngineUse() {
        guard mode == .edit else { return }
        refreshEditPreview()
    }

    private func selectAdjacentEntry(offset: Int) {
        let entries = snapshot.entries
        guard !entries.isEmpty else { return }
        if let selected = selectedEntryID,
           let index = entries.firstIndex(where: { $0.id == selected }) {
            let target = min(max(index + offset, 0), entries.count - 1)
            selectEntry(id: entries[target].id)
        } else {
            let target = offset >= 0 ? entries.first?.id : entries.last?.id
            if let target {
                selectEntry(id: target)
            }
        }
    }

    private func refreshEditPreview() {
        guard mode == .edit else {
            editPreview.reset()
            return
        }
        loadPreviewForSelection(preservingSourcePosition: true)
    }

    private func loadPreviewForSelection(preservingSourcePosition: Bool) {
        guard let selectedEntryID,
              let entry = snapshot.entries.first(where: { $0.id == selectedEntryID }),
              let program = previewProgram(for: entry),
              let programEntry = program.entries.first(where: { $0.id == entry.id }) else {
            editPreview.reset()
            return
        }
        let previousSource = waveformEditor.playheadSourceSeconds
        let wasSyncing = isSyncingPlayhead
        isSyncingPlayhead = true
        defer { isSyncingPlayhead = wasSyncing }

        editPreview.load(program: program, entryID: entry.id, atEffectiveTime: 0)
        if preservingSourcePosition {
            let mapping = programEntry.sourceMapping
            let snapped = mapping.nearestPlayableSourceTime(to: previousSource) ?? 0
            if let effective = mapping.effectiveTime(forSourceTime: snapped) {
                editPreview.seek(effectiveTime: effective)
            }
        }
        waveformEditor.seek(toSourceTime: editPreview.sourcePosition)
    }

    /// Explicit Play: with no selected Entry, selects the first playable Entry
    /// in canonical order and starts preview. Selection alone never autoplays.
    func toggleEditPreviewPlayback() {
        guard mode == .edit else { return }
        let needsSelection: Bool = {
            guard let id = selectedEntryID,
                  let entry = snapshot.entries.first(where: { $0.id == id }) else { return true }
            return tracksByID[entry.trackID]?.status != .present
        }()
        if needsSelection {
            let ordered = normalizeEntries(snapshot.entries)
            guard let first = ordered.first(where: {
                tracksByID[$0.trackID]?.status == .present
            }) ?? ordered.first else { return }
            guard first.id != selectedEntryID else {
                editPreview.togglePlay()
                return
            }
            selectEntry(id: first.id)
        }
        editPreview.togglePlay()
    }

    func setPreviewVolume(_ db: Double) {
        editPreview.setVolume(db)
    }

    /// Playback crossing into the next Entry follows the audible Entry in the
    /// workspace without reloading/restarting the engine.
    private func previewEntryDidChange(_ entryID: UUID?) {
        guard !isFollowingPreviewEntry,
              mode == .edit,
              editPreview.isPlaying,
              let entryID,
              entryID != selectedEntryID,
              snapshot.entries.contains(where: { $0.id == entryID }) else { return }
        isFollowingPreviewEntry = true
        defer { isFollowingPreviewEntry = false }
        resetWaveformInteraction()
        selectedEntryID = entryID
        syncWaveformEditor()
    }

    private func waveformPlayheadDidChange(_ source: Double) {
        guard !isSyncingPlayhead else { return }
        // During a waveform press/drag the pointer updates the visual playhead
        // continuously; commit a single audio seek on release instead of
        // restarting preview on every move.
        guard !waveformEditor.isPointerActive else { return }
        guard selectedEntryID != nil, editPreview.duration > 0 else { return }
        let wasSyncing = isSyncingPlayhead
        isSyncingPlayhead = true
        defer { isSyncingPlayhead = wasSyncing }
        editPreview.seek(toSourceTime: source)
    }

    private func previewSourceDidChange(_ source: Double) {
        guard !isSyncingPlayhead, mode == .edit else { return }
        let wasSyncing = isSyncingPlayhead
        isSyncingPlayhead = true
        defer { isSyncingPlayhead = wasSyncing }
        waveformEditor.seek(toSourceTime: source)
    }

    /// Full Playlist program for Edit preview so real Joins/transitions are
    /// audible. Starting at the selected Entry is handled by EditPreviewController.
    private func previewProgram(for entry: PlaylistEntry) -> PlaybackProgram? {
        let program = PlaybackProgramBuilder.build(
            playlist: snapshot.playlist,
            entries: snapshot.entries,
            tracks: tracksByID,
            segments: snapshot.segmentsByTrack,
            cues: snapshot.cues,
            edits: snapshot.edits,
            analyses: analysesByTrack,
            beatsByTrack: beatsByTrack,
            skipUnavailable: true
        )
        guard program.entries.contains(where: { $0.id == entry.id }) else { return nil }
        return program
    }

    @discardableResult
    func addTracks(
        _ trackIDs: [UUID],
        role: PlaylistEntryRole = .main,
        copies: [UUID: UUID] = [:]
    ) -> Bool {
        guard !trackIDs.isEmpty else { return false }
        var next = snapshot
        var copiedCues: [PlaylistCue] = []
        let newEntries = trackIDs.map { trackID -> PlaylistEntry in
            let entryID = UUID()
            var subtitle = ""
            var brief = ""
            if let sourceEntryID = copies[trackID],
               let copy = try? playlistRepository.presentationCopy(entryID: sourceEntryID) {
                subtitle = copy.subtitle
                brief = copy.brief
                for cue in copy.cues {
                    copiedCues.append(
                        PlaylistCue(
                            id: UUID(),
                            playlistID: snapshot.playlist.id,
                            entryID: entryID,
                            startSeconds: cue.startSeconds,
                            endSeconds: cue.endSeconds,
                            text: cue.text,
                            tag: cue.tag
                        )
                    )
                }
            }
            return PlaylistEntry(
                id: entryID,
                playlistID: snapshot.playlist.id,
                trackID: trackID,
                role: role,
                position: 0,
                titleOverride: nil,
                subtitle: subtitle,
                brief: brief,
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
        next.cues.append(contentsOf: copiedCues)
        return apply(next)
    }

    func requestAddTracks(_ trackIDs: [UUID], role: PlaylistEntryRole = .main) {
        guard !trackIDs.isEmpty else { return }
        do {
            var titles: [UUID: String] = [:]
            for id in trackIDs {
                titles[id] = tracksByID[id]?.title
                    ?? (try? repository.loadTrack(id: id))?.title
                    ?? ""
            }
            let assessment = try ReAddCopyPlanner.assess(
                trackIDs: trackIDs,
                playlistID: snapshot.playlist.id,
                trackTitles: titles,
                repository: playlistRepository
            )
            if let request = ReAddCopyPlanner.pendingRequest(
                from: assessment,
                playlistID: snapshot.playlist.id,
                playlistName: snapshot.playlist.name,
                trackIDs: trackIDs,
                role: role
            ) {
                pendingReAdd = request
                return
            }
            if addTracks(trackIDs, role: role) {
                addNotice = ReAddCopyPlanner.duplicateNotice(
                    for: assessment.alreadyInPlaylistTitles,
                    playlistName: snapshot.playlist.name
                )
            }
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
        if addTracks(request.trackIDs, role: request.role, copies: copies) {
            pendingReAdd = nil
            addNotice = ReAddCopyPlanner.duplicateNotice(
                for: request.alreadyInPlaylistTitles,
                playlistName: request.playlistName
            )
        }
    }

    func cancelReAdd() {
        pendingReAdd = nil
    }

    func dismissAddNotice() {
        addNotice = nil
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
    func moveEntry(id: UUID, beforeOrAfter targetID: UUID, after: Bool) -> Bool {
        guard id != targetID,
              snapshot.entries.contains(where: { $0.id == id }),
              let target = snapshot.entries.first(where: { $0.id == targetID }) else {
            return false
        }
        let remaining = snapshot.entries.filter {
            $0.role == target.role && $0.id != id
        }
        let targetIndex = remaining.firstIndex(where: { $0.id == targetID }) ?? remaining.count
        return moveEntry(
            id: id,
            toRole: target.role,
            index: targetIndex + (after ? 1 : 0)
        )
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

    // MARK: - Waveform annotation workflow

    var sharedSegmentHint: String {
        Self.sharedSegmentHint
    }

    var isWaveformReady: Bool {
        waveformEditor.isWaveformReady
    }

    /// Waveform-driven annotation actions stay disabled until the selected
    /// Track has usable peaks and the workspace is in Edit mode.
    var canAnnotateWaveform: Bool {
        selectedEntryID != nil && mode == .edit && waveformEditor.canAnnotate
    }

    var playheadSourceSeconds: Double {
        get { waveformEditor.playheadSourceSeconds }
        set { waveformEditor.seek(toSourceTime: newValue) }
    }

    var selectionPopoverOffers: [WaveformSelectionOption] {
        guard canAnnotateWaveform, case .selection = waveformPopover else { return [] }
        return WaveformSelectionOption.allCases
    }

    var editChoiceOffers: [WaveformEditOption] {
        guard canAnnotateWaveform, case .editChoice = waveformPopover else { return [] }
        return WaveformEditOption.allCases
    }

    var waveformPopoverAnchorNormalizedX: Double {
        let geometry = waveformEditor.geometry
        switch waveformPopover {
        case let .selection(request), let .editChoice(request):
            return request.anchorNormalizedX
        case let .cueForm(range, _), let .segmentForm(range, _), let .cutForm(range, _):
            return geometry.normalizedX(forSourceTime: (range.start + range.end) / 2)
        case let .levelForm(range, _, _):
            guard let range else { return 0.5 }
            return geometry.normalizedX(forSourceTime: (range.start + range.end) / 2)
        case nil:
            return 0.5
        }
    }

    @discardableResult
    func setPlayhead(sourceSeconds: Double) -> Double {
        waveformEditor.seek(toSourceTime: sourceSeconds)
    }

    @discardableResult
    func seekEdit(bySourceSeconds delta: Double) -> Bool {
        guard mode == .edit, selectedEntryID != nil, delta.isFinite else { return false }
        let duration = waveformEditor.sourceDuration
        guard duration > 0 else { return false }
        let target = min(max(waveformEditor.playheadSourceSeconds + delta, 0), duration)
        placeEditPlayhead(sourceSeconds: target)
        return true
    }

    @discardableResult
    func scrub(toNormalizedX normalizedX: Double) -> Double {
        waveformEditor.seek(atNormalizedX: normalizedX)
    }

    func presentSelectionPopover(_ request: SelectionRequest?) {
        guard let request, canAnnotateWaveform, request.range.duration > 0 else { return }
        selectedAnnotation = nil
        waveformEditor.selectSourceRange(request.range)
        waveformPopover = .selection(request)
    }

    func chooseSelectionOption(_ option: WaveformSelectionOption) {
        guard canAnnotateWaveform, case let .selection(request) = waveformPopover else { return }
        switch option {
        case .cue:
            waveformPopover = .cueForm(range: request.range, cueID: nil)
        case .segment:
            waveformPopover = .segmentForm(range: request.range, segmentID: nil)
        case .edit:
            waveformPopover = .editChoice(request)
        }
    }

    func chooseEditOption(_ option: WaveformEditOption) {
        guard canAnnotateWaveform, case let .editChoice(request) = waveformPopover else { return }
        switch option {
        case .cut:
            if applySelection(.hardCut, to: request.range) {
                dismissWaveformPopover(clearSelection: true)
            }
        case .level:
            waveformPopover = .levelForm(range: request.range, editID: nil, scope: .range)
        }
    }

    func presentCueAtPlayhead() {
        guard canAnnotateWaveform else { return }
        selectedAnnotation = nil
        let time = waveformEditor.playheadSourceSeconds
        waveformEditor.selectSourceRange(nil)
        waveformPopover = .cueForm(range: TimeRange(start: time, end: time), cueID: nil)
    }

    @discardableResult
    func performInlineAnnotationAction(_ action: InlineAnnotationAction) -> InlineAnnotationOutcome {
        guard canAnnotateWaveform else { return .unavailable }
        let selection = waveformEditor.selection.flatMap {
            $0.duration > 0 ? $0 : nil
        }
        switch action {
        case .cue:
            presentCueAtPlayhead()
            return .presented
        case .segment:
            guard let range = selection else { return .needsRange }
            selectedAnnotation = nil
            waveformPopover = .segmentForm(range: range, segmentID: nil)
            return .presented
        case .cut:
            guard let range = selection else { return .needsRange }
            guard applySelection(.hardCut, to: range) else { return .rejected }
            dismissWaveformPopover(clearSelection: true)
            return .created
        case .volume:
            let range: TimeRange?
            let scope: WaveformLevelScope
            if let selection {
                range = selection
                scope = .range
            } else {
                range = nil
                scope = .wholeTrack
            }
            selectedAnnotation = nil
            waveformPopover = .levelForm(range: range, editID: nil, scope: scope)
            return .presented
        }
    }

    func dismissWaveformPopover(clearSelection: Bool = false) {
        waveformPopover = nil
        if clearSelection {
            selectedAnnotation = nil
            waveformEditor.clearSelection()
        }
    }

    /// Validates an Edit range against source bounds and existing Hard Cuts.
    func canCreateEdit(range: TimeRange) -> Bool {
        canCreateEdit(range: range, excludingEditID: nil)
    }

    private func canCreateEdit(range: TimeRange, excludingEditID: UUID?) -> Bool {
        guard canAnnotateWaveform, let entryID = selectedEntryID else { return false }
        let duration = waveformEditor.sourceDuration
        guard range.start.isFinite, range.end.isFinite,
              range.start >= 0, range.end <= duration + 1e-9,
              range.duration > 0 else {
            return false
        }
        let cuts = edits(for: entryID).filter {
            $0.kind == .hardCut && $0.id != excludingEditID
        }
        for cut in cuts {
            guard let end = cut.endSeconds else { continue }
            if cut.startSeconds < range.end, end > range.start {
                return false
            }
        }
        return true
    }

    @discardableResult
    func applySelection(_ action: WaveformSelectionAction, to range: TimeRange? = nil) -> Bool {
        switch action {
        case let .cue(text, tag):
            guard let range else {
                errorMessage = "Select a waveform range for a Cue."
                return false
            }
            return createCue(from: range, text: text, tag: tag)
        case let .segment(name, tag):
            guard let range else {
                errorMessage = "Select a waveform range for a Segment."
                return false
            }
            return createSegment(from: range, name: name, tag: tag)
        case .hardCut:
            guard let range else {
                errorMessage = "Select a waveform range for a Hard Cut."
                return false
            }
            guard canCreateEdit(range: range) else {
                errorMessage = "Hard Cut cannot overlap an existing cut."
                return false
            }
            return createHardCut(from: range)
        case let .level(gainDB, scope):
            switch scope {
            case .wholeTrack:
                return createLevel(from: nil, gainDB: gainDB)
            case .range:
                guard let range else {
                    errorMessage = "Select a waveform range for a Volume (Level)."
                    return false
                }
                guard canCreateEdit(range: range) else {
                    errorMessage = "Volume (Level) range cannot intersect an existing Hard Cut."
                    return false
                }
                return createLevel(from: range, gainDB: gainDB)
            }
        }
    }

    /// Creates a range Cue, or a point Cue when `range` has zero duration.
    @discardableResult
    func createCue(
        from range: TimeRange,
        text: String = "",
        tag: AnnotationTag? = nil
    ) -> Bool {
        guard canAnnotateWaveform, let entryID = selectedEntryID else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        let duration = waveformEditor.sourceDuration
        guard range.start.isFinite, range.end.isFinite,
              range.start >= 0, range.end <= duration + 1e-9 else {
            errorMessage = "Cue range is outside the Track."
            return false
        }
        let isPoint = range.duration <= 0
        let start = min(max(range.start, 0), duration)
        let end: Double? = isPoint ? nil : min(max(range.end, 0), duration)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard insertCue(
            entryID: entryID,
            startSeconds: start,
            endSeconds: end,
            text: trimmedText,
            tag: tag
        ) else { return false }
        return true
    }

    @discardableResult
    func addCueAtPlayhead(text: String = "", tag: AnnotationTag? = nil) -> Bool {
        guard canAnnotateWaveform else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        let time = waveformEditor.playheadSourceSeconds
        return createCue(
            from: TimeRange(start: time, end: time),
            text: text,
            tag: tag
        )
    }

    @discardableResult
    func createSegment(
        from range: TimeRange,
        name: String,
        tag: AnnotationTag
    ) -> Bool {
        guard canAnnotateWaveform, let entryID = selectedEntryID,
              let entry = snapshot.entries.first(where: { $0.id == entryID }) else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "Segment name is required."
            return false
        }
        let duration = waveformEditor.sourceDuration
        guard range.start.isFinite, range.end.isFinite,
              range.start >= 0, range.end <= duration + 1e-9,
              range.duration > 0 else {
            errorMessage = "Segment range is invalid."
            return false
        }
        let segment = TrackSegment(
            id: UUID(),
            trackID: entry.trackID,
            startSeconds: range.start,
            endSeconds: range.end,
            name: trimmedName,
            tag: tag
        )
        return insertSegment(segment)
    }

    @discardableResult
    func createHardCut(from range: TimeRange) -> Bool {
        guard canAnnotateWaveform, let entryID = selectedEntryID else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        guard canCreateEdit(range: range) else {
            errorMessage = "Hard Cut cannot overlap an existing cut."
            return false
        }
        return insertHardCut(
            entryID: entryID,
            startSeconds: range.start,
            endSeconds: range.end
        )
    }

    /// Creates a Level over `range`, or over the whole entry when `range` is nil.
    @discardableResult
    func createLevel(from range: TimeRange?, gainDB: Double) -> Bool {
        guard canAnnotateWaveform, let entryID = selectedEntryID else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        let gain = AnnotationRules.clampedLevelGain(gainDB)
        guard let range else {
            return insertLevel(
                entryID: entryID,
                startSeconds: 0,
                endSeconds: nil,
                gainDB: gain
            )
        }
        guard canCreateEdit(range: range) else {
            errorMessage = "Volume (Level) range cannot intersect an existing Hard Cut."
            return false
        }
        return insertLevel(
            entryID: entryID,
            startSeconds: range.start,
            endSeconds: range.end,
            gainDB: gain
        )
    }

    @discardableResult
    func selectCue(id: UUID) -> Bool {
        guard let cue = snapshot.cues.first(where: { $0.id == id }) else { return false }
        guard selectedEntryID == cue.entryID else { return false }
        selectedAnnotation = .cue(id)
        let range = TimeRange(start: cue.startSeconds, end: cue.endSeconds ?? cue.startSeconds)
        waveformPopover = .cueForm(range: range, cueID: id)
        waveformEditor.selectSourceRange(
            TimeRange(
                start: cue.startSeconds,
                end: cue.endSeconds ?? cue.startSeconds
            )
        )
        return true
    }

    @discardableResult
    func selectEdit(id: UUID) -> Bool {
        guard let edit = snapshot.edits.first(where: { $0.id == id }) else { return false }
        guard selectedEntryID == edit.entryID else { return false }
        selectedAnnotation = .edit(id)
        switch edit.kind {
        case .hardCut:
            let range = TimeRange(
                start: edit.startSeconds,
                end: edit.endSeconds ?? edit.startSeconds
            )
            waveformEditor.selectSourceRange(range)
            waveformPopover = .cutForm(range: range, editID: id)
        case .level:
            if let end = edit.endSeconds {
                let range = TimeRange(start: edit.startSeconds, end: end)
                waveformEditor.selectSourceRange(range)
                waveformPopover = .levelForm(range: range, editID: id, scope: .range)
            } else {
                waveformEditor.selectSourceRange(nil)
                waveformPopover = .levelForm(range: nil, editID: id, scope: .wholeTrack)
            }
        }
        return true
    }

    @discardableResult
    func selectSegment(id: UUID) -> Bool {
        guard let entryID = selectedEntryID,
              let segment = segments(for: entryID).first(where: { $0.id == id }) else {
            return false
        }
        selectedAnnotation = .segment(id)
        let range = TimeRange(start: segment.startSeconds, end: segment.endSeconds)
        waveformEditor.selectSourceRange(range)
        waveformPopover = .segmentForm(range: range, segmentID: id)
        return true
    }

    /// Commits a waveform drag/resize of the selected Cue, Segment, Hard Cut,
    /// or range Level. Invalid ranges are rejected by existing validation and
    /// the persisted selection is restored for display.
    @discardableResult
    func commitWaveformSelectionManipulation(_ range: TimeRange) -> Bool {
        guard canAnnotateWaveform, let entryID = selectedEntryID else { return false }
        switch selectedAnnotation {
        case let .cue(id):
            guard var cue = snapshot.cues.first(where: { $0.id == id && $0.entryID == entryID }) else {
                return false
            }
            let wasPoint = cue.endSeconds == nil
            cue.startSeconds = range.start
            cue.endSeconds = wasPoint ? nil : range.end
            let success = updateCue(cue)
            _ = selectCue(id: id)
            return success
        case let .segment(id):
            guard var segment = segments(for: entryID).first(where: { $0.id == id }) else {
                return false
            }
            segment.startSeconds = range.start
            segment.endSeconds = range.end
            let success = updateSegment(segment)
            _ = selectSegment(id: id)
            return success
        case let .edit(id):
            guard let edit = snapshot.edits.first(where: { $0.id == id && $0.entryID == entryID }) else {
                return false
            }
            let success: Bool
            switch edit.kind {
            case .hardCut:
                success = updateHardCut(id: id, range: range)
            case .level:
                success = updateLevel(id: id, range: range, gainDB: edit.gainDB)
            }
            _ = selectEdit(id: id)
            return success
        case .none:
            return false
        }
    }

    @discardableResult
    func handleWaveformHit(_ hit: WaveformHit) -> Bool {
        switch hit {
        case let .cuePoint(id), let .cueRange(id):
            return selectCue(id: id)
        case let .edit(id):
            return selectEdit(id: id)
        case let .segment(id):
            return selectSegment(id: id)
        }
    }

    func cue(id: UUID) -> PlaylistCue? {
        snapshot.cues.first { $0.id == id }
    }

    func segment(id: UUID) -> TrackSegment? {
        guard let entryID = selectedEntryID else { return nil }
        return segments(for: entryID).first { $0.id == id }
    }

    func edit(id: UUID) -> PlaylistEdit? {
        snapshot.edits.first { $0.id == id }
    }

    @discardableResult
    func updateCue(id: UUID, text: String, tag: AnnotationTag?) -> Bool {
        guard var cue = snapshot.cues.first(where: { $0.id == id }) else {
            errorMessage = "Cue not found."
            return false
        }
        guard canAnnotateWaveform else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        cue.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        cue.tag = tag
        return updateCue(cue)
    }

    @discardableResult
    func updateSegment(id: UUID, name: String, tag: AnnotationTag) -> Bool {
        guard let entryID = selectedEntryID,
              var segment = segments(for: entryID).first(where: { $0.id == id }) else {
            errorMessage = "Segment not found."
            return false
        }
        guard canAnnotateWaveform else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "Segment name is required."
            return false
        }
        segment.name = trimmedName
        segment.tag = tag
        return updateSegment(segment)
    }

    @discardableResult
    func updateHardCut(id: UUID, range: TimeRange) -> Bool {
        guard let existing = snapshot.edits.first(where: { $0.id == id }),
              existing.kind == .hardCut else {
            errorMessage = "Hard Cut not found."
            return false
        }
        guard canAnnotateWaveform else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        guard canCreateEdit(range: range, excludingEditID: id) else {
            errorMessage = "Hard Cut cannot overlap an existing cut."
            return false
        }
        var updated = existing
        updated.startSeconds = range.start
        updated.endSeconds = range.end
        return updateEdit(updated)
    }

    @discardableResult
    func updateLevel(id: UUID, range: TimeRange?, gainDB: Double) -> Bool {
        guard let existing = snapshot.edits.first(where: { $0.id == id }),
              existing.kind == .level else {
            errorMessage = "Volume (Level) not found."
            return false
        }
        guard canAnnotateWaveform else {
            errorMessage = "Waveform annotations are unavailable until analysis finishes."
            return false
        }
        var updated = existing
        if let range {
            guard canCreateEdit(range: range, excludingEditID: id) else {
                errorMessage = "Volume (Level) range cannot intersect an existing Hard Cut."
                return false
            }
            updated.startSeconds = range.start
            updated.endSeconds = range.end
        } else {
            updated.startSeconds = 0
            updated.endSeconds = nil
        }
        updated.gainDB = AnnotationRules.clampedLevelGain(gainDB)
        return updateEdit(updated)
    }

    /// Re-reads waveform peaks for the selected Track when analysis completes,
    /// enabling annotation without a manual reload/reselect. Keeps the current
    /// selection, open editor, and playhead untouched.
    func refreshWaveformAvailability() {
        guard let entryID = selectedEntryID,
              let entry = snapshot.entries.first(where: { $0.id == entryID }),
              let track = tracksByID[entry.trackID] else { return }
        if waveformEditor.peaks != nil, waveformEditor.isWaveformReady { return }
        let peaks = loadPeaks(for: track)
        guard waveformEditor.peaks != peaks else { return }
        waveformEditor.peaks = peaks
    }

    private func syncWaveformEditor() {
        guard let entryID = selectedEntryID,
              let entry = snapshot.entries.first(where: { $0.id == entryID }),
              let track = tracksByID[entry.trackID] else {
            waveformEditor.track = nil
            waveformEditor.peaks = nil
            waveformEditor.segments = []
            waveformEditor.cues = []
            waveformEditor.edits = []
            waveformEditor.interactionMode = .playlist
            waveformEditor.isReadOnly = mode == .live
            return
        }
        waveformEditor.track = track
        waveformEditor.peaks = loadPeaks(for: track)
        waveformEditor.segments = segments(for: entryID)
        waveformEditor.cues = cues(for: entryID)
        waveformEditor.edits = edits(for: entryID)
        waveformEditor.interactionMode = .playlist
        waveformEditor.isReadOnly = mode == .live
    }

    private func resetWaveformInteraction() {
        waveformPopover = nil
        selectedAnnotation = nil
        waveformEditor.clearSelection()
    }

    private func loadPeaks(for track: Track) -> WaveformPeaks? {
        guard track.status == .present else { return nil }
        if let cached = peaksByContentSHA[track.contentSHA256] {
            return cached
        }
        guard let peaks = try? WaveformPeaks.peaks(
            for: track.contentSHA256,
            resolvedPeaksPerSecond: WaveformPeaks.defaultPeaksPerSecond,
            in: store
        ),
        peaks.resolvedPeaksPerSecond > 0,
        peaks.channels > 0,
        peaks.data.count >= 4,
        peaks.data.count % 4 == 0 else {
            return nil
        }
        peaksByContentSHA[track.contentSHA256] = peaks
        return peaks
    }

    // MARK: - Derived state

    func refreshOutput() {
        output = outputProvider.currentOutput()
    }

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
                    statusText: "Inside a Hard Cut",
                    gainText: nil,
                    detailText: "\(rangeText) · Inside a Hard Cut",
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
                    title: "Volume (Level)",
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
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return [PlaylistEntryRole.walkIn, .main, .walkOut].compactMap { role in
            let rows = ordered.filter { entry in
                entry.role == role && (!searching || entryMatchesSearch(entry))
            }.map { entry in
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
            if searching, rows.isEmpty { return nil }
            return PlaylistTracklistSection(role: role, title: role.displayName, rows: rows)
        }
    }

    func entryMatchesSearch(_ entry: PlaylistEntry) -> Bool {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        let title = presentation(for: entry.id)?.title
            ?? tracksByID[entry.trackID]?.title
            ?? ""
        let cueText = snapshot.cues
            .filter { $0.entryID == entry.id }
            .map(\.text)
            .joined(separator: " ")
        let haystack = [title, entry.subtitle, entry.brief, cueText]
            .joined(separator: " ")
            .lowercased()
        return haystack.contains(needle)
    }

    func classClock(for entryID: UUID?, effectivePosition: Double = 0) -> PlaylistClassClock {
        let ordered = snapshot.entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let program = playbackProgram(skipUnavailable: true)
        let items = program.items
        var durations: [UUID: Double] = [:]
        var boundaries: [UUID: PlaylistChunkBoundaries] = [:]
        var resolvedJoins: [UUID: Join] = [:]
        for entry in program.entries {
            resolvedJoins[entry.id] = entry.join
            let chunks = entry.programItemIndices.filter { items.indices.contains($0) }
            guard let first = chunks.first, let last = chunks.last else { continue }
            durations[entry.id] = chunks.reduce(0.0) { total, index in
                total + max(items[index].durationSeconds, 0)
            }
            boundaries[entry.id] = PlaylistChunkBoundaries(
                firstChunkDuration: max(items[first].durationSeconds, 0),
                lastChunkDuration: max(items[last].durationSeconds, 0)
            )
        }
        let allDurations = Dictionary(uniqueKeysWithValues: ordered.map { entry in
            (entry.id, durations[entry.id] ?? 0)
        })
        return PlaylistTiming.classClock(
            entries: ordered,
            effectiveDurations: allDurations,
            currentEntryID: entryID,
            effectivePosition: effectivePosition,
            chunkBoundaries: boundaries,
            resolvedJoins: resolvedJoins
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
            hasUnavailable: !preflight().unavailableEntryIDs.isEmpty,
            trackTitles: ordered.map { tracksByID[$0.trackID]?.title ?? "" },
            hasPlayableMainEntry: ordered.contains { entry in
                entry.role == .main && tracksByID[entry.trackID]?.status == .present
            }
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
            playableEntryCount: playableCount,
            totalEntryCount: ordered.count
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
            beatsByTrack: beatsByTrack,
            skipUnavailable: skipUnavailable
        )
    }

    // MARK: - Edit / Live mode switch

    func requestLiveExit(_ action: LiveExitAction) {
        guard mode == .live, let live = liveViewModel else { return }
        let needsConfirmation = LiveExitPolicy.requiresConfirmation(
            currentEntryID: live.currentProgramEntryID,
            bannerKind: live.viewState.banner.kind
        )
        guard needsConfirmation else {
            pendingLiveExitConfirmation = nil
            executeLiveExit(action)
            return
        }
        pendingLiveExitConfirmation = action
    }

    func confirmLiveExitConfirmation() {
        guard let action = pendingLiveExitConfirmation else { return }
        confirmLiveExit(action)
    }

    func confirmLiveExit(_ action: LiveExitAction) {
        pendingLiveExitConfirmation = nil
        executeLiveExit(action)
    }

    func cancelLiveExitConfirmation() {
        pendingLiveExitConfirmation = nil
        liveViewModel?.cancelUnlockHold()
    }

    private func executeLiveExit(_ action: LiveExitAction) {
        switch action {
        case .returnToEdit:
            returnToEditFromLive()
        case .closeWorkspace:
            onRequestCloseWorkspace?()
        }
    }

    /// Single UI entry point for switching modes. Entering Live always runs
    /// preflight; partial unavailable lists wait for explicit continue, and
    /// all-unavailable blocks Live without silently skipping tombstones.
    func requestMode(_ newMode: WorkspaceMode) {
        switch newMode {
        case .edit:
            requestEditMode()
        case .live:
            requestLiveMode()
        }
    }

    func requestLiveMode() {
        guard mode == .edit else { return }
        editPreview.pause()
        let result = preflight()
        if result.unavailableEntryIDs.isEmpty && !result.blocksLive {
            preflightDialog = nil
            enterLive(skipUnavailable: false)
            return
        }
        preflightDialog = makePreflightDialog(from: result)
    }

    func continueWithoutUnavailable() {
        pendingLiveExitConfirmation = nil
        guard let dialog = preflightDialog, dialog.canContinueWithoutUnavailable else { return }
        preflightDialog = nil
        if pendingRestoreHold {
            pendingRestoreHold = false
            _ = restoreLiveHold(skipUnavailable: true)
        } else {
            enterLive(skipUnavailable: true)
        }
    }

    func dismissPreflightDialog() {
        pendingLiveExitConfirmation = nil
        preflightDialog = nil
        pendingRestoreHold = false
    }

    func presentAddTracksPicker() {
        isAddTracksPickerPresented = true
    }

    func requestEditMode() {
        preflightDialog = nil
        pendingRestoreHold = false
        guard mode == .live else {
            pendingLiveExitConfirmation = nil
            return
        }
        requestLiveExit(.returnToEdit)
    }

    /// Hold-to-edit completion path. Pauses/deactivates Live, then returns to
    /// Edit with the current logical entry selected and the Edit preview and
    /// waveform playhead at the current Source Time, paused.
    func returnToEditFromLive() {
        pendingLiveExitConfirmation = nil
        preflightDialog = nil
        guard let live = liveViewModel else {
            mode = .edit
            return
        }
        if case .playing = live.state {
            live.togglePlayPause()
        }
        let logical = live.currentLogicalPosition
        let source = live.currentSourceSeconds
        live.deactivate()
        mode = .edit

        guard let entryID = logical?.entryID ?? live.currentProgramEntryID else {
            editReturnBaseline = nil
            return
        }
        if selectedEntryID != entryID {
            resetWaveformInteraction()
            selectedEntryID = entryID
            syncWaveformEditor()
        } else {
            resetWaveformInteraction()
            syncWaveformEditor()
        }
        loadPreviewForSelection(preservingSourcePosition: false)
        placeEditPlayhead(sourceSeconds: source)
        editReturnBaseline = (entryID, editPreview.sourcePosition)
    }

    private func makePreflightDialog(
        from result: PlaylistPreflight
    ) -> PlaylistPreflightDialog {
        let ordered = normalizeEntries(snapshot.entries)
        let unavailableSet = Set(result.unavailableEntryIDs)
        let rows = ordered.compactMap { entry -> PlaylistPreflightUnavailableEntry? in
            guard unavailableSet.contains(entry.id) else { return nil }
            let title = presentation(for: entry.id)?.title ?? "Unavailable Track"
            return PlaylistPreflightUnavailableEntry(
                entryID: entry.id,
                title: title,
                role: entry.role,
                roleLabel: entry.role.displayName
            )
        }
        return PlaylistPreflightDialog(
            playlistID: playlistID,
            preflight: result,
            unavailableEntries: rows,
            playableEntryCount: result.playableEntryCount
        )
    }

    private func enterLive(skipUnavailable: Bool) {
        pendingLiveExitConfirmation = nil
        editPreview.pause()
        let plan = liveLaunchPlan(skipUnavailable: skipUnavailable)
        guard !plan.program.items.isEmpty,
              !plan.traversal.playableEntries.isEmpty else {
            preflightDialog = makePreflightDialog(from: preflight())
            return
        }
        let hadLiveSession = liveViewModel != nil
        let existingLive = liveViewModel
        // Compare the rebuilt program/traversal, not only the Playlist snapshot:
        // Track availability/status (deleted, missing, relinked) lives outside
        // the snapshot, so skip/relink changes must still invalidate the plan.
        let planChanged = livePlanProgram != plan.program
            || livePlanTraversal != plan.traversal
            || livePlanPlaylistName != plan.playlistName
            || livePlanSkipUnavailable != skipUnavailable
        let live: LiveViewModel
        if let existing = liveViewModel {
            live = existing
            if planChanged {
                live.replaceProgram(plan.program, info: plan.info)
            }
        } else {
            live = makeLiveSession(for: plan)
            live.onUnlock = { [weak self] in
                self?.requestLiveExit(.returnToEdit)
            }
            live.onTrackCompleted = { [weak self] trackID in
                try? self?.repository.incrementPlayCount(trackID: trackID)
            }
            liveViewModel = live
        }
        livePlanProgram = plan.program
        livePlanTraversal = plan.traversal
        livePlanPlaylistName = plan.playlistName
        livePlanSkipUnavailable = skipUnavailable

        let baselineUnchanged: Bool = {
            guard let baseline = editReturnBaseline,
                  let selected = selectedEntryID else { return false }
            return baseline.entryID == selected
                && abs(baseline.sourceSeconds - editPreview.sourcePosition) < 0.01
        }()
        let seed: LivePosition?
        if existingLive == nil || (hadLiveSession && baselineUnchanged) {
            seed = nil
        } else if live.isComplete {
            seed = nil
        } else {
            seed = editSeed(for: plan)
        }
        live.beginLive(seed: seed)
        mode = .live
    }

    private func editSeed(for plan: LiveLaunchPlan) -> LivePosition? {
        guard let selectedEntryID,
              let entry = plan.traversal.entry(forEntryID: selectedEntryID),
              !entry.isTombstone,
              !entry.programItemIndices.isEmpty else { return nil }
        let raw = editPreview.effectivePosition
        guard raw.isFinite else { return nil }
        return LivePosition(
            entryID: selectedEntryID,
            effectivePosition: max(raw, 0)
        )
    }

    /// Presents the preflight dialog for a launch restore when unavailable
    /// entries exist, so restore never silently skips tombstones. Returns true
    /// when a dialog was presented.
    @discardableResult
    func presentRestorePreflightIfNeeded() -> Bool {
        let result = preflight()
        guard !result.unavailableEntryIDs.isEmpty else { return false }
        pendingRestoreHold = true
        preflightDialog = makePreflightDialog(from: result)
        return true
    }

    /// Returns whether the journaled logical entry still exists in this
    /// Playlist and is not a tombstone.
    func journaledEntryIsPlayable(entryID: UUID) -> Bool {
        guard let entry = snapshot.entries.first(where: { $0.id == entryID }) else {
            return false
        }
        return tracksByID[entry.trackID]?.status == .present
    }

    /// Attaches a launch-restored Live hold. Uses the injected session factory
    /// (the AppShell's controller is already in the restored `.heldPaused`
    /// state) and presents the relaunch hold without loading or playing audio
    /// until the user explicitly resumes.
    @discardableResult
    func restoreLiveHold(skipUnavailable: Bool = true) -> Bool {
        editPreview.pause()
        let plan = liveLaunchPlan(skipUnavailable: skipUnavailable)
        guard !plan.program.items.isEmpty,
              !plan.traversal.playableEntries.isEmpty else { return false }
        let live = makeLiveSession(for: plan)
        live.onUnlock = { [weak self] in
            self?.requestLiveExit(.returnToEdit)
        }
        live.onTrackCompleted = { [weak self] trackID in
            try? self?.repository.incrementPlayCount(trackID: trackID)
        }
        liveViewModel = live
        livePlanProgram = plan.program
        livePlanTraversal = plan.traversal
        livePlanPlaylistName = plan.playlistName
        livePlanSkipUnavailable = skipUnavailable
        live.presentRestoredHold()
        mode = .live
        return true
    }

    private func makeLiveSession(for plan: LiveLaunchPlan) -> LiveViewModel {
        if let liveSessionFactory {
            return liveSessionFactory(plan)
        }
        let journal = PlaybackJournal(store: store)
        let outputProvider = SystemOutputDeviceProvider()
        let trackRepository = repository
        let controller = RecoveryController(
            engine: playbackEngine,
            journal: journal,
            clock: DispatchRecoveryClock(),
            trackName: { trackID in
                (try? trackRepository.loadTrack(id: trackID))?.title
            },
            outputName: { outputProvider.currentOutput().name }
        )
        return LiveViewModel(
            controller: controller,
            engine: playbackEngine,
            playlistID: playlistID,
            program: plan.program,
            info: plan.info
        )
    }

    private func placeEditPlayhead(sourceSeconds: Double) {
        let wasSyncing = isSyncingPlayhead
        isSyncingPlayhead = true
        defer { isSyncingPlayhead = wasSyncing }
        _ = editPreview.seek(toSourceTime: sourceSeconds)
        waveformEditor.seek(toSourceTime: editPreview.sourcePosition)
    }

    /// Builds the Live launch plan from the current Playlist snapshot. The
    /// traversal always carries the full ordered entry list (tombstones
    /// included) even when the playback program skips unavailable entries.
    func liveLaunchPlan(
        skipUnavailable: Bool,
        seed: LivePosition? = nil
    ) -> LiveLaunchPlan {
        let program = playbackProgram(skipUnavailable: skipUnavailable)
        let ordered = normalizeEntries(snapshot.entries)
        let traversal = LiveTraversal.make(
            program: program,
            playlistEntries: ordered,
            tracks: tracksByID,
            cues: snapshot.cues,
            segmentsByTrack: snapshot.segmentsByTrack,
            edits: snapshot.edits,
            analyses: analysesByTrack,
            autoNormalize: snapshot.playlist.autoNormalize,
            skipUnavailable: skipUnavailable
        )
        return LiveLaunchPlan(
            playlistID: playlistID,
            playlistName: snapshot.playlist.name,
            notes: "",
            program: program,
            traversal: traversal,
            seed: seed,
            skippedUnavailableCount: traversal.unavailableCount
        )
    }

    /// Peak provider seam for Live's read-only waveform. Never serves deleted
    /// or missing Tracks; pending peaks return nil so the waveform waits.
    func liveWaveformPeaks(for track: Track) -> WaveformPeaks? {
        guard track.status == .present else { return nil }
        return loadPeaks(for: track)
    }

    /// Searchable Track candidates for the Edit Mode Add Tracks picker,
    /// canonically sorted by title then ID.
    func addableTracks(matching query: String) -> [Track] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return tracksByID.values
            .filter { track in
                guard track.status == .present else { return false }
                guard !needle.isEmpty else { return true }
                let haystack = [
                    track.title,
                    track.artist,
                    track.album ?? "",
                    track.genre ?? "",
                    track.comment
                ].joined(separator: " ").lowercased()
                return haystack.contains(needle)
            }
            .sorted { lhs, rhs in
                let comparison = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return lhs.id.uuidString < rhs.id.uuidString
            }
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
        let track = tracksByID[trackID] ?? (try? repository.loadTrack(id: trackID))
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
