import CryptoKit
import XCTest
@testable import Mixper

final class ToolInstallerTests: XCTestCase {
    private final class FakeDownloader: ToolDownloading {
        var sources: [URL: URL] = [:]
        var progressUpdates: [(downloadedBytes: Int64, totalBytes: Int64?)] = []
        var errorToThrow: Error?
        var callCount = 0

        func download(
            from url: URL,
            progress: @escaping (_ downloadedBytes: Int64, _ totalBytes: Int64?) -> Void
        ) async throws -> URL {
            callCount += 1
            if let errorToThrow { throw errorToThrow }
            guard let source = sources[url] else {
                throw NSError(domain: "FakeDownloader", code: 1)
            }
            for update in progressUpdates {
                progress(update.downloadedBytes, update.totalBytes)
            }
            return source
        }
    }

    private final class CleaningFakeDownloader: ToolDownloading, ToolDownloadedFileCleaning {
        var sources: [URL: URL] = [:]
        var cleaned: [URL] = []

        func download(
            from url: URL,
            progress: @escaping (_ downloadedBytes: Int64, _ totalBytes: Int64?) -> Void
        ) async throws -> URL {
            guard let source = sources[url] else {
                throw NSError(domain: "CleaningFakeDownloader", code: 1)
            }
            return source
        }

        func removeDownloadedFile(at url: URL) {
            cleaned.append(url)
        }
    }

    private final class FakeExtractor: ToolArchiveExtracting {
        var files: [String: URL] = [:]
        var errorToThrow: Error?
        var onExtract: (() -> Void)?
        var errorAfterExtract: Error?
        var callCount = 0

        func extract(archive: URL, to directory: URL) throws {
            callCount += 1
            if let errorToThrow { throw errorToThrow }
            for (name, source) in files {
                try FileManager.default.copyItem(
                    at: source,
                    to: directory.appendingPathComponent(name)
                )
            }
            onExtract?()
            if let errorAfterExtract { throw errorAfterExtract }
        }
    }

    private final class CancellingFileManager: FileManager {
        var cancelAfterPlacementOf: String?
        private(set) var hasCancelled = false

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            try super.moveItem(at: srcURL, to: dstURL)
            guard !hasCancelled,
                  !srcURL.path.contains("/backup/"),
                  let cancelAfterPlacementOf,
                  dstURL.lastPathComponent == cancelAfterPlacementOf else {
                return
            }
            hasCancelled = true
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }

    private final class StubURLProtocol: URLProtocol {
        static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?

        override class func canInit(with request: URLRequest) -> Bool {
            true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let handler = Self.handler, request.url != nil else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let (response, data) = handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private final class FaultInjectingFileManager: FileManager {
        var failPlacementDestination: String?
        var failRestoreDestination: String?
        var injectedError = NSError(
            domain: "FaultInjectingFileManager",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "injected move failure"]
        )
        private(set) var hasFailedPlacement = false

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            let isBackupSource = srcURL.path.contains("/backup/")
            if !isBackupSource,
               let failPlacementDestination,
               dstURL.lastPathComponent == failPlacementDestination,
               !hasFailedPlacement {
                hasFailedPlacement = true
                throw injectedError
            }
            if isBackupSource,
               let failRestoreDestination,
               dstURL.lastPathComponent == failRestoreDestination {
                throw injectedError
            }
            try super.moveItem(at: srcURL, to: dstURL)
        }
    }

