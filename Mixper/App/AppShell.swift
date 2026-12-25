import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

enum AppShellError: Error, Equatable {
    case unavailable
}

/// Injectable composition seam. Production uses Application Support, real
/// audio engines, the system output provider, and background analysis/scanning.
/// Tests pass an in-memory store, temp library root, fake engines/clock, and
/// disable background timers so no user data or audio hardware is touched.
struct AppShellDependencies {
    var libraryRoot: URL
    var makeStore: (URL) throws -> LibraryStore
    var previewEngine: PlaybackControlling
    var liveEngine: PlaybackControlling
    var recoveryClock: RecoveryClock
    var liveOutputProvider: LiveOutputProviding
    var liveSleep: LiveSleepAsserting
    var makeAnalysisQueue: (LibraryStore, URL) -> AnalysisQueue
    var runBackgroundWork: Bool
    var playbackJournalAssertOnError: Bool
    var updater: AppUpdater
    var now: () -> Date
    var onboardingStore: OnboardingStore? = nil

    init(
        libraryRoot: URL = AppShell.defaultLibraryRoot(),
        makeStore: ((URL) throws -> LibraryStore)? = nil,
        previewEngine: PlaybackControlling = PlaybackEngine(),
        liveEngine: PlaybackControlling = PlaybackEngine(),
        recoveryClock: RecoveryClock = DispatchRecoveryClock(),
        liveOutputProvider: LiveOutputProviding = SystemOutputDeviceProvider(),
        liveSleep: LiveSleepAsserting = ProcessInfoSleepAssertion(),
        makeAnalysisQueue: ((LibraryStore, URL) -> AnalysisQueue)? = nil,
        runBackgroundWork: Bool = true,
        playbackJournalAssertOnError: Bool = true,
        updater: AppUpdater = AppUpdater(),
        now: @escaping () -> Date = { Date() },
        onboardingStore: OnboardingStore? = nil
    ) {
        self.libraryRoot = libraryRoot
        self.makeStore = makeStore ?? { root in
            try LibraryStore(path: root.appendingPathComponent("Library.sqlite"))
        }
        self.previewEngine = previewEngine
        self.liveEngine = liveEngine
        self.recoveryClock = recoveryClock
        self.liveOutputProvider = liveOutputProvider
        self.liveSleep = liveSleep
        self.makeAnalysisQueue = makeAnalysisQueue ?? { store, root in
            AnalysisQueue(
                store: store,
                libraryRoot: root,
                bpmDetectorFactory: { BeatThisBPMDetector() },
                loudnessMeasurerFactory: { LoudnessAnalyzer() }
            )
        }
        self.runBackgroundWork = runBackgroundWork
        self.playbackJournalAssertOnError = playbackJournalAssertOnError
        self.updater = updater
        self.now = now
        self.onboardingStore = onboardingStore
    }

    static func production() -> AppShellDependencies {
        AppShellDependencies()
    }
}

/// Composition root for the single-window app. Owns persistence, background
/// services, the Start Page tabs, the current Playlist workspace, and both
/// audio engines (Edit preview vs Live) so no concurrent playback can occur.
@MainActor
final class AppShell: ObservableObject {
    @Published private(set) var errorMessage: String?
    @Published private(set) var updatesFrozen: Bool
    @Published private(set) var lastImportSummary: ImportSummary?
    @Published private(set) var launchJournalError: String?
    @Published private(set) var launchRestoreNotice: String?
    @Published private(set) var inspector: TrackInspectorViewModel?
    @Published var startTab: StartTab = .library
    @Published private(set) var workspace: PlaylistWorkspaceViewModel?
    @Published var isHelpPresented = false

    let updateFlow: UpdateFlowController
    private(set) var library: LibraryViewModel?
    private(set) var catalog: PlaylistCatalogViewModel?
    private(set) var store: LibraryStore?
    private(set) var repository: LibraryRepository?
    private(set) var playlistRepository: PlaylistRepository?
    private(set) var importer: Importer?
    private(set) var analysisQueue: AnalysisQueue?
    private(set) var analysisMonitor: AnalysisMonitor?
    private(set) var sourceFolderCoordinator: SourceFolderCoordinator?
    private(set) var liveJournal: PlaybackJournal?
    private(set) var liveRecoveryController: RecoveryController?

