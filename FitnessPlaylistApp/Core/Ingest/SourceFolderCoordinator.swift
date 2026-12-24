import Foundation

enum SourceFolderCoordinatorError: Error, Equatable {
    case notADirectory(URL)
}

/// Owns configured Source Folders: add/remove/scan, watching for new files, and
/// importing only content hashes not already in the Track Library. All database
/// writes and file I/O during a scan run off the main actor.
@MainActor
final class SourceFolderCoordinator {
    var onImportSummary: ((ImportSummary) -> Void)?

    private let repository: LibraryRepository
    private let importer: Importer
    private let analysisQueue: AnalysisQueue?
    private let isLiveActive: () -> Bool
    private let scanInterval: TimeInterval
    private let scanQueue = DispatchQueue(
        label: "FitnessPlaylist.SourceFolderCoordinator.scan",
        qos: .utility
    )
    private let timerQueue = DispatchQueue(
        label: "FitnessPlaylist.SourceFolderCoordinator.timer",
        qos: .utility
    )
    private var timer: DispatchSourceTimer?
    private var started = false

    init(
        store: LibraryStore,
        libraryRoot: URL,
        importer: Importer? = nil,
        analysisQueue: AnalysisQueue? = nil,
        isLiveActive: @escaping () -> Bool = { false },
        scanInterval: TimeInterval = 5
    ) {
        self.repository = LibraryRepository(store: store, libraryRoot: libraryRoot)
        self.importer = importer ?? Importer(store: store, libraryRoot: libraryRoot)
        self.analysisQueue = analysisQueue
        self.isLiveActive = isLiveActive
        self.scanInterval = max(0.1, scanInterval)
    }

    // MARK: - Configuration

    func addFolder(url: URL, mode: StorageModeChoice) async throws {
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw SourceFolderCoordinatorError.notADirectory(standardized)
        }
        let folder = try repository.addSourceFolder(url: standardized, mode: mode)
        await scan(folder)
    }

    /// Removes only the folder configuration; Tracks and source files remain.
    func removeFolder(id: UUID) throws {
        try repository.removeSourceFolder(id: id)
    }

    func scanNow(id: UUID) async {
        guard let folder = try? repository.loadSourceFolder(id: id) else { return }
        await scan(folder)
    }

    // MARK: - Watching

    func start() {
        guard !started else { return }
        started = true

        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + scanInterval, repeating: scanInterval)
        timer.setEventHandler { [weak self] in
            Task { @MainActor in
                await self?.scanAllFolders()
            }
        }
        timer.resume()
        self.timer = timer

        Task { @MainActor [weak self] in
            await self?.scanAllFolders()
        }
    }

    func stop() {
        started = false
        timer?.cancel()
        timer = nil
    }

    // MARK: - Scanning

    private func scanAllFolders() async {
        guard !isLiveActive() else { return }
        guard let folders = try? repository.loadSourceFolders() else { return }
        for folder in folders {
            await scan(folder)
        }
    }

    private func scan(_ folder: SourceFolder) async {
        // Live owns the audio path: defer folder imports until it ends.
        guard !isLiveActive() else { return }
        let importer = self.importer
        let repository = self.repository
        let summary: ImportSummary = await withCheckedContinuation { continuation in
            scanQueue.async {
                continuation.resume(
                    returning: Self.performScan(
                        folder: folder,
                        importer: importer,
                        repository: repository
                    )
                )
            }
        }
        onImportSummary?(summary)
        if let analysisQueue, !summary.importedTrackIDs.isEmpty {
            analysisQueue.enqueue(trackIDs: summary.importedTrackIDs, priority: .batch)
        }
    }

    private nonisolated static func performScan(
        folder: SourceFolder,
        importer: Importer,
        repository: LibraryRepository
    ) -> ImportSummary {
        let candidates = SourceFolderScanner.audioFileURLs(recursivelyUnder: folder.path)
        let existingHashes = Set(
            (try? repository.loadTracks(includeUnavailable: true))?.map(\.contentSHA256) ?? []
        )
        var identity = FileIdentity()
        var seen = existingHashes
        var newURLs: [URL] = []
        for url in candidates {
            if let hash = try? identity.sha256(of: url) {
                guard !seen.contains(hash) else { continue }
                seen.insert(hash)
            }
            newURLs.append(url)
        }

        let report = importer.importBatch(at: newURLs, mode: folder.mode)
        try? repository.updateSourceFolderScan(id: folder.id, lastScanAt: Date())
        return ImportSummary(
            importedTrackIDs: report.importedTrackIDs,
            duplicateTrackIDs: report.duplicatesByHash,
            undecodable: report.undecodable.map { (url: $0.0, reason: $0.1) }
        )
    }
}
