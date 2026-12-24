import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

/// Composition root for the single-window app.
///
/// Owns the one `AnalysisQueue` (callbacks are set exactly once and hop to the
/// main actor before touching a view model), wires Build <-> Live presentation,
/// and resolves the launch-restored hold into a Live banner without ever
/// starting audio. Build stays the default surface; Live is presented only by
/// an explicit Go Live or by a journaled session on launch.
@MainActor
final class AppShell: ObservableObject {
    enum Screen {
        case build
        case live
    }

    @Published private(set) var screen: Screen = .build
    @Published private(set) var errorMessage: String?
    @Published private(set) var live: LiveViewModel?
    @Published private(set) var updatesFrozen: Bool
    /// Last import result; failure lines are surfaced as a non-blocking banner.
    @Published private(set) var lastImportSummary: ImportSummary?
    /// Non-fatal launch problem (e.g. reconciliation failure), shown as a banner.
    @Published private(set) var launchErrorMessage: String?

    private(set) var library: LibraryViewModel?
    private(set) var builder: PlaylistBuilderViewModel?
    private(set) var songEditor: SongEditorViewModel?

    private let updater: AppUpdater
    let updateFlow: UpdateFlowController
    private let recentErrorKinds = RecentErrorKinds()
    private var updateFlowCancellable: AnyCancellable?
    private var analysisQueue: AnalysisQueue?
    private var importer: Importer?
    private var engine: PlaybackEngine?
    private var recovery: RecoveryController?
    private var journal: PlaybackJournal?

    var isLiveActive: Bool { screen == .live }

    init() {
        let updater = AppUpdater()
        self.updater = updater
        self.updatesFrozen = updater.freezeUpdates
        self.updateFlow = UpdateFlowController(updater: updater)
        do {
            try setUp()
        } catch {
            errorMessage = "Could not start Fitness Playlist: \(error)"
        }
        updateFlowCancellable = updateFlow.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
    }

    /// Persisted freeze toggle. Frozen update prompts make zero network calls;
    /// a manual check still proceeds.
    func setUpdatesFrozen(_ frozen: Bool) {
        updater.freezeUpdates = frozen
        updatesFrozen = frozen
    }

    // MARK: - Update / diagnostics menu commands

    func checkForUpdates() {
        Task {
            guard await updateFlow.checkForUpdates(manual: true, isLiveActive: isLiveActive) else {
                return
            }
            switch updateFlow.state {
            case let .updateAvailable(feed):
                let alert = NSAlert()
                alert.messageText = "Update Available"
                alert.informativeText = "Version \(feed.version) is available. Install it now? The app restarts after installing."
                alert.addButton(withTitle: "Install")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn {
                    if !(await updateFlow.installAvailableUpdate()),
                       let message = updateFlow.failureMessage {
                        presentAlert(title: "Update Failed", message: message)
                    }
                } else {
                    updateFlow.dismiss()
                }
            case let .upToDate(latest):
                presentAlert(title: "Up to Date", message: "Version \(latest) is the latest version.")
                updateFlow.dismiss()
            case let .failed(message):
                presentAlert(title: "Update Check Failed", message: message)
                updateFlow.dismiss()
            default:
                break
            }
        }
    }

    func rollBackToPreviousVersion() {
        let alert = NSAlert()
        alert.messageText = "Roll Back to Previous Version?"
        alert.informativeText = "This restores the last retained version and restarts the app."
        alert.addButton(withTitle: "Roll Back")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if !updateFlow.rollback(), let message = updateFlow.failureMessage {
            presentAlert(title: "Rollback Failed", message: message)
        }
    }

    func exportDiagnostics() {
        do {
            let source = try updateFlow.exportDiagnostics()
            defer { try? FileManager.default.removeItem(at: source) }
            let panel = NSSavePanel()
            panel.title = "Export Diagnostics"
            panel.nameFieldStringValue = "FitnessPlaylist-Diagnostics.log"
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: source, to: destination)
        } catch {
            presentAlert(title: "Diagnostics Export Failed", message: String(describing: error))
        }
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Import