    var isLiveActive: Bool { workspace?.mode == .live }
    var importMenuEnabled: Bool { !isLiveActive }

    let previewEngine: PlaybackControlling
    let liveEngine: PlaybackControlling
    let onboarding: OnboardingStore
    private let dependencies: AppShellDependencies
    private let updater: AppUpdater
    private let libraryRoot: URL
    private let recentErrorKinds = RecentErrorKinds()
    private var updateFlowCancellable: AnyCancellable?

    init(dependencies: AppShellDependencies = .production()) {
        self.dependencies = dependencies
        self.libraryRoot = dependencies.libraryRoot
        self.previewEngine = dependencies.previewEngine
        self.liveEngine = dependencies.liveEngine
        self.onboarding = dependencies.onboardingStore ?? OnboardingStore()
        let updater = dependencies.updater
        self.updater = updater
        self.updatesFrozen = updater.freezeUpdates
        self.updateFlow = UpdateFlowController(updater: updater)
        do {
            try setUp()
        } catch {
            errorMessage = "Could not start mixper: \(error)"
        }
        updateFlowCancellable = updateFlow.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
    }

    func setUpdatesFrozen(_ frozen: Bool) {
        updater.freezeUpdates = frozen
        updatesFrozen = frozen
    }

    // MARK: - Help

    func showHelp() {
        isHelpPresented = true
    }