    private func makeTempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixperToolInstaller-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeFixture(in root: URL, named name: String, contents: String) throws -> URL {
        let fixtures = root.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
        let url = fixtures.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeSpec(
        id: String,
        version: String,
        url: URL,
        sha256: String,
        archive: ToolSpec.Archive,
        installedFiles: [String],
        approximateBytes: Int = 128
    ) -> ToolSpec {
        ToolSpec(
            id: id,
            version: version,
            url: url,
            sha256: sha256,
            archive: archive,
            installedFiles: installedFiles,
            approximateBytes: approximateBytes
        )
    }

    private func seedInstall(
        toolsDirectory: URL,
        binaries: [String: Data],
        manifest: InstalledToolManifest
    ) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: toolsDirectory, withIntermediateDirectories: true)
        for (name, data) in binaries {
            let url = toolsDirectory.appendingPathComponent(name)
            try data.write(to: url)
            try fileManager.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: url.path
            )
        }
        try manifest.write(to: toolsDirectory.appendingPathComponent("manifest.json"))
    }

    private func installError(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> Void
    ) async -> ToolInstallError? {
        do {
            try await operation()
            XCTFail("Expected install to throw", file: file, line: line)
            return nil
        } catch let error as ToolInstallError {
            return error
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
            return nil
        }
    }

    private func stagingDirectories(in toolsDirectory: URL) -> [String] {
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: toolsDirectory.path) else {
            return []
        }
        return contents.filter { $0.hasPrefix(".staging-") }
    }

    func testInstallFreshRawAndZipStagesVerifiesAndWritesManifest() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp")!
        let zipURL = URL(string: "https://example.test/ffmpeg.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-source", contents: "yt-dlp binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg.zip", contents: "ffmpeg archive bytes")
        let ffmpegFixture = try makeFixture(in: root, named: "ffmpeg-fixture", contents: "ffmpeg binary")
        let ffprobeFixture = try makeFixture(in: root, named: "ffprobe-fixture", contents: "ffprobe binary")

        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2026.12.12",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "9.1",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )

        let downloader = FakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": ffmpegFixture, "ffprobe": ffprobeFixture]
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor
        )

        let result = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })

        XCTAssertEqual(result, ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"]))
        XCTAssertEqual(downloader.callCount, 2)
        XCTAssertEqual(extractor.callCount, 1)

        let fileManager = FileManager.default
        for name in ["yt-dlp", "ffmpeg", "ffprobe"] {
            let url = toolsDirectory.appendingPathComponent(name)
            XCTAssertTrue(fileManager.fileExists(atPath: url.path), "\(name) missing")
            XCTAssertTrue(fileManager.isExecutableFile(atPath: url.path), "\(name) not executable")
        }
        XCTAssertEqual(
            try Data(contentsOf: toolsDirectory.appendingPathComponent("yt-dlp")),
            Data("yt-dlp binary".utf8)
        )
        XCTAssertEqual(
            try Data(contentsOf: toolsDirectory.appendingPathComponent("ffmpeg")),
            Data("ffmpeg binary".utf8)
        )
        XCTAssertEqual(
            try Data(contentsOf: toolsDirectory.appendingPathComponent("ffprobe")),
            Data("ffprobe binary".utf8)
        )

        let manifestData = try Data(contentsOf: toolsDirectory.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(InstalledToolManifest.self, from: manifestData)
        XCTAssertEqual(manifest.versions, ["yt-dlp": "2026.12.12", "ffmpeg": "9.1"])
        XCTAssertEqual(manifest.hashes, ["yt-dlp": rawSpec.sha256, "ffmpeg": zipSpec.sha256])
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
    }

    func testInstallRejectsChecksumMismatchWithoutTouchingDisk() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let url = URL(string: "https://example.test/yt-dlp")!
        let source = try makeFixture(in: root, named: "yt-dlp-source", contents: "tampered bytes")
        let spec = makeSpec(
            id: "yt-dlp",
            version: "2026.12.12",
            url: url,
            sha256: String(repeating: "0", count: 64),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [url: source]
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: FakeExtractor()
        )

        let error = await installError {
            _ = try await installer.install(specs: [spec], progress: { _ in })
        }
        XCTAssertEqual(error, .checksumMismatch(tool: "yt-dlp"))

        let fileManager = FileManager.default
        XCTAssertFalse(fileManager.fileExists(atPath: toolsDirectory.appendingPathComponent("yt-dlp").path))
        XCTAssertFalse(fileManager.fileExists(atPath: toolsDirectory.appendingPathComponent("manifest.json").path))
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
        if fileManager.fileExists(atPath: toolsDirectory.path) {
            let contents = try fileManager.contentsOfDirectory(atPath: toolsDirectory.path)
            XCTAssertEqual(contents, [])
        }
    }

    func testUpdateSkipsUnchangedComponents() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp")!
        let zipURL = URL(string: "https://example.test/ffmpeg.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-source", contents: "yt-dlp binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg.zip", contents: "ffmpeg archive bytes")
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2026.12.12",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "9.1",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )
        try seedInstall(
            toolsDirectory: toolsDirectory,
            binaries: [
                "yt-dlp": Data("installed yt-dlp".utf8),
                "ffmpeg": Data("installed ffmpeg".utf8),
                "ffprobe": Data("installed ffprobe".utf8)
            ],
            manifest: InstalledToolManifest(
                versions: ["yt-dlp": rawSpec.version, "ffmpeg": zipSpec.version],
                hashes: ["yt-dlp": rawSpec.sha256, "ffmpeg": zipSpec.sha256],
                installedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)
        let downloader = FakeDownloader()
        let extractor = FakeExtractor()
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor
        )

        let result = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })

        XCTAssertEqual(result, ToolInstallResult(installedToolIDs: []))
        XCTAssertEqual(downloader.callCount, 0)
        XCTAssertEqual(extractor.callCount, 0)
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
        XCTAssertEqual(
            try Data(contentsOf: toolsDirectory.appendingPathComponent("yt-dlp")),
            Data("installed yt-dlp".utf8)
        )
    }

    func testFailedUpdatePreservesPreviousInstallAndStagingCleanup() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp-v2")!
        let zipURL = URL(string: "https://example.test/ffmpeg-v2.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-v2-source", contents: "yt-dlp v2 binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg-v2.zip", contents: "ffmpeg v2 archive")
        let oldFiles = [
            "yt-dlp": Data("old yt-dlp".utf8),
            "ffmpeg": Data("old ffmpeg".utf8),
            "ffprobe": Data("old ffprobe".utf8)
        ]
        try seedInstall(
            toolsDirectory: toolsDirectory,
            binaries: oldFiles,
            manifest: InstalledToolManifest(
                versions: ["yt-dlp": "1.0", "ffmpeg": "1.0"],
                hashes: [
                    "yt-dlp": String(repeating: "a", count: 64),
                    "ffmpeg": String(repeating: "b", count: 64)
                ],
                installedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)

        let newRawSpec = makeSpec(
            id: "yt-dlp",
            version: "2.0",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let newZipSpec = makeSpec(
            id: "ffmpeg",
            version: "2.0",
            url: zipURL,
            sha256: String(repeating: "f", count: 64),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": rawSource, "ffprobe": rawSource]
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor
        )

        let error = await installError {
            _ = try await installer.install(specs: [newRawSpec, newZipSpec], progress: { _ in })
        }
        XCTAssertEqual(error, .checksumMismatch(tool: "ffmpeg"))

        let fileManager = FileManager.default
        for (name, data) in oldFiles {
            let url = toolsDirectory.appendingPathComponent(name)
            XCTAssertEqual(try Data(contentsOf: url), data)
            XCTAssertTrue(fileManager.isExecutableFile(atPath: url.path))
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
        let contents = try fileManager.contentsOfDirectory(atPath: toolsDirectory.path)
        XCTAssertEqual(Set(contents), Set(["yt-dlp", "ffmpeg", "ffprobe", "manifest.json"]))
    }

    func testCancelledInstallThrowsCancelledAndCleansStaging() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp-v2")!
        let zipURL = URL(string: "https://example.test/ffmpeg-v2.zip")!
        let oldFiles = [
            "yt-dlp": Data("old yt-dlp".utf8),
            "ffmpeg": Data("old ffmpeg".utf8),
            "ffprobe": Data("old ffprobe".utf8)
        ]
        try seedInstall(
            toolsDirectory: toolsDirectory,
            binaries: oldFiles,
            manifest: InstalledToolManifest(
                versions: ["yt-dlp": "1.0", "ffmpeg": "1.0"],
                hashes: [
                    "yt-dlp": String(repeating: "a", count: 64),
                    "ffmpeg": String(repeating: "b", count: 64)
                ],
                installedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2.0",
            url: rawURL,
            sha256: String(repeating: "c", count: 64),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "2.0",
            url: zipURL,
            sha256: String(repeating: "d", count: 64),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )
        let downloader = FakeDownloader()
        downloader.errorToThrow = CancellationError()
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: FakeExtractor()
        )

        let error = await installError {
            _ = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })
        }
        XCTAssertEqual(error, .cancelled)
        XCTAssertEqual(downloader.callCount, 1)

        let fileManager = FileManager.default
        for (name, data) in oldFiles {
            XCTAssertEqual(try Data(contentsOf: toolsDirectory.appendingPathComponent(name)), data)
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
        let contents = try fileManager.contentsOfDirectory(atPath: toolsDirectory.path)
        XCTAssertEqual(Set(contents), Set(["yt-dlp", "ffmpeg", "ffprobe", "manifest.json"]))
    }

    func testInstallReportsDownloadAndInstallingProgress() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp")!
        let zipURL = URL(string: "https://example.test/ffmpeg.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-source", contents: "yt-dlp binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg.zip", contents: "ffmpeg archive bytes")
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2026.12.12",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "9.1",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        downloader.progressUpdates = [
            (downloadedBytes: 50, totalBytes: 100),
            (downloadedBytes: 100, totalBytes: 100)
        ]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": rawSource]
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor
        )

        var events: [ToolInstallProgress] = []
        _ = try await installer.install(specs: [rawSpec, zipSpec]) { events.append($0) }

        let downloadingIDs = Set(events.filter { $0.phase == .downloading }.map(\.toolID))
        let installingIDs = Set(events.filter { $0.phase == .installing }.map(\.toolID))
        XCTAssertEqual(downloadingIDs, Set(["yt-dlp", "ffmpeg"]))
        XCTAssertEqual(installingIDs, Set(["yt-dlp", "ffmpeg"]))
        XCTAssertTrue(events.contains {
            $0.toolID == "yt-dlp"
                && $0.phase == .downloading
                && $0.downloadedBytes == 50
                && $0.totalBytes == 100
        })
        XCTAssertTrue(events.contains {
            $0.toolID == "ffmpeg" && $0.phase == .installing
        })
    }

    func testInstallSurfacesUnwritableToolsDirectory() async throws {
        let root = try makeTempRoot()
        let toolsPath = root.appendingPathComponent("Tools", isDirectory: true)
        try Data("not a directory".utf8).write(to: toolsPath)
        let url = URL(string: "https://example.test/yt-dlp")!
        let source = try makeFixture(in: root, named: "yt-dlp-source", contents: "yt-dlp binary")
        let spec = makeSpec(
            id: "yt-dlp",
            version: "2026.12.12",
            url: url,
            sha256: try sha256Hex(of: source),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [url: source]
        let installer = ToolInstaller(
            toolsDirectory: toolsPath,
            downloader: downloader,
            extractor: FakeExtractor()
        )

        let error = await installError {
            _ = try await installer.install(specs: [spec], progress: { _ in })
        }
        guard let error, case let .installFailed(tool, reason) = error else {
            XCTFail("Expected installFailed, got \(String(describing: error))")
            return
        }
        XCTAssertEqual(tool, "yt-dlp")
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(downloader.callCount, 0)
        XCTAssertEqual(try Data(contentsOf: toolsPath), Data("not a directory".utf8))
    }

    func testCancellationDuringStagingPreventsCommit() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp-v2")!
        let zipURL = URL(string: "https://example.test/ffmpeg-v2.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-v2-source", contents: "yt-dlp v2 binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg-v2.zip", contents: "ffmpeg v2 archive")
        let oldFiles = [
            "yt-dlp": Data("old yt-dlp".utf8),
            "ffmpeg": Data("old ffmpeg".utf8),
            "ffprobe": Data("old ffprobe".utf8)
        ]
        try seedInstall(
            toolsDirectory: toolsDirectory,
            binaries: oldFiles,
            manifest: InstalledToolManifest(
                versions: ["yt-dlp": "1.0", "ffmpeg": "1.0"],
                hashes: [
                    "yt-dlp": String(repeating: "a", count: 64),
                    "ffmpeg": String(repeating: "b", count: 64)
                ],
                installedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2.0",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "2.0",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": rawSource, "ffprobe": rawSource]
        extractor.onExtract = {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor
        )

        let error = await installError {
            _ = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })
        }
        XCTAssertEqual(error, .cancelled)
        XCTAssertEqual(extractor.callCount, 1)

        let fileManager = FileManager.default
        for (name, data) in oldFiles {
            XCTAssertEqual(try Data(contentsOf: toolsDirectory.appendingPathComponent(name)), data)
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
        let contents = try fileManager.contentsOfDirectory(atPath: toolsDirectory.path)
        XCTAssertEqual(Set(contents), Set(["yt-dlp", "ffmpeg", "ffprobe", "manifest.json"]))
    }

    func testExtractorErrorWhileCancelledMapsToCancelled() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let zipURL = URL(string: "https://example.test/ffmpeg.zip")!
        let zipSource = try makeFixture(in: root, named: "ffmpeg.zip", contents: "ffmpeg archive bytes")
        let spec = makeSpec(
            id: "ffmpeg",
            version: "9.1",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.onExtract = {
            withUnsafeCurrentTask { $0?.cancel() }
        }
        extractor.errorAfterExtract = NSError(
            domain: "FakeExtractor",
            code: 7,
            userInfo: [NSLocalizedDescriptionKey: "extraction failed"]
        )
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor
        )

        let error = await installError {
            _ = try await installer.install(specs: [spec], progress: { _ in })
        }
        XCTAssertEqual(error, .cancelled)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: toolsDirectory.appendingPathComponent("ffmpeg").path
            )
        )
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
    }

    func testCommitFailureRollsBackPreviousInstallAndCleansStaging() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp-v2")!
        let zipURL = URL(string: "https://example.test/ffmpeg-v2.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-v2-source", contents: "yt-dlp v2 binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg-v2.zip", contents: "ffmpeg v2 archive")
        let ffmpegFixture = try makeFixture(in: root, named: "ffmpeg-v2-fixture", contents: "ffmpeg v2 binary")
        let ffprobeFixture = try makeFixture(in: root, named: "ffprobe-v2-fixture", contents: "ffprobe v2 binary")
        let oldFiles = [
            "yt-dlp": Data("old yt-dlp".utf8),
            "ffmpeg": Data("old ffmpeg".utf8),
            "ffprobe": Data("old ffprobe".utf8)
        ]
        try seedInstall(
            toolsDirectory: toolsDirectory,
            binaries: oldFiles,
            manifest: InstalledToolManifest(
                versions: ["yt-dlp": "1.0", "ffmpeg": "1.0"],
                hashes: [
                    "yt-dlp": String(repeating: "a", count: 64),
                    "ffmpeg": String(repeating: "b", count: 64)
                ],
                installedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2.0",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "2.0",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": ffmpegFixture, "ffprobe": ffprobeFixture]
        let fileManager = FaultInjectingFileManager()
        fileManager.failPlacementDestination = "ffmpeg"
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor,
            fileManager: fileManager
        )

        let error = await installError {
            _ = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })
        }
        guard let error, case let .installFailed(tool, reason) = error else {
            XCTFail("Expected installFailed, got \(String(describing: error))")
            return
        }
        XCTAssertEqual(tool, "ffmpeg")
        XCTAssertEqual(reason, "injected move failure")
        XCTAssertTrue(fileManager.hasFailedPlacement)

        let defaultFileManager = FileManager.default
        for (name, data) in oldFiles {
            let url = toolsDirectory.appendingPathComponent(name)
            XCTAssertEqual(try Data(contentsOf: url), data)
            XCTAssertTrue(defaultFileManager.isExecutableFile(atPath: url.path))
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
        let contents = try defaultFileManager.contentsOfDirectory(atPath: toolsDirectory.path)
        XCTAssertEqual(Set(contents), Set(["yt-dlp", "ffmpeg", "ffprobe", "manifest.json"]))
    }

    func testRollbackRestoreFailureReportsErrorAndPreservesStaging() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp-v2")!
        let zipURL = URL(string: "https://example.test/ffmpeg-v2.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-v2-source", contents: "yt-dlp v2 binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg-v2.zip", contents: "ffmpeg v2 archive")
        let ffmpegFixture = try makeFixture(in: root, named: "ffmpeg-v2-fixture", contents: "ffmpeg v2 binary")
        let ffprobeFixture = try makeFixture(in: root, named: "ffprobe-v2-fixture", contents: "ffprobe v2 binary")
        let oldFiles = [
            "yt-dlp": Data("old yt-dlp".utf8),
            "ffmpeg": Data("old ffmpeg".utf8),
            "ffprobe": Data("old ffprobe".utf8)
        ]
        try seedInstall(
            toolsDirectory: toolsDirectory,
            binaries: oldFiles,
            manifest: InstalledToolManifest(
                versions: ["yt-dlp": "1.0", "ffmpeg": "1.0"],
                hashes: [
                    "yt-dlp": String(repeating: "a", count: 64),
                    "ffmpeg": String(repeating: "b", count: 64)
                ],
                installedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2.0",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "2.0",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": ffmpegFixture, "ffprobe": ffprobeFixture]
        let fileManager = FaultInjectingFileManager()
        fileManager.failPlacementDestination = "ffmpeg"
        fileManager.failRestoreDestination = "ffmpeg"
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor,
            fileManager: fileManager
        )

        let error = await installError {
            _ = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })
        }
        guard let error, case let .installFailed(tool, reason) = error else {
            XCTFail("Expected installFailed, got \(String(describing: error))")
            return
        }
        XCTAssertEqual(tool, "ffmpeg")
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("restor"))
        let stagings = stagingDirectories(in: toolsDirectory)
        XCTAssertEqual(stagings.count, 1)
        if let staging = stagings.first {
            XCTAssertTrue(reason.contains(staging))
        }

        let defaultFileManager = FileManager.default
        for name in ["yt-dlp", "ffprobe"] {
            let url = toolsDirectory.appendingPathComponent(name)
            XCTAssertEqual(try Data(contentsOf: url), oldFiles[name])
            XCTAssertTrue(defaultFileManager.isExecutableFile(atPath: url.path))
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
    }

    func testInstallerCleansDownloadedFilesWhenSupported() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp")!
        let zipURL = URL(string: "https://example.test/ffmpeg.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-source", contents: "yt-dlp binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg.zip", contents: "ffmpeg archive bytes")
        let ffmpegFixture = try makeFixture(in: root, named: "ffmpeg-fixture", contents: "ffmpeg binary")
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2026.12.12",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "9.1",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg"]
        )
        let downloader = CleaningFakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": ffmpegFixture]
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor
        )

        let result = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })

        XCTAssertEqual(result, ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"]))
        XCTAssertEqual(downloader.cleaned, [rawSource, zipSource])
    }

    func testCancellationDuringCommitRollsBackAndDoesNotWriteManifest() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let rawURL = URL(string: "https://example.test/yt-dlp-v2")!
        let zipURL = URL(string: "https://example.test/ffmpeg-v2.zip")!
        let rawSource = try makeFixture(in: root, named: "yt-dlp-v2-source", contents: "yt-dlp v2 binary")
        let zipSource = try makeFixture(in: root, named: "ffmpeg-v2.zip", contents: "ffmpeg v2 archive")
        let oldFiles = [
            "yt-dlp": Data("old yt-dlp".utf8),
            "ffmpeg": Data("old ffmpeg".utf8),
            "ffprobe": Data("old ffprobe".utf8)
        ]
        try seedInstall(
            toolsDirectory: toolsDirectory,
            binaries: oldFiles,
            manifest: InstalledToolManifest(
                versions: ["yt-dlp": "1.0", "ffmpeg": "1.0"],
                hashes: [
                    "yt-dlp": String(repeating: "a", count: 64),
                    "ffmpeg": String(repeating: "b", count: 64)
                ],
                installedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        )
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        let manifestBefore = try Data(contentsOf: manifestURL)
        let rawSpec = makeSpec(
            id: "yt-dlp",
            version: "2.0",
            url: rawURL,
            sha256: try sha256Hex(of: rawSource),
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let zipSpec = makeSpec(
            id: "ffmpeg",
            version: "2.0",
            url: zipURL,
            sha256: try sha256Hex(of: zipSource),
            archive: .zip,
            installedFiles: ["ffmpeg", "ffprobe"]
        )
        let downloader = FakeDownloader()
        downloader.sources = [rawURL: rawSource, zipURL: zipSource]
        let extractor = FakeExtractor()
        extractor.files = ["ffmpeg": rawSource, "ffprobe": rawSource]
        let fileManager = CancellingFileManager()
        fileManager.cancelAfterPlacementOf = "yt-dlp"
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: extractor,
            fileManager: fileManager
        )

        let error = await installError {
            _ = try await installer.install(specs: [rawSpec, zipSpec], progress: { _ in })
        }
        XCTAssertEqual(error, .cancelled)
        XCTAssertTrue(fileManager.hasCancelled)

        let defaultFileManager = FileManager.default
        for (name, data) in oldFiles {
            let url = toolsDirectory.appendingPathComponent(name)
            XCTAssertEqual(try Data(contentsOf: url), data)
            XCTAssertTrue(defaultFileManager.isExecutableFile(atPath: url.path))
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifestBefore)
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
        let contents = try defaultFileManager.contentsOfDirectory(atPath: toolsDirectory.path)
        XCTAssertEqual(Set(contents), Set(["yt-dlp", "ffmpeg", "ffprobe", "manifest.json"]))
    }

    func testURLSessionDownloaderRejectsNonSuccessHTTPStatusAsDownloadFailed() async throws {
        let root = try makeTempRoot()
        let toolsDirectory = root.appendingPathComponent("Tools", isDirectory: true)
        let url = URL(string: "https://example.test/yt-dlp")!
        let body = Data("not found".utf8)
        let bodyHash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 404,
                httpVersion: nil,
                headerFields: ["Content-Length": "\(body.count)"]
            )!
            return (response, body)
        }
        defer { StubURLProtocol.handler = nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let downloader = URLSessionToolDownloader(configuration: configuration)
        let spec = makeSpec(
            id: "yt-dlp",
            version: "2026.12.12",
            url: url,
            sha256: bodyHash,
            archive: .rawExecutable,
            installedFiles: ["yt-dlp"]
        )
        let installer = ToolInstaller(
            toolsDirectory: toolsDirectory,
            downloader: downloader,
            extractor: FakeExtractor()
        )

        let error = await installError {
            _ = try await installer.install(specs: [spec], progress: { _ in })
        }
        guard case let .downloadFailed(tool, reason)? = error else {
            XCTFail("Expected downloadFailed, got \(String(describing: error))")
            return
        }
        XCTAssertEqual(tool, "yt-dlp")
        XCTAssertTrue(reason.contains("404"))

        let fileManager = FileManager.default
        XCTAssertFalse(
            fileManager.fileExists(
                atPath: toolsDirectory.appendingPathComponent("yt-dlp").path
            )
        )
        XCTAssertFalse(
            fileManager.fileExists(
                atPath: toolsDirectory.appendingPathComponent("manifest.json").path
            )
        )
        XCTAssertTrue(stagingDirectories(in: toolsDirectory).isEmpty)
    }
}