    /// Menu entry point: pick audio files, then import on the shared queue.
    func importAudioFiles(mode: StorageModeChoice) {
        let panel = NSOpenPanel()
        panel.title = mode == .reference ? "Import Audio Files (Reference)" : "Import Audio Files"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await importFiles(urls, mode: mode) }
    }

    /// Testable import path used by the menu command.
    @discardableResult
    func importFiles(_ urls: [URL], mode: StorageModeChoice) async -> ImportSummary {
        guard let library, let importer else { return ImportSummary() }
        let summary = await library.importFiles(
            urls,
            mode: mode,
            importer: importer,
            analysisQueue: analysisQueue
        )
        lastImportSummary = summary
        return summary
    }

    func dismissImportSummary() {
        lastImportSummary = nil
    }

    func dismissLaunchError() {
        launchErrorMessage = nil
    }

    // MARK: - Composition

    private func setUp() throws {
        let root = Self.libraryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let store = try LibraryStore(path: root.appendingPathComponent("Library.sqlite"))
        let errorKinds = recentErrorKinds
        updateFlow.diagnostics = DiagnosticsExport(
            store: store,
            recentErrorKinds: { errorKinds.snapshot() }
        )
        let repository = BuildRepository(store: store, libraryRoot: root)
        let importer = Importer(store: store, libraryRoot: root)
        self.importer = importer

        if try repository.loadPlaylists().isEmpty {
            try repository.insertPlaylist(Playlist(
                id: UUID(),
                kind: .class,
                name: "My Class",
                notes: "",
                templateID: nil,
                version: 1,
                createdAt: Date(),
                updatedAt: Date()
            ))
        }
        guard let playlist = try repository.loadPlaylists().first else {
            throw AppShellError.noPlaylist
        }

        let library = try LibraryViewModel(repository: repository, artworkRoot: root)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        self.library = library
        self.builder = builder
        self.songEditor = SongEditorViewModel(builder: builder)

        let queue = AnalysisQueue(
            store: store,
            libraryRoot: root,
            bpmDetectorFactory: { BeatThisBPMDetector() },
            loudnessMeasurerFactory: { LoudnessAnalyzer() }
        )
        // Set ONCE. The queue delivers off-main; every callback hops to main
        // before publishing a view-model change.
        queue.onProgress = { [weak self] trackID, analysis in
            Task { @MainActor in
                guard let self else { return }
                self.library?.applyAnalysis(trackID: trackID, analysis: analysis)
                self.builder?.applyAnalysis(trackID: trackID, analysis: analysis)
            }
        }
        queue.onError = { [weak self] trackID, error in
            errorKinds.record(error)
            Task { @MainActor in
                self?.library?.handleAnalysisError(trackID: trackID, error: error)
            }
        }
        self.analysisQueue = queue
        queue.enqueueStale()
        reconcileOnLaunch(importer: importer)

        let engine = PlaybackEngine()
        let journal = PlaybackJournal(store: store)
        let trackLookup = repository
        let recovery = RecoveryController(
            engine: engine,
            journal: journal,
            trackName: { id in
                guard let track = try? trackLookup.loadTrack(id: id) else { return nil }
                return track.title
            }
        )
        self.engine = engine
        self.recovery = recovery
        self.journal = journal

        if let snapshot = recovery.restoreHeldStateOnLaunch() {
            presentRestoredHold(snapshot: snapshot, repository: repository)
        } else if recovery.lastLaunchJournalError != nil {
            // Task 4 exposes the typed launch journal error; surface that held
            // state instead of letting the Build screen swallow it.
            presentLiveHeld(
                playlistID: playlist.id,
                program: nil,
                metadata: liveInfo(from: builder)
            )
        }
    }

    /// Reconciles missing/relinked files off the main thread at launch. A
    /// failure is a non-blocking banner, never a thrown launch error; success
    /// refreshes the library so persisted `Track.status` reaches the UI.
    private func reconcileOnLaunch(importer: Importer) {
        Task.detached(priority: .utility) { [weak self] in
            do {
                let report = try importer.reconcile()
                await MainActor.run {
                    guard let self else { return }
                    try? self.library?.reload()
                    if !report.missing.isEmpty {
                        self.launchErrorMessage = Self.missingSummary(report)
                    }
                }
            } catch {
                await MainActor.run {
                    self?.launchErrorMessage = "Library check failed: \(String(describing: error))"
                }
            }
        }
    }

    private static func missingSummary(_ report: ReconciliationReport) -> String? {
        let names: [String] = report.missing.compactMap {
            if case let .missing(_, name) = $0 { return name }
            return nil
        }
        guard !names.isEmpty else { return nil }
        return "Missing files: " + names.joined(separator: ", ")
    }

    // MARK: - Build <-> Live

    /// Go Live with a preflight-approved program. A nil program never reaches
    /// here: `PlaylistBuilderView` disables the control and shows the blockers.
    func goLive(program: [ResolvedItem]) {
        guard let recovery, let engine, let builder, !program.isEmpty else { return }
        let live = makeLive(
            recovery: recovery,
            engine: engine,
            playlistID: builder.playlist.id,
            program: program,
            metadata: liveInfo(from: builder)
        )
        live.beginLive()
        self.live = live
        analysisQueue?.setLiveActive(true)
        screen = .live
    }

    /// Exit Live (the only path is the hold-to-confirm unlock). Releases the
    /// session sleep assertion and resumes background analysis.
    func exitLive() {
        live?.deactivate()
        live = nil
        // Leaving Live ends the session: pause any audio and clear the crash-
        // recovery journal so the next launch does not resurrect an intentional exit.
        recovery?.pause()
        engine?.pause()
        engine?.setDuckHeld(false)
        engine?.setMasterGainDB(0)
        journal?.clear()
        analysisQueue?.setLiveActive(false)
        screen = .build
    }

    private func presentRestoredHold(snapshot: PlaybackSnapshot, repository: BuildRepository) {
        let restoredBuilder = try? PlaylistBuilderViewModel(
            repository: repository,
            playlistID: snapshot.playlistID
        )
        presentLiveHeld(
            playlistID: snapshot.playlistID,
            program: restoredBuilder?.program,
            metadata: liveInfo(from: restoredBuilder)
        )
    }

    /// Presents Live in the held state. No audio and no engine load: the first
    /// Resume performs `restore(snapshot:program:)` then `resumeFromHold()`.
    private func presentLiveHeld(
        playlistID: UUID,
        program: [ResolvedItem]?,
        metadata: LiveProgramInfo
    ) {
        guard let recovery, let engine else { return }
        let live = makeLive(
            recovery: recovery,
            engine: engine,
            playlistID: playlistID,
            program: program,
            metadata: metadata
        )
        live.presentRestoredHold()
        self.live = live
        analysisQueue?.setLiveActive(true)
        screen = .live
    }

    private func makeLive(
        recovery: RecoveryController,
        engine: PlaybackEngine,
        playlistID: UUID,
        program: [ResolvedItem]?,
        metadata: LiveProgramInfo
    ) -> LiveViewModel {
        let live = LiveViewModel(
            controller: recovery,
            engine: engine,
            playlistID: playlistID,
            program: program,
            info: metadata
        )
        live.onUnlock = { [weak self] in self?.exitLive() }
        return live
    }

    private func liveInfo(from builder: PlaylistBuilderViewModel?) -> LiveProgramInfo {
        guard let builder else { return LiveProgramInfo(playlistName: "Class") }
        var titles: [UUID: String] = [:]
        var tracks: [UUID: Track] = [:]
        var segments: [UUID: String] = [:]
        for entry in builder.entries {
            if let track = entry.track {
                titles[track.id] = track.title
                tracks[track.id] = track
            }
            if case let .segment(id, name, _, _) = entry.item.kind { segments[id] = name }
        }
        let traversal = LiveTraversal.make(
            program: builder.program,
            tracks: tracks,
            details: builder.songDetails,
            sections: builder.songSections,
            segmentNames: segments
        )
        return LiveProgramInfo(
            playlistName: builder.playlist.name,
            notes: builder.notes,
            trackTitle: { titles[$0] },
            segmentName: { segments[$0] },
            traversal: traversal
        )
    }

    private static func libraryRoot() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("FitnessPlaylist", isDirectory: true)
    }
}