    func closeHelp() {
        isHelpPresented = false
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
            panel.nameFieldStringValue = "mixper-Diagnostics.log"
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

    @discardableResult
    func exportLibrary(to bundleURL: URL) throws -> ExportSummary {
        guard let store else { throw AppShellError.unavailable }
        return try ExportBundle(store: store, libraryRoot: libraryRoot).export(to: bundleURL)
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Import

    func importAudioFiles(mode: StorageModeChoice) {
        guard importMenuEnabled else { return }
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

    @discardableResult
    func importFiles(_ urls: [URL], mode: StorageModeChoice) async -> ImportSummary {
        guard importMenuEnabled, let library else { return ImportSummary() }
        let summary = await library.importFiles(urls: urls, mode: mode)
        lastImportSummary = summary
        workspace?.refreshTrackCatalog()
        return summary
    }

    @discardableResult
    func importDroppedFiles(_ urls: [URL]) async -> ImportSummary {
        guard importMenuEnabled, let library else { return ImportSummary() }
        let summary = await library.importFromDrop(urls: urls)
        lastImportSummary = summary
        workspace?.refreshTrackCatalog()
        return summary
    }

    func dismissImportSummary() {
        lastImportSummary = nil
        library?.dismissImportSummary()
    }

    // MARK: - Navigation

    /// Opens a Playlist in the workspace, always in Edit Mode. Called from the
    /// catalog's `onOpenPlaylist` callback and its create/open actions.
    func openPlaylist(id: UUID) {
        teardownWorkspace()
        guard let workspace = makeWorkspace(playlistID: id) else { return }
        self.workspace = workspace
        startTab = .playlists
    }

    /// Back from the workspace returns to the Start Page on the Playlists tab.
    func closeWorkspace() {
        teardownWorkspace()
        startTab = .playlists
        catalog?.reload()
        library?.refresh()
    }

    private func teardownWorkspace() {
        if let workspace {
            workspace.onModeChanged = nil
            workspace.onSegmentsChanged = nil
            workspace.onRequestCloseWorkspace = nil
            if let live = workspace.liveViewModel {
                if case .playing = live.state {
                    live.togglePlayPause()
                }
                live.deactivate()
            }
            workspace.editPreview.pause()
            workspace.editPreview.reset()
        }
        liveEngine.pause()
        liveEngine.duck(false)
        analysisQueue?.setLiveActive(false)
        self.workspace = nil
        inspector = nil
        // Explicit Back / close discards the saved Live session; crash or quit
        // preserves it so the next launch can restore the paused hold.
        liveJournal?.clear()
    }

    private func makeWorkspace(playlistID: UUID) -> PlaylistWorkspaceViewModel? {
        guard let store, let repository, let playlistRepository else { return nil }
        let workspace = PlaylistWorkspaceViewModel(
            playlistID: playlistID,
            store: store,
            repository: repository,
            playlistRepository: playlistRepository,
            analysisMonitor: analysisMonitor,
            playbackEngine: previewEngine,
            liveSessionFactory: { [weak self] plan in
                guard let self else {
                    preconditionFailure("AppShell deallocated while starting Live")
                }
                return self.makeLiveSession(for: plan)
            }
        )
        workspace.onSegmentsChanged = { [weak self] _, _ in
            self?.library?.refresh()
            self?.catalog?.reload()
        }
        workspace.onModeChanged = { [weak self] mode in
            self?.workspaceModeDidChange(mode)
        }
        workspace.onRequestCloseWorkspace = { [weak self] in
            self?.closeWorkspace()
        }
        return workspace
    }

    private func makeLiveSession(for plan: LiveLaunchPlan) -> LiveViewModel {
        guard let controller = liveRecoveryController else {
            preconditionFailure("Live recovery controller unavailable")
        }
        return LiveViewModel(
            controller: controller,
            engine: liveEngine,
            playlistID: plan.playlistID,
            program: plan.program,
            info: plan.info,
            outputProvider: dependencies.liveOutputProvider,
            sleep: dependencies.liveSleep,
            now: dependencies.now
        )
    }

    private func workspaceModeDidChange(_ mode: WorkspaceMode) {
        switch mode {
        case .live:
            workspace?.editPreview.pause()
            workspace?.editPreview.reset()
            analysisQueue?.setLiveActive(true)
            liveEngine.duck(false)
            onboarding.recordLiveEntry()
        case .edit:
            workspace?.liveViewModel?.deactivate()
            liveEngine.pause()
            liveEngine.duck(false)
            analysisQueue?.setLiveActive(false)
        }
        // Live-active gating (Import/Update commands, Source Folder closure)
        // derives from the workspace mode, so shell observers must invalidate
        // immediately when Edit<->Live changes.
        objectWillChange.send()
    }

    private func restoreLiveSessionIfApplicable() {
        guard let controller = liveRecoveryController else { return }
        let snapshot = controller.restoreHeldStateOnLaunch()
        if let error = controller.lastLaunchJournalError {
            launchJournalError = "Could not read the saved playback position (journal error: \(error.localizedDescription)). Nothing is playing; press play when ready."
        }
        guard let snapshot else { return }
        guard let playlistRepository,
              let playlist = try? playlistRepository.loadPlaylist(id: snapshot.playlistID),
              let workspace = makeWorkspace(playlistID: playlist.id) else {
            launchRestoreNotice = "The saved Live session's Playlist is no longer available. Nothing is playing."
            liveJournal?.clear()
            return
        }
        self.workspace = workspace
        startTab = .playlists

        if let entryID = snapshot.entryID {
            guard workspace.snapshot.entries.contains(where: { $0.id == entryID }) else {
                launchRestoreNotice = "The saved Live position was in an entry that was removed from this Playlist. Nothing is playing."
                liveJournal?.clear()
                return
            }
            guard workspace.journaledEntryIsPlayable(entryID: entryID) else {
                workspace.selectEntry(id: entryID)
                workspace.presentRestorePreflightIfNeeded()
                launchRestoreNotice = "The saved Live Track is unavailable. Nothing is playing until its file is restored and you press Go Live."
                liveJournal?.clear()
                return
            }
        }

        if workspace.presentRestorePreflightIfNeeded() {
            if let entryID = snapshot.entryID {
                workspace.selectEntry(id: entryID)
            }
            return
        }

        if workspace.restoreLiveHold(skipUnavailable: false) {
            startTab = .playlists
        } else {
            workspace.onModeChanged = nil
            workspace.onSegmentsChanged = nil
            self.workspace = nil
            launchRestoreNotice = "The saved Live session could not be restored. Nothing is playing."
            liveJournal?.clear()
        }
    }

    // MARK: - Composition

    private func setUp() throws {
        let root = libraryRoot
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let store = try dependencies.makeStore(root)
        self.store = store
        let errorKinds = recentErrorKinds
        updateFlow.diagnostics = DiagnosticsExport(
            store: store,
            recentErrorKinds: { errorKinds.snapshot() }
        )
        let repository = LibraryRepository(store: store, libraryRoot: root)
        self.repository = repository
        let playlistRepository = PlaylistRepository(store: store)
        self.playlistRepository = playlistRepository
        let importer = Importer(store: store, libraryRoot: root)
        self.importer = importer

        // Reconcile missing/restored source files at launch before building
        // the catalog/workspace or restoring a journaled Live session.
        _ = try? importer.reconcile()

        let queue = dependencies.makeAnalysisQueue(store, root)
        let monitor = AnalysisMonitor(queue: queue)
        let coordinator = SourceFolderCoordinator(
            store: store,
            libraryRoot: root,
            importer: importer,
            analysisQueue: queue,
            isLiveActive: { [weak self] in self?.isLiveActive ?? false }
        )
        let library = LibraryViewModel(
            store: store,
            repository: repository,
            playlistRepository: playlistRepository,
            importer: importer,
            analysisQueue: queue,
            analysisMonitor: monitor,
            sourceFolderCoordinator: coordinator
        )
        self.analysisQueue = queue
        self.analysisMonitor = monitor
        self.sourceFolderCoordinator = coordinator
        self.library = library
        let catalog = PlaylistCatalogViewModel(
            store: store,
            repository: repository,
            playlistRepository: playlistRepository
        )
        self.catalog = catalog

        library.onPlaylistsChanged = { [weak catalog] in
            catalog?.reload()
        }
        catalog.onPlaylistsChanged = { [weak self] in
            self?.library?.refresh()
        }
        catalog.onOpenPlaylist = { [weak self] playlistID in
            self?.openPlaylist(id: playlistID)
        }
        library.onOpenInspector = { [weak self] trackID, focus in
            self?.openTrackInspector(trackID: trackID, focus: focus)
        }

        let journal = PlaybackJournal(
            store: store,
            assertOnError: dependencies.playbackJournalAssertOnError
        )
        let trackRepository = repository
        let outputProvider = dependencies.liveOutputProvider
        let controller = RecoveryController(
            engine: liveEngine,
            journal: journal,
            clock: dependencies.recoveryClock,
            trackName: { trackID in
                (try? trackRepository.loadTrack(id: trackID))?.title
            },
            outputName: { outputProvider.currentOutput().name }
        )
        self.liveJournal = journal
        self.liveRecoveryController = controller

        restoreLiveSessionIfApplicable()

        // Set ONCE. Queue callbacks are delivered off-main; every callback hops
        // to the main actor before touching a view model.
        queue.onProgress = { [weak self] _, _ in
            Task { @MainActor in
                self?.library?.refresh()
            }
        }
        queue.onError = { [weak self] _, error in
            errorKinds.record(error)
            Task { @MainActor in
                self?.library?.refresh()
            }
        }
        coordinator.onImportSummary = { [weak self] summary in
            Task { @MainActor in
                self?.lastImportSummary = summary
                self?.library?.recordImportSummary(summary)
                self?.library?.refresh()
                self?.workspace?.refreshTrackCatalog()
            }
        }

        guard dependencies.runBackgroundWork else { return }
        queue.enqueueStale()
        coordinator.start()
    }

    /// Presents the Track Inspector. Library routes both context actions through
    /// the same focus-typed callback; Playlist callers pass `openedFromPlaylist`
    /// so the shared-scope Segment hint is shown.
    func openTrackInspector(
        trackID: UUID,
        focus: TrackInspectorFocus,
        openedFromPlaylist: Bool = false
    ) {
        guard let store, let repository else { return }
        workspace?.pausePreview()
        let inspector = TrackInspectorViewModel(
            store: store,
            repository: repository,
            trackID: trackID,
            focus: focus,
            openedFromPlaylist: openedFromPlaylist,
            playbackEngine: previewEngine
        )
        inspector.onTracksChanged = { [weak self] in
            self?.library?.refresh()
            self?.catalog?.reload()
            self?.workspace?.refreshTrackCatalog()
        }
        inspector.onSegmentsChanged = { [weak self] _, _ in
            self?.library?.refresh()
            self?.catalog?.reload()
            self?.workspace?.reload()
        }
        self.inspector = inspector
    }

    func closeTrackInspector() {
        inspector?.stopPreview()
        inspector = nil
        workspace?.reloadPreviewAfterExternalEngineUse()
    }

    // MARK: - Workspace track actions

    func showInFinder(track: Track) {
        library?.reveal(trackID: track.id)
    }

    func locateTrack(id: UUID) {
        library?.locate(trackID: id)
        workspace?.refreshTrackCatalog()
    }

    nonisolated static func defaultLibraryRoot() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Mixper", isDirectory: true)
    }
}

struct AppShellView: View {
    @ObservedObject var shell: AppShell

    var body: some View {
        VStack(spacing: 0) {
            if let launchJournalError = shell.launchJournalError {
                launchBanner(
                    launchJournalError,
                    systemImage: "exclamationmark.triangle.fill",
                    palette: MixperColors.error
                )
            }
            if let launchRestoreNotice = shell.launchRestoreNotice {
                launchBanner(
                    launchRestoreNotice,
                    systemImage: "info.circle.fill",
                    palette: MixperColors.info
                )
            }
            content
        }
        .sheet(
            isPresented: Binding(
                get: { shell.isHelpPresented },
                set: { if !$0 { shell.closeHelp() } }
            )
        ) {
            HelpSheetView(onClose: { shell.closeHelp() })
        }
    }

    private func launchBanner(
        _ message: String,
        systemImage: String,
        palette: StatusColors
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(palette.foreground.color)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout.weight(.semibold))
                .foregroundStyle(palette.foreground.color)
                .textSelection(.enabled)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface.color)
    }

