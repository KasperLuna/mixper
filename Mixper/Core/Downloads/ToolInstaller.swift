import CryptoKit
import Darwin
import Foundation

enum ToolInstallError: Error, LocalizedError, Equatable {
    case downloadFailed(tool: String, reason: String)
    case checksumMismatch(tool: String)
    case installFailed(tool: String, reason: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case let .downloadFailed(tool, reason):
            return "Could not download \(tool): \(reason)"
        case let .checksumMismatch(tool):
            return "The downloaded \(tool) failed verification and was not installed."
        case let .installFailed(tool, reason):
            return "Could not install \(tool): \(reason)"
        case .cancelled:
            return "Tool installation was cancelled."
        }
    }
}

struct ToolInstallProgress: Equatable {
    enum Phase: Equatable {
        case downloading
        case installing
    }

    let toolID: String
    let phase: Phase
    let downloadedBytes: Int64
    let totalBytes: Int64?
}

struct ToolInstallResult: Equatable {
    let installedToolIDs: [String]
}

protocol DownloadToolInstalling {
    func install(
        specs: [ToolSpec],
        progress: @escaping (ToolInstallProgress) -> Void
    ) async throws -> ToolInstallResult
}

protocol ToolDownloading {
    func download(
        from url: URL,
        progress: @escaping (_ downloadedBytes: Int64, _ totalBytes: Int64?) -> Void
    ) async throws -> URL
}

protocol ToolDownloadedFileCleaning {
    func removeDownloadedFile(at url: URL)
}

protocol ToolArchiveExtracting {
    func extract(archive: URL, to directory: URL) throws
}

enum ToolPaths {
    static func defaultToolsDirectory() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Mixper", isDirectory: true)
            .appendingPathComponent("Tools", isDirectory: true)
    }
}

struct InstalledToolManifest: Codable, Equatable {
    let versions: [String: String]
    let hashes: [String: String]
    let installedAt: Date

    static func load(from url: URL) -> InstalledToolManifest? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(InstalledToolManifest.self, from: data)
    }

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}

struct ToolInstaller: DownloadToolInstalling {
    private struct StagedSpec {
        let spec: ToolSpec
        let payloads: [(source: URL, fileName: String)]
        let downloadedBytes: Int64
        let totalBytes: Int64?
    }

    private let toolsDirectory: URL
    private let downloader: ToolDownloading
    private let extractor: ToolArchiveExtracting
    private let fileManager: FileManager

    init(
        toolsDirectory: URL,
        downloader: ToolDownloading,
        extractor: ToolArchiveExtracting,
        fileManager: FileManager = .default
    ) {
        self.toolsDirectory = toolsDirectory
        self.downloader = downloader
        self.extractor = extractor
        self.fileManager = fileManager
    }

    func install(
        specs: [ToolSpec],
        progress: @escaping (ToolInstallProgress) -> Void
    ) async throws -> ToolInstallResult {
        do {
            return try await performInstall(specs: specs, progress: progress)
        } catch let error as ToolInstallError {
            throw error
        } catch is CancellationError {
            throw ToolInstallError.cancelled
        } catch {
            throw ToolInstallError.installFailed(
                tool: specs.first?.id ?? "tools",
                reason: error.localizedDescription
            )
        }
    }

    private func performInstall(
        specs: [ToolSpec],
        progress: @escaping (ToolInstallProgress) -> Void
    ) async throws -> ToolInstallResult {
        try Task.checkCancellation()

        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let existing = InstalledToolManifest.load(from: manifestURL)
        let needed = specs.filter { spec in
            guard let existing,
                  existing.versions[spec.id] == spec.version,
                  existing.hashes[spec.id]?.lowercased() == spec.sha256.lowercased() else {
                return true
            }
            return spec.installedFiles.contains { name in
                !fileManager.isExecutableFile(
                    atPath: toolsDirectory.appendingPathComponent(name).path
                )
            }
        }
        guard !needed.isEmpty else {
            return ToolInstallResult(installedToolIDs: [])
        }

        do {
            try fileManager.createDirectory(at: toolsDirectory, withIntermediateDirectories: true)
        } catch {
            throw ToolInstallError.installFailed(
                tool: needed[0].id,
                reason: error.localizedDescription
            )
        }

        let staging = toolsDirectory.appendingPathComponent(
            ".staging-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw ToolInstallError.installFailed(
                tool: needed[0].id,
                reason: error.localizedDescription
            )
        }
        var preserveStaging = false
        defer {
            if !preserveStaging {
                try? fileManager.removeItem(at: staging)
            }
        }