enum AppShellError: Error {
    case noPlaylist
}

/// Flushes in-progress song-editor detail/cue drafts and cancels a pending
/// cue range before Go Live starts. Lives outside the view so the ordering is
/// unit-testable through the coordinator/VM seam.
@MainActor
struct BuildGoLiveCoordinator {
    let songEditor: SongEditorViewModel
    let drafts: SongEditorDraftCoordinator
    let goLive: ([ResolvedItem]) -> Void

    func perform(program: [ResolvedItem]) {
        NSApp?.keyWindow?.makeFirstResponder(nil)
        drafts.commitPendingEdits()
        songEditor.cancelPendingRange()
        goLive(program)
    }
}

/// Destructive playlist actions that can invalidate the selected song must ask
/// before discarding a dirty cut draft, matching the selection-change guard.
@MainActor
struct BuildDestructiveGuard {
    let builder: PlaylistBuilderViewModel
    let songEditor: SongEditorViewModel

    func removalAffectsSelection(_ ids: [UUID]) -> Bool {
        guard let selected = builder.selectedTrackItemID else { return false }
        return ids.contains { id in
            id == selected
                || builder.children(of: id).contains { $0.item.id == selected }
        }
    }

    func requiresDiscardBeforeRemoving(_ ids: [UUID]) -> Bool {
        songEditor.hasUnsavedCutChanges && removalAffectsSelection(ids)
    }

