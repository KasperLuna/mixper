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

    private struct FolderScanCache {
        var processed: [String: FileIdentity.Stamp] = [:]
        var failed: [String: FileIdentity.Stamp] = [:]
    }

    private struct ScanCandidate {
        let url: URL
        let stamp: FileIdentity.Stamp?
    }

    private struct PreparedScan {
        var cache: FolderScanCache
        var candidates: [ScanCandidate]
    }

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
    private var folderCaches: [UUID: FolderScanCache] = [:]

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
        await scan(folder, retryFailed: true)
    }

    /// Removes only the folder configuration; Tracks and source files remain.
    func removeFolder(id: UUID) throws {
        try repository.removeSourceFolder(id: id)
        folderCaches.removeValue(forKey: id)
    }

    /// Manual rescan: retries remembered failures and picks up new/changed files.
    func scanNow(id: UUID) async {
        guard let folder = try? repository.loadSourceFolder(id: id) else { return }
        await scan(folder, retryFailed: true)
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

    /// Periodic pass: unchanged processed files are skipped by stamp and
    /// unchanged failures stay suppressed until the file changes or a manual
    /// rescan (`scanNow`) requests a retry.
    func scanAllFolders(retryFailed: Bool = false) async {
        guard !isLiveActive() else { return }
        guard let folders = try? repository.loadSourceFolders() else { return }
        for folder in folders {
            await scan(folder, retryFailed: retryFailed)
        }
    }

    private func scan(_ folder: SourceFolder, retryFailed: Bool) async {
        // Live owns the audio path: defer folder imports until it ends.
        guard !isLiveActive() else { return }
        if retryFailed {
            folderCaches[folder.id]?.failed.removeAll()
        }
        let repository = self.repository
        let cacheBefore = folderCaches[folder.id] ?? FolderScanCache()
        let prepared: PreparedScan = await withCheckedContinuation { continuation in
            scanQueue.async {
                continuation.resume(
                    returning: Self.prepareScan(
                        folder: folder,
                        cache: cacheBefore,
                        repository: repository
                    )
                )
            }
        }
        var cache = prepared.cache

        let importer = self.importer
        var importedTrackIDs: [UUID] = []
        var revivedTrackIDs: [UUID] = []
        var duplicateTrackIDs: [UUID] = []
        var undecodable: [(url: URL, reason: String)] = []
        var stoppedForLive = false

        for candidate in prepared.candidates {
            if isLiveActive() {
                stoppedForLive = true
                break
            }
            let single: ImportReport = await withCheckedContinuation { continuation in
                scanQueue.async {
                    continuation.resume(
                        returning: importer.importBatch(at: [candidate.url], mode: folder.mode)
                    )
                }
            }
            importedTrackIDs.append(contentsOf: single.importedTrackIDs)
            revivedTrackIDs.append(contentsOf: single.revivedTrackIDs)
            duplicateTrackIDs.append(contentsOf: single.duplicatesByHash)
            undecodable.append(contentsOf: single.undecodable.map { (url: $0.0, reason: $0.1) })

            let path = candidate.url.path
            if single.undecodable.isEmpty {
                if let stamp = candidate.stamp {
                    cache.processed[path] = stamp
                    cache.failed.removeValue(forKey: path)
                }
            } else if let stamp = candidate.stamp {
                cache.failed[path] = stamp
                cache.processed.removeValue(forKey: path)
            }
        }

        folderCaches[folder.id] = cache

        if !stoppedForLive {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                scanQueue.async {
                    try? repository.updateSourceFolderScan(id: folder.id, lastScanAt: Date())
                    continuation.resume()
                }
            }
        }

        let summary = ImportSummary(
            importedTrackIDs: importedTrackIDs,
            revivedTrackIDs: revivedTrackIDs,
            duplicateTrackIDs: duplicateTrackIDs,
            undecodable: undecodable
        )
        onImportSummary?(summary)
        let analyzeIDs = summary.importedTrackIDs + summary.revivedTrackIDs
        if let analysisQueue, !analyzeIDs.isEmpty {
            analysisQueue.enqueue(trackIDs: analyzeIDs, priority: .batch)
        }
    }

    /// Off-main prefilter: cheap mtime/size stamps skip unchanged processed and
    /// failed files; only new/changed files are content-hashed, and files whose
    /// hash already exists in the Track Library are skipped without importing.
    private nonisolated static func prepareScan(
        folder: SourceFolder,
        cache: FolderScanCache,
        repository: LibraryRepository
    ) -> PreparedScan {
        let urls = SourceFolderScanner.audioFileURLs(recursivelyUnder: folder.path)
        let tracks = (try? repository.loadTracks(includeUnavailable: true)) ?? []
        // Only present content hashes suppress import; deleted/missing Tracks
        // must revisit the importer so identical content can auto-relink/revive.
        let presentHashes = Set(
            tracks.filter { $0.status == .present }.map(\.contentSHA256)
        )
        let unavailablePaths = Set(
            tracks.filter { $0.status != .present }.map {
                $0.sourcePath.standardizedFileURL.path
            }
        )
        var identity = FileIdentity()
        var updated = cache
        var candidates: [ScanCandidate] = []

        for url in urls {
            let path = url.path
            let stamp = try? FileIdentity.stamp(of: url)
            if let stamp {
                if updated.processed[path] == stamp,
                   !unavailablePaths.contains(url.standardizedFileURL.path) { continue }
                if updated.failed[path] == stamp { continue }
            }
            if let hash = try? identity.sha256(of: url), presentHashes.contains(hash) {
                if let stamp {
                    updated.processed[path] = stamp
                    updated.failed.removeValue(forKey: path)
                }
                continue
            }
            candidates.append(ScanCandidate(url: url, stamp: stamp))
        }
        return PreparedScan(cache: updated, candidates: candidates)
    }
}
