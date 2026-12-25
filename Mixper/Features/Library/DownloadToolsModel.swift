import Combine
import Foundation

@MainActor
final class DownloadToolsModel: ObservableObject {
    enum State: Equatable {
        case checking
        case needsInstall
        case ready(InstalledToolSet)
        case installing(progress: ToolInstallProgress, previous: InstalledToolSet?)
        case failed(message: String)
    }

    private enum InstallOutcome {
        case success(ToolInstallResult)
        case cancelled
        case failure(String)
    }

    @Published private(set) var state: State
    @Published private(set) var notice: String?

    private let locator: DownloadToolSetLocating
    private let installer: DownloadToolInstalling
    private let specs: [ToolSpec]
    private var activeInstallID: UUID?
    private var installTask: Task<Result<ToolInstallResult, Error>, Never>?

    init(
        locator: DownloadToolSetLocating,
        installer: DownloadToolInstalling,
        specs: [ToolSpec] = ToolManifest.all
    ) {
        self.locator = locator
        self.installer = installer
        self.specs = specs
        self.state = .checking
    }

    var isBusy: Bool {
        if case .installing = state { return true }
        return false
    }

    var isReady: Bool {
        if case .ready = state { return true }
        return false
    }

    func refresh() {
        guard activeInstallID == nil else { return }
        if let set = locator.locateSet() {
            state = .ready(set)
        } else {
            state = .needsInstall
        }
    }

    func prepareForDownload() async -> Bool {
        switch state {
        case .checking, .failed:
            refresh()
        case .needsInstall, .ready, .installing:
            break
        }
        if isReady {
            notice = nil
            return true
        }
        guard !isBusy else { return false }
        notice = nil
        let previous = currentReadySet
        let outcome = await runInstall(previous: previous)
        switch outcome {
        case .success:
            refresh()
            return isReady
        case .cancelled:
            return isReady
        case let .failure(message):
            state = .failed(message: message)
            return false
        }
    }

    func updateTools() async {
        guard !isBusy else { return }
        notice = nil
        let previous = currentReadySet
        let outcome = await runInstall(previous: previous)
        switch outcome {
        case let .success(result):
            refresh()
            notice = result.installedToolIDs.isEmpty
                ? "Tools are up to date."
                : "Download tools updated."
        case .cancelled:
            break
        case let .failure(message):
            state = .failed(message: message)
        }
    }

    func cancel() {
        guard case let .installing(_, previous) = state else { return }
        activeInstallID = nil
        let task = installTask
        installTask = nil
        task?.cancel()
        restore(previous)
        notice = nil
    }

    private var currentReadySet: InstalledToolSet? {
        if case let .ready(set) = state { return set }
        return nil
    }

    private func restore(_ previous: InstalledToolSet?) {
        state = previous.map { .ready($0) } ?? .needsInstall
    }

    private func runInstall(previous: InstalledToolSet?) async -> InstallOutcome {
        let id = UUID()
        activeInstallID = id
        state = .installing(progress: Self.startingProgress(for: specs), previous: previous)
        let installer = self.installer
        let specs = self.specs
        let task = Task<Result<ToolInstallResult, Error>, Never> { [weak self] in
            do {
                let result = try await installer.install(specs: specs) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeInstallID == id else { return }
                        self.state = .installing(progress: progress, previous: previous)
                    }
                }
                return .success(result)
            } catch {
                return .failure(error)
            }
        }
        installTask = task
        let raw = await task.value
        guard activeInstallID == id else { return .cancelled }
        activeInstallID = nil
        installTask = nil
        switch raw {
        case let .success(result):
            return .success(result)
        case let .failure(error):
            if task.isCancelled
                || error is CancellationError
                || (error as? ToolInstallError) == .cancelled {
                restore(previous)
                return .cancelled
            }
            return .failure(error.localizedDescription)
        }
    }

    private static func startingProgress(for specs: [ToolSpec]) -> ToolInstallProgress {
        if let first = specs.first {
            return ToolInstallProgress(
                toolID: first.id,
                phase: .downloading,
                downloadedBytes: 0,
                totalBytes: Int64(first.approximateBytes)
            )
        }
        return ToolInstallProgress(
            toolID: "",
            phase: .downloading,
            downloadedBytes: 0,
            totalBytes: nil
        )
    }
}