    func requiresDiscardBeforeUndo() -> Bool {
        songEditor.hasUnsavedCutChanges && builder.undoWouldClearSelection()
    }
}

// MARK: - Root + Build shell views

struct AppShellView: View {
    @ObservedObject var shell: AppShell

    var body: some View {
        Group {
            if let errorMessage = shell.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }
                .padding(40)
            } else if let library = shell.library,
                      let builder = shell.builder,
                      let songEditor = shell.songEditor {
                switch shell.screen {
                case .build:
                    BuildShellView(
                        library: library,
                        builder: builder,
                        songEditor: songEditor,
                        updatesFrozen: shell.updatesFrozen,
                        importFailures: shell.lastImportSummary?.failureLines ?? [],
                        launchErrorMessage: shell.launchErrorMessage,
                        onDismissImport: { shell.dismissImportSummary() },
                        onDismissLaunchError: { shell.dismissLaunchError() },
                        onGoLive: { shell.goLive(program: $0) }
                    )
                case .live:
                    if let live = shell.live {
                        LiveView(viewModel: live)
                    } else {
                        BuildShellView(
                            library: library,
                            builder: builder,
                            songEditor: songEditor,
                            updatesFrozen: shell.updatesFrozen,
                            importFailures: shell.lastImportSummary?.failureLines ?? [],
                            launchErrorMessage: shell.launchErrorMessage,
                            onDismissImport: { shell.dismissImportSummary() },
                            onDismissLaunchError: { shell.dismissLaunchError() },
                            onGoLive: { shell.goLive(program: $0) }
                        )
                    }
                }
            } else {
                ProgressView("Opening library…")
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
    }
}

private struct BuildShellView: View {
    @ObservedObject var library: LibraryViewModel
    @ObservedObject var builder: PlaylistBuilderViewModel
    @ObservedObject var songEditor: SongEditorViewModel
    @State private var draftCoordinator = SongEditorDraftCoordinator()
    var updatesFrozen: Bool
    var importFailures: [String] = []
    var launchErrorMessage: String?
    var onDismissImport: () -> Void = {}
    var onDismissLaunchError: () -> Void = {}
    var onGoLive: ([ResolvedItem]) -> Void

