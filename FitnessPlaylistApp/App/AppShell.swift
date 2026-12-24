import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

/// Composition root for the single-window app. Task 1 keeps a minimal Start
/// page placeholder while owning the update/diagnostics infrastructure and
/// import plumbing; later tasks build the real Track Library and Playlists UI.
@MainActor
final class AppShell: ObservableObject {
    @Published private(set) var errorMessage: String?
    @Published private(set) var updatesFrozen: Bool
    @Published private(set) var lastImportSummary: ImportSummary?
    @Published private(set) var inspector: TrackInspectorViewModel?

    let updateFlow: UpdateFlowController
    private(set) var library: LibraryViewModel?
    private(set) var catalog: PlaylistCatalogViewModel?
    var isLiveActive: Bool { false }

    private let updater: AppUpdater
    private let recentErrorKinds = RecentErrorKinds()
    private var updateFlowCancellable: AnyCancellable?
    private var store: LibraryStore?
    private var repository: LibraryRepository?
    private var importer: Importer?
    private var analysisQueue: AnalysisQueue?
    private var analysisMonitor: AnalysisMonitor?
    private var sourceFolderCoordinator: SourceFolderCoordinator?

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

    @discardableResult
    func importFiles(_ urls: [URL], mode: StorageModeChoice) async -> ImportSummary {
        guard let library else { return ImportSummary() }
        let summary = await library.importFiles(urls: urls, mode: mode)
        lastImportSummary = summary
        return summary
    }

    func dismissImportSummary() {
        lastImportSummary = nil
        library?.dismissImportSummary()
    }

    // MARK: - Composition

    private func setUp() throws {
        let root = Self.libraryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let store = try LibraryStore(path: root.appendingPathComponent("Library.sqlite"))
        self.store = store
        let errorKinds = recentErrorKinds
        updateFlow.diagnostics = DiagnosticsExport(
            store: store,
            recentErrorKinds: { errorKinds.snapshot() }
        )
        let repository = LibraryRepository(store: store, libraryRoot: root)
        self.repository = repository
        let playlistRepository = PlaylistRepository(store: store)
        let importer = Importer(store: store, libraryRoot: root)
        self.importer = importer

        let queue = AnalysisQueue(
            store: store,
            libraryRoot: root,
            bpmDetectorFactory: { BeatThisBPMDetector() },
            loudnessMeasurerFactory: { LoudnessAnalyzer() }
        )
        let monitor = AnalysisMonitor(queue: queue)
        let coordinator = SourceFolderCoordinator(
            store: store,
            libraryRoot: root,
            importer: importer,
            analysisQueue: queue,
            isLiveActive: { false }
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
        self.library?.onOpenInspector = { [weak self] trackID, focus in
            self?.openTrackInspector(trackID: trackID, focus: focus)
        }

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
                self?.library?.refresh()
            }
        }

        queue.enqueueStale()
        coordinator.start()

        let libraryForReconcile = library
        Task.detached(priority: .utility) {
            _ = try? importer.reconcile()
            await MainActor.run {
                libraryForReconcile.refresh()
            }
        }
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
        let inspector = TrackInspectorViewModel(
            store: store,
            repository: repository,
            trackID: trackID,
            focus: focus,
            openedFromPlaylist: openedFromPlaylist
        )
        inspector.onTracksChanged = { [weak self] in
            self?.library?.refresh()
        }
        inspector.onSegmentsChanged = { [weak self] _, _ in
            self?.library?.refresh()
        }
        self.inspector = inspector
    }

    func closeTrackInspector() {
        inspector = nil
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
            } else if let library = shell.library, let catalog = shell.catalog {
                StartPageView(library: library, catalog: catalog)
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
