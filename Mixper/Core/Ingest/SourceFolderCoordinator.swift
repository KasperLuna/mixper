import Foundation

enum SourceFolderCoordinatorError: Error, LocalizedError, Equatable {
    case notADirectory(URL)
    case removalFailed(String)

    var errorDescription: String? {
        switch self {
        case let .notADirectory(url):
            return "Not a folder: \(url.path)"
        case let .removalFailed(reason):
            return reason
        }
    }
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
        label: "Mixper.SourceFolderCoordinator.scan",
        qos: .utility
    )
    private let timerQueue = DispatchQueue(
        label: "Mixper.SourceFolderCoordinator.timer",
        qos: .utility
    )
    private var timer: DispatchSourceTimer?
    private var started = false
    private var folderCaches: [UUID: FolderScanCache] = [:]
    private var scanChains: [UUID: Task<Void, Never>] = [:]
    private var scanTokens: [UUID: UUID] = [:]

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
        await enqueueScan(folderID: folder.id, retryFailed: true).value
    }

    /// Explicit user-initiated path (download completion): may revive a
    /// deleted Track matching the file's content hash. Runs on the same serial
    /// queue as scans so imports cannot race.
    func importExplicitly(_ url: URL, folder: SourceFolder) async -> ImportReport {
        let importer = self.importer
        return await withCheckedContinuation { continuation in
            scanQueue.async {
                continuation.resume(
                    returning: importer.importBatch(
                        at: [url],
                        mode: folder.mode,
                        allowDeletedRevival: true
                    )
                )
            }
        }
    }

    /// Removes the Source Folder and soft-deletes Tracks that originate under
    /// it (excluding Tracks still covered by another configured folder). Audio
    /// files are retained for Restore; Playlist entries become Tombstones.
    @discardableResult
    func removeFolder(id: UUID) throws -> [UUID] {
        guard let folder = try repository.loadSourceFolder(id: id) else { return [] }
        let allFolders = try repository.loadSourceFolders()
        let remainingFolders = allFolders.filter { $0.id != id }
        let allTracks = try repository.loadTracks(includeUnavailable: true)
        let candidates = allTracks.filter { track in
            guard track.status != .deleted else { return false }
            guard Self.isPath(track.sourcePath.path, inside: folder.path) else { return false }
            return !remainingFolders.contains {
                Self.isPath(track.sourcePath.path, inside: $0.path)
            }
        }
        var removedIDs: [UUID] = []
        var failures: [String] = []
        for track in candidates {
            do {
                try repository.markTrackDeleted(id: track.id)
                removedIDs.append(track.id)
            } catch {
                let title = track.title.isEmpty
                    ? track.sourcePath.lastPathComponent
                    : track.title
                failures.append("\(title): \(error.localizedDescription)")
            }
        }
        try repository.removeSourceFolder(id: id)
        folderCaches.removeValue(forKey: id)
        if !failures.isEmpty {
            throw SourceFolderCoordinatorError.removalFailed(
                failures.joined(separator: "; ")
            )
        }
        return removedIDs
    }

    private nonisolated static func isPath(_ candidate: String, inside folder: URL) -> Bool {
        let standardizedCandidate = URL(fileURLWithPath: candidate).standardizedFileURL.path
        let standardizedFolder = folder.standardizedFileURL.path
        let prefix = standardizedFolder.hasSuffix("/")
            ? standardizedFolder
            : standardizedFolder + "/"
        return standardizedCandidate.hasPrefix(prefix)
    }

    /// Manual rescan: retries remembered failures and picks up new/changed files.
    func scanNow(id: UUID) async {
        guard (try? repository.loadSourceFolder(id: id)) != nil else { return }
        await enqueueScan(folderID: id, retryFailed: true).value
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
            await enqueueScan(folderID: folder.id, retryFailed: retryFailed).value
        }
    }

    /// Serializes all scans for one Source Folder. A download-triggered manual
    /// scan and the periodic ticker therefore never prefilter the same new file
    /// concurrently and import/analyze it twice.
    private func enqueueScan(folderID: UUID, retryFailed: Bool) -> Task<Void, Never> {
        let previous = scanChains[folderID]
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self,
                  let folder = try? self.repository.loadSourceFolder(id: folderID) else {
                return
            }
            await self.scan(folder, retryFailed: retryFailed)
        }
        scanChains[folderID] = task
        scanTokens[folderID] = token
        Task { @MainActor [weak self] in
            _ = await task.value
            guard let self, self.scanTokens[folderID] == token else { return }
            self.scanTokens.removeValue(forKey: folderID)
            self.scanChains.removeValue(forKey: folderID)
        }
        return task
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
                        returning: importer.importBatch(
                            at: [candidate.url],
                            mode: folder.mode,
                            allowDeletedRevival: false
                        )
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
        if retryFailed || !prepared.candidates.isEmpty {
            onImportSummary?(summary)
        }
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
        // Present content is already imported. Explicitly deleted content must
        // stay deleted even though its source file remains in a watched folder;
        // only missing Tracks may revisit the importer for automatic revival.
        let suppressedHashes = Set(
            tracks.filter { $0.status == .present || $0.status == .deleted }
                .map(\.contentSHA256)
        )
        let unavailablePaths = Set(
            tracks.filter { $0.status == .missing }.map {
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
            if let hash = try? identity.sha256(of: url), suppressedHashes.contains(hash) {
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