    var body: some View {
        HSplitView {
            LibraryView(viewModel: library, onAdd: { track in
                _ = try? builder.addTrack(track)
            })
            .frame(minWidth: 300)
            PlaylistBuilderView(
                viewModel: builder,
                availableTracks: library.allRows.map(\.track),
                selectedItemID: builder.selectedTrackItemID,
                onSelectTrack: { requestSelection($0) },
                onEditCut: { requestEditCut($0) },
                onGoLive: { program in
                    BuildGoLiveCoordinator(
                        songEditor: songEditor,
                        drafts: draftCoordinator,
                        goLive: onGoLive
                    ).perform(program: program)
                },
                onRemoveItems: { requestRemoval($0) },
                onUndo: { requestUndo() }
            )
            .frame(minWidth: 320)
            SongEditorView(
                viewModel: songEditor,
                builder: builder,
                coordinator: draftCoordinator
            )
            .frame(minWidth: 420)
        }
        .onChange(of: builder.selectedTrackItemID) { _, _ in
            songEditor.reloadFromBuilder()
        }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                if let launchErrorMessage {
                    notice("Library check", launchErrorMessage, onDismissLaunchError)
                }
                if !importFailures.isEmpty {
                    notice("Import problems", importFailures.joined(separator: "\n"), onDismissImport)
                }
            }
            .padding(8)
        }
        .overlay(alignment: .topTrailing) {
            if updatesFrozen {
                Label("Updates frozen", systemImage: "pause.circle")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                    .padding(8)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Updates frozen")
            }
        }
    }

    /// All song selection changes funnel here so in-progress detail/cue drafts
    /// commit against the current song before selection moves, and a dirty cut
    /// draft always asks before being discarded. Selecting the current song
    /// keeps its cut draft.
    private func requestSelection(_ entry: PlaylistEntry?) {
        let newID = entry?.item.id
        resignFocusAndCommitDrafts()
        songEditor.cancelPendingRange()
        guard songEditor.canChangeSelection(to: newID) else {
            promptDiscardSelection(newID)
            return
        }
        builder.selectedTrackItemID = newID
        songEditor.reloadFromBuilder()
    }

    private func requestEditCut(_ entry: PlaylistEntry) {
        let targetID = entry.item.id
        requestSelection(entry)
        guard builder.selectedTrackItemID == targetID else { return }
        songEditor.cancelPendingRange()
        songEditor.mode = .trim
    }

    private func promptDiscardSelection(_ newID: UUID?) {
        guard confirmDiscardDirtyCut() else { return }
        builder.selectedTrackItemID = newID
        songEditor.reloadFromBuilder()
    }

    private func requestRemoval(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let guardResult = BuildDestructiveGuard(builder: builder, songEditor: songEditor)
        if guardResult.removalAffectsSelection(ids) {
            songEditor.cancelPendingRange()
            if guardResult.requiresDiscardBeforeRemoving(ids) {
                guard confirmDiscardDirtyCut() else { return }
            }
            // The selected song (or a Block containing it) is being removed;
            // its edits disappear with it, so no draft flush is needed.
        } else {
            resignFocusAndCommitDrafts()
            songEditor.cancelPendingRange()
        }
        for id in ids {
            try? builder.removeItem(id: id)
        }
    }

    private func requestUndo() {
        let guardResult = BuildDestructiveGuard(builder: builder, songEditor: songEditor)
        if guardResult.requiresDiscardBeforeUndo() {
            songEditor.cancelPendingRange()
            let shouldDiscard = draftCoordinator.withSuppressedCommits {
                confirmDiscardDirtyCut()
            }
            guard shouldDiscard else { return }
            songEditor.discardCutChanges()
            draftCoordinator.withSuppressedCommits {
                _ = try? builder.undo()
            }
            return
        }
        resignFocusAndCommitDrafts()
        songEditor.cancelPendingRange()
        _ = try? builder.undo()
    }

    private func resignFocusAndCommitDrafts() {
        NSApp?.keyWindow?.makeFirstResponder(nil)
        draftCoordinator.commitPendingEdits()
    }

    private func confirmDiscardDirtyCut() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Discard unsaved trim/fade edits?"
        alert.informativeText = "Switching or removing this song will discard the trim, fade and crossfade changes you have not saved."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func notice(_ title: String, _ message: String, _ dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Dismiss", action: dismiss)
                .font(.caption)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}