        var staged: [StagedSpec] = []
        for (index, spec) in needed.enumerated() {
            staged.append(
                try await stage(
                    spec: spec,
                    index: index,
                    staging: staging,
                    progress: progress
                )
            )
        }

        try Task.checkCancellation()
        try commit(
            staged: staged,
            existing: existing,
            staging: staging,
            manifestURL: manifestURL,
            progress: progress,
            preserveStaging: &preserveStaging
        )
        return ToolInstallResult(installedToolIDs: needed.map(\.id))
    }

    private func stage(
        spec: ToolSpec,
        index: Int,
        staging: URL,
        progress: @escaping (ToolInstallProgress) -> Void
    ) async throws -> StagedSpec {
        let specDirectory = staging.appendingPathComponent("spec-\(index)", isDirectory: true)
        let downloadDirectory = specDirectory.appendingPathComponent("download", isDirectory: true)
        do {
            try fileManager.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        } catch {
            throw ToolInstallError.installFailed(tool: spec.id, reason: error.localizedDescription)
        }

        var downloadedBytes: Int64 = 0
        var totalBytes: Int64? = Int64(spec.approximateBytes)
        progress(
            ToolInstallProgress(
                toolID: spec.id,
                phase: .downloading,
                downloadedBytes: downloadedBytes,
                totalBytes: totalBytes
            )
        )

        let downloadedURL: URL
        do {
            downloadedURL = try await downloader.download(from: spec.url) { bytes, total in
                downloadedBytes = bytes
                totalBytes = total
                progress(
                    ToolInstallProgress(
                        toolID: spec.id,
                        phase: .downloading,
                        downloadedBytes: bytes,
                        totalBytes: total
                    )
                )
            }
        } catch is CancellationError {
            throw ToolInstallError.cancelled
        } catch {
            if Task.isCancelled {
                throw ToolInstallError.cancelled
            }
            throw ToolInstallError.downloadFailed(tool: spec.id, reason: error.localizedDescription)
        }

        defer {
            (downloader as? ToolDownloadedFileCleaning)?.removeDownloadedFile(at: downloadedURL)
        }
        try Task.checkCancellation()

        let actualHash: String
        do {
            actualHash = try Self.sha256Hex(of: downloadedURL)
        } catch {
            if Task.isCancelled {
                throw ToolInstallError.cancelled
            }
            throw ToolInstallError.installFailed(
                tool: spec.id,
                reason: "Could not read downloaded file: \(error.localizedDescription)"
            )
        }
        try Task.checkCancellation()
        guard actualHash.lowercased() == spec.sha256.lowercased() else {
            throw ToolInstallError.checksumMismatch(tool: spec.id)
        }

        let payloads: [(source: URL, fileName: String)]
        switch spec.archive {
        case .rawExecutable:
            guard spec.installedFiles.count == 1,
                  let fileName = spec.installedFiles.first,
                  Self.isSafeFileName(fileName) else {
                throw ToolInstallError.installFailed(
                    tool: spec.id,
                    reason: "Raw executable must name exactly one installed file."
                )
            }
            let payloadDirectory = specDirectory.appendingPathComponent("payload", isDirectory: true)
            do {
                try fileManager.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
                let destination = payloadDirectory.appendingPathComponent(fileName)
                try fileManager.copyItem(at: downloadedURL, to: destination)
                payloads = [(source: destination, fileName: fileName)]
            } catch {
                throw ToolInstallError.installFailed(tool: spec.id, reason: error.localizedDescription)
            }
        case .zip:
            guard !spec.installedFiles.isEmpty else {
                throw ToolInstallError.installFailed(
                    tool: spec.id,
                    reason: "Archive spec names no installed files."
                )
            }
            for fileName in spec.installedFiles where !Self.isSafeFileName(fileName) {
                throw ToolInstallError.installFailed(
                    tool: spec.id,
                    reason: "Invalid installed file name \(fileName)."
                )
            }
            let extractedDirectory = specDirectory.appendingPathComponent("extracted", isDirectory: true)
            do {
                try fileManager.createDirectory(at: extractedDirectory, withIntermediateDirectories: true)
                try extractor.extract(archive: downloadedURL, to: extractedDirectory)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    throw ToolInstallError.cancelled
                }
                throw ToolInstallError.installFailed(tool: spec.id, reason: error.localizedDescription)
            }
            var resolved: [(source: URL, fileName: String)] = []
            for fileName in spec.installedFiles {
                let source = extractedDirectory.appendingPathComponent(fileName)
                var isDirectory: ObjCBool = false
                guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue else {
                    throw ToolInstallError.installFailed(
                        tool: spec.id,
                        reason: "Archive did not contain \(fileName)."
                    )
                }
                resolved.append((source: source, fileName: fileName))
            }
            payloads = resolved
        }

        try Task.checkCancellation()
        return StagedSpec(
            spec: spec,
            payloads: payloads,
            downloadedBytes: downloadedBytes,
            totalBytes: totalBytes
        )
    }

    private func commit(
        staged: [StagedSpec],
        existing: InstalledToolManifest?,
        staging: URL,
        manifestURL: URL,
        progress: @escaping (ToolInstallProgress) -> Void,
        preserveStaging: inout Bool
    ) throws {
        try Task.checkCancellation()
        let backupDirectory = staging.appendingPathComponent("backup", isDirectory: true)
        var backups: [(backup: URL, destination: URL)] = []
        var placed: [URL] = []

        func rollback() -> Error? {
            var firstError: Error?
            for destination in placed {
                if fileManager.fileExists(atPath: destination.path) {
                    do {
                        try fileManager.removeItem(at: destination)
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
            }
            placed.removeAll()
            for entry in backups.reversed() {
                if fileManager.fileExists(atPath: entry.destination.path) {
                    do {
                        try fileManager.removeItem(at: entry.destination)
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
                do {
                    try fileManager.moveItem(at: entry.backup, to: entry.destination)
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
            backups.removeAll()
            return firstError
        }

        do {
            try fileManager.createDirectory(at: backupDirectory, withIntermediateDirectories: true)

            for stagedSpec in staged {
                for payload in stagedSpec.payloads {
                    try Task.checkCancellation()
                    let destination = toolsDirectory.appendingPathComponent(payload.fileName)
                    var isDirectory: ObjCBool = false
                    if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
                        guard !isDirectory.boolValue else {
                            throw ToolInstallError.installFailed(
                                tool: stagedSpec.spec.id,
                                reason: "\(payload.fileName) is a directory."
                            )
                        }
                        let backup = backupDirectory.appendingPathComponent(
                            "\(UUID().uuidString)-\(payload.fileName)"
                        )
                        try fileManager.moveItem(at: destination, to: backup)
                        backups.append((backup, destination))
                    }
                }
            }

            for stagedSpec in staged {
                try Task.checkCancellation()
                progress(
                    ToolInstallProgress(
                        toolID: stagedSpec.spec.id,
                        phase: .installing,
                        downloadedBytes: stagedSpec.downloadedBytes,
                        totalBytes: stagedSpec.totalBytes
                    )
                )
                for payload in stagedSpec.payloads {
                    try Task.checkCancellation()
                    let destination = toolsDirectory.appendingPathComponent(payload.fileName)
                    try fileManager.moveItem(at: payload.source, to: destination)
                    placed.append(destination)
                    guard chmod(destination.path, 0o755) == 0 else {
                        throw ToolInstallError.installFailed(
                            tool: stagedSpec.spec.id,
                            reason: String(cString: strerror(errno))
                        )
                    }
                }
            }
            try Task.checkCancellation()

            var versions = existing?.versions ?? [:]
            var hashes = existing?.hashes ?? [:]
            for stagedSpec in staged {
                versions[stagedSpec.spec.id] = stagedSpec.spec.version
                hashes[stagedSpec.spec.id] = stagedSpec.spec.sha256
            }
            try Task.checkCancellation()
            try InstalledToolManifest(
                versions: versions,
                hashes: hashes,
                installedAt: Date()
            ).write(to: manifestURL)
        } catch {
            if let rollbackError = rollback() {
                preserveStaging = true
                let originalTool: String?
                if case let .installFailed(tool, _)? = error as? ToolInstallError {
                    originalTool = tool
                } else {
                    originalTool = nil
                }
                let tool = originalTool ?? staged.last?.spec.id ?? "tools"
                throw ToolInstallError.installFailed(
                    tool: tool,
                    reason: "Could not restore previous files after failed install: \(rollbackError.localizedDescription). Staged files were kept at \(staging.path)."
                )
            }
            if error is CancellationError {
                throw CancellationError()
            }
            if let installError = error as? ToolInstallError {
                throw installError
            }
            throw ToolInstallError.installFailed(
                tool: staged.last?.spec.id ?? "tools",
                reason: error.localizedDescription
            )
        }
    }

    private static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.contains("/")
            && !name.contains("\\")
            && name == (name as NSString).lastPathComponent
    }
}

struct URLSessionToolDownloader: ToolDownloading, ToolDownloadedFileCleaning {
    private let configuration: URLSessionConfiguration

    init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }

    func removeDownloadedFile(at url: URL) {
        let fileManager = FileManager.default
        let tempDirectory = fileManager.temporaryDirectory.standardizedFileURL
        let standardized = url.standardizedFileURL
        guard standardized.deletingLastPathComponent().path == tempDirectory.path,
              standardized.lastPathComponent.hasPrefix("mixper-tool-") else {
            return
        }
        try? fileManager.removeItem(at: standardized)
    }

    func download(
        from url: URL,
        progress: @escaping (_ downloadedBytes: Int64, _ totalBytes: Int64?) -> Void
    ) async throws -> URL {
        let delegate = ToolDownloadDelegate(progress: progress)
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                delegate.start(session: session, url: url, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }
}

private struct ToolDownloadHTTPStatusError: Error, LocalizedError {
    let statusCode: Int

    var errorDescription: String? {
        "Download failed with HTTP status \(statusCode)."
    }
}

private final class ToolDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let lock = NSLock()
    private let progress: (Int64, Int64?) -> Void
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, Error>?
    private var downloadedFile: URL?
    private var responseError: Error?
    private var isCancelled = false
    private var isFinished = false

    init(progress: @escaping (Int64, Int64?) -> Void) {
        self.progress = progress
    }

    func start(
        session: URLSession,
        url: URL,
        continuation: CheckedContinuation<URL, Error>
    ) {
        lock.lock()
        self.session = session
        if isCancelled {
            isFinished = true
            lock.unlock()
            session.invalidateAndCancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        let task = session.downloadTask(with: url)
        self.task = task
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        progress(
            totalBytesWritten,
            totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let httpResponse = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            lock.lock()
            responseError = ToolDownloadHTTPStatusError(statusCode: httpResponse.statusCode)
            lock.unlock()
            return
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("mixper-tool-\(UUID().uuidString)")
        do {
            try FileManager.default.copyItem(at: location, to: destination)
            lock.lock()
            downloadedFile = destination
            lock.unlock()
        } catch {
            lock.lock()
            downloadedFile = nil
            lock.unlock()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.lock()
        guard !isFinished, let continuation else {
            lock.unlock()
            return
        }
        isFinished = true
        self.continuation = nil
        let cancellationRequested = isCancelled
        let file = downloadedFile
        let statusError = responseError
        let sessionToInvalidate = session
        self.session = nil
        self.task = nil
        downloadedFile = nil
        responseError = nil
        lock.unlock()

        sessionToInvalidate.finishTasksAndInvalidate()

        if cancellationRequested {
            if let file { try? FileManager.default.removeItem(at: file) }
            continuation.resume(throwing: CancellationError())
        } else if let error {
            if let file { try? FileManager.default.removeItem(at: file) }
            if (error as? URLError)?.code == .cancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: error)
            }
        } else if let statusError {
            if let file { try? FileManager.default.removeItem(at: file) }
            continuation.resume(throwing: statusError)
        } else if let file {
            continuation.resume(returning: file)
        } else {
            continuation.resume(throwing: URLError(.cannotWriteToFile))
        }
    }
}

struct DittoToolArchiveExtractor: ToolArchiveExtracting {
    init() {}

    func extract(archive: URL, to directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe
        do {
            try process.run()
        } catch {
            throw ToolArchiveExtractionError(
                reason: "Could not start unarchiver: \(error.localizedDescription)"
            )
        }
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data: errorData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let reason = message.isEmpty
                ? "Unarchiver exited with status \(process.terminationStatus)"
                : message
            throw ToolArchiveExtractionError(reason: reason)
        }
    }
}

private struct ToolArchiveExtractionError: Error, LocalizedError {
    let reason: String

    var errorDescription: String? { reason }
}