    private var content: some View {
        Group {
            if let errorMessage = shell.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(MixperColors.error.foreground.color)
                    Text(errorMessage)
                        .font(.headline)
                        .foregroundStyle(MixperColors.error.foreground.color)
                        .multilineTextAlignment(.center)
                }
                .padding(40)
            } else if let workspace = shell.workspace {
                PlaylistWorkspaceView(
                    viewModel: workspace,
                    onBack: { shell.closeWorkspace() },
                    onShowInFinder: { shell.showInFinder(track: $0) },
                    onLocateTrack: { shell.locateTrack(id: $0) },
                    onShowTrackInfo: { trackID in
                        shell.openTrackInspector(
                            trackID: trackID,
                            focus: .info,
                            openedFromPlaylist: true
                        )
                    },
                    onImportAudio: { shell.importAudioFiles(mode: .copyDefault) },
                    onboarding: shell.onboarding
                )
            } else if let library = shell.library, let catalog = shell.catalog {
                StartPageView(
                    library: library,
                    catalog: catalog,
                    onboarding: shell.onboarding,
                    tab: $shell.startTab,
                    onImportAudio: { shell.importAudioFiles(mode: .copyDefault) },
                    onOpenPlaylist: { shell.openPlaylist(id: $0) },
                    onShowHelp: { shell.showHelp() }
                )
            } else {
                Text("Loading Track Library…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
        .sheet(
            isPresented: Binding(
                get: { shell.inspector != nil },
                set: { if !$0 { shell.closeTrackInspector() } }
            )
        ) {
            if let inspector = shell.inspector {
                TrackInspectorView(viewModel: inspector) {
                    shell.closeTrackInspector()
                }
            }
        }
    }
}
