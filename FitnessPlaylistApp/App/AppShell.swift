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

    let updateFlow: UpdateFlowController
    var isLiveActive: Bool { false }

    private let updater: AppUpdater
    private let recentErrorKinds = RecentErrorKinds()
    private var updateFlowCancellable: AnyCancellable?
    private var store: LibraryStore?
    private var importer: Importer?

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
        guard let importer else { return ImportSummary() }
        let report = importer.importBatch(at: urls, mode: mode)
        let summary = ImportSummary(
            importedTrackIDs: report.importedTrackIDs,
            duplicateTrackIDs: report.duplicatesByHash,
            undecodable: report.undecodable
        )
        lastImportSummary = summary
        return summary
    }

    func dismissImportSummary() {
        lastImportSummary = nil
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
        self.importer = Importer(store: store, libraryRoot: root)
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
        VStack(spacing: 12) {
            if let errorMessage = shell.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.orange)
                Text(errorMessage)
                    .font(.headline)
                    .multilineTextAlignment(.center)
            } else {
                Text("Fitness Playlist")
                    .font(.largeTitle.weight(.semibold))
                Text("Track Library and Playlists")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(40)
        .frame(minWidth: 1040, minHeight: 680)
    }
}
