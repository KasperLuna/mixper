import XCTest
import CryptoKit
import GRDB
@testable import FitnessPlaylistApp

final class UpdaterTests: XCTestCase {
    // MARK: - Test doubles

    private final class FakeFeedProvider: ReleaseFeedProviding {
        private let result: Result<ReleaseFeed, Error>
        private(set) var callCount = 0

        init(_ result: Result<ReleaseFeed, Error>) {
            self.result = result
        }

        func latestRelease() async throws -> ReleaseFeed {
            callCount += 1
            return try result.get()
        }
    }

    private final class FakeDownloader: BundleDownloading {
        let fileURL: URL
        private(set) var callCount = 0

        init(fileURL: URL) {
            self.fileURL = fileURL
        }

        func download(from url: URL) async throws -> URL {
            callCount += 1
            return fileURL
        }
    }

    private final class FakeExtractor: BundleExtracting {
        let marker: String
        private(set) var callCount = 0

        init(marker: String) {
            self.marker = marker
        }

        func extract(archive: URL, to stagingDirectory: URL) throws -> URL {
            callCount += 1
            let app = stagingDirectory.appendingPathComponent(
                "FitnessPlaylistApp.app",
                isDirectory: true
            )
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: app.appendingPathComponent("marker.txt"))
            return app
        }
    }

    private final class FakeRelauncher: UpdateRelaunching {
        private(set) var relaunchedURLs: [URL] = []

        func relaunch(appURL: URL, terminateAfter delay: TimeInterval) throws {
            relaunchedURLs.append(appURL)
        }
    }

    // MARK: - Fixtures

    private func makeTemporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistUpdater-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeUserDefaults() -> UserDefaults {
        let name = "FitnessPlaylistUpdaterTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    @discardableResult
    private func makeAppBundle(in parent: URL, marker: String) throws -> URL {
        let app = parent.appendingPathComponent("FitnessPlaylistApp.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: app.appendingPathComponent("marker.txt"))
        return app
    }

    private func marker(in app: URL) throws -> String {
        try String(
            contentsOf: app.appendingPathComponent("marker.txt"),
            encoding: .utf8
        )
    }

    private func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeSignedFeed(
        version: String,
        bytes: Data,
        key: Curve25519.Signing.PrivateKey
    ) throws -> ReleaseFeed {
        ReleaseFeed(
            version: version,
            zipURL: "https://example.invalid/FitnessPlaylistApp-\(version).zip",
            sha256: sha256Hex(of: bytes),
            signature: try key.signature(for: bytes).base64EncodedString()
        )
    }

    private func makeUpdater(
        appURL: URL,
        currentVersion: String,
        feed: FakeFeedProvider,
        downloader: FakeDownloader,
        extractor: FakeExtractor,
        relauncher: FakeRelauncher,
        publicKeyBase64: String? = nil
    ) -> AppUpdater {
        AppUpdater(
            appBundleURL: appURL,
            currentVersion: currentVersion,
            feedProvider: feed,
            downloader: downloader,
            extractor: extractor,
            relauncher: relauncher,
            defaults: makeUserDefaults(),
            publicKeyBase64: publicKeyBase64
        )
    }

    // MARK: - Freeze

    func testFreezeSuppressesPromptsButNotManualCheck() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current")
        let feed = ReleaseFeed(
            version: "2.0.0",
            zipURL: "https://example.invalid/app.zip",
            sha256: String(repeating: "0", count: 64),
            signature: ""
        )
        let feedProvider = FakeFeedProvider(.success(feed))
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: feedProvider,
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "never"),
            relauncher: FakeRelauncher()
        )

        updater.freezeUpdates = true

        let frozen = await updater.checkForUpdates(manual: false)
        XCTAssertEqual(frozen, .frozen)
        XCTAssertEqual(feedProvider.callCount, 0, "a frozen prompt must make zero network calls")

        let manual = await updater.checkForUpdates(manual: true)
        XCTAssertEqual(feedProvider.callCount, 1, "a manual check while frozen still proceeds")
        guard case let .updateAvailable(available) = manual else {
            return XCTFail("expected .updateAvailable, got \(manual)")
        }
        XCTAssertEqual(available.version, "2.0.0")
    }

    // MARK: - Install / verification

    func testValidSignatureInstallsAndRetainsPreviousVersion() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-1.0")
        let zipBytes = Data("fake-zip-payload-for-valid-update".utf8)
        let archiveURL = root.appendingPathComponent("update.zip")
        try zipBytes.write(to: archiveURL)

        let key = Curve25519.Signing.PrivateKey()
        let feed = try makeSignedFeed(version: "2.0.0", bytes: zipBytes, key: key)
        let extractor = FakeExtractor(marker: "new-2.0")
        let relauncher = FakeRelauncher()
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: FakeFeedProvider(.success(feed)),
            downloader: FakeDownloader(fileURL: archiveURL),
            extractor: extractor,
            relauncher: relauncher,
            publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString()
        )

        try await updater.installUpdate(feed)

        XCTAssertEqual(try marker(in: appURL), "new-2.0")
        XCTAssertEqual(extractor.callCount, 1)
        let previous = root
            .appendingPathComponent("PreviousVersions", isDirectory: true)
            .appendingPathComponent("FitnessPlaylistApp-1.0.0.app", isDirectory: true)
        XCTAssertEqual(try marker(in: previous), "current-1.0")
        XCTAssertEqual(relauncher.relaunchedURLs, [appURL])
    }

    func testUpdateVerifiesChecksumBeforeSwapAndKeepsPrevious() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-1.0")
        let zipBytes = Data("fake-zip-payload-for-checksum".utf8)
        let archiveURL = root.appendingPathComponent("update.zip")
        try zipBytes.write(to: archiveURL)

        let key = Curve25519.Signing.PrivateKey()
        var feed = try makeSignedFeed(version: "2.0.0", bytes: zipBytes, key: key)
        feed.sha256 = String(repeating: "a", count: 64)

        let extractor = FakeExtractor(marker: "new-2.0")
        let relauncher = FakeRelauncher()
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: FakeFeedProvider(.success(feed)),
            downloader: FakeDownloader(fileURL: archiveURL),
            extractor: extractor,
            relauncher: relauncher,
            publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString()
        )

        do {
            try await updater.installUpdate(feed)
            XCTFail("a bad checksum must never swap the bundle")
        } catch let error as AppUpdaterError {
            guard case .checksumMismatch = error else {
                return XCTFail("expected .checksumMismatch, got \(error)")
            }
        }

        XCTAssertEqual(try marker(in: appURL), "current-1.0")
        XCTAssertEqual(extractor.callCount, 0, "extraction must not run before verification")
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("PreviousVersions").path
            )
        )
        XCTAssertTrue(relauncher.relaunchedURLs.isEmpty)
    }

    func testTamperedZipBytesRejectedBySignature() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-1.0")
        let originalBytes = Data("original-zip-payload".utf8)
        let tamperedBytes = Data("tampered-zip-payload".utf8)
        let archiveURL = root.appendingPathComponent("update.zip")
        try tamperedBytes.write(to: archiveURL)

        let key = Curve25519.Signing.PrivateKey()
        let feed = ReleaseFeed(
            version: "2.0.0",
            zipURL: "https://example.invalid/app.zip",
            sha256: sha256Hex(of: tamperedBytes),
            signature: try key.signature(for: originalBytes).base64EncodedString()
        )
        let extractor = FakeExtractor(marker: "new-2.0")
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: FakeFeedProvider(.success(feed)),
            downloader: FakeDownloader(fileURL: archiveURL),
            extractor: extractor,
            relauncher: FakeRelauncher(),
            publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString()
        )

        do {
            try await updater.installUpdate(feed)
            XCTFail("a signature over different bytes must be rejected")
        } catch let error as AppUpdaterError {
            XCTAssertEqual(error, .invalidSignature)
        }

        XCTAssertEqual(try marker(in: appURL), "current-1.0")
        XCTAssertEqual(extractor.callCount, 0)
    }

    func testTamperedSignatureRejected() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-1.0")
        let zipBytes = Data("fake-zip-payload-for-signature".utf8)
        let archiveURL = root.appendingPathComponent("update.zip")
        try zipBytes.write(to: archiveURL)

        let key = Curve25519.Signing.PrivateKey()
        var feed = try makeSignedFeed(version: "2.0.0", bytes: zipBytes, key: key)
        feed.signature = Data("not-a-real-signature".utf8).base64EncodedString()
        let extractor = FakeExtractor(marker: "new-2.0")
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: FakeFeedProvider(.success(feed)),
            downloader: FakeDownloader(fileURL: archiveURL),
            extractor: extractor,
            relauncher: FakeRelauncher(),
            publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString()
        )

        do {
            try await updater.installUpdate(feed)
            XCTFail("a tampered signature must be rejected")
        } catch let error as AppUpdaterError {
            XCTAssertEqual(error, .invalidSignature)
        }

        XCTAssertEqual(try marker(in: appURL), "current-1.0")
        XCTAssertEqual(extractor.callCount, 0)
    }

    func testPlaceholderPublicKeyFailsClosed() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-1.0")
        let zipBytes = Data("fake-zip-payload-for-placeholder".utf8)
        let archiveURL = root.appendingPathComponent("update.zip")
        try zipBytes.write(to: archiveURL)

        let key = Curve25519.Signing.PrivateKey()
        let feed = try makeSignedFeed(version: "2.0.0", bytes: zipBytes, key: key)
        let extractor = FakeExtractor(marker: "new-2.0")
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: FakeFeedProvider(.success(feed)),
            downloader: FakeDownloader(fileURL: archiveURL),
            extractor: extractor,
            relauncher: FakeRelauncher(),
            publicKeyBase64: nil
        )

        do {
            try await updater.installUpdate(feed)
            XCTFail("the placeholder production key must fail closed")
        } catch let error as AppUpdaterError {
            XCTAssertEqual(error, .unconfiguredKey)
        }

        XCTAssertEqual(try marker(in: appURL), "current-1.0")
        XCTAssertEqual(extractor.callCount, 0)
        XCTAssertEqual(AppUpdater.productionPublicKey, "REPLACE_AT_MAC_STEP")
    }

    func testPreviousVersionCollisionIsANamedErrorAndDoesNotOverwrite() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-1.0")
        let previousDirectory = root.appendingPathComponent("PreviousVersions", isDirectory: true)
        try FileManager.default.createDirectory(at: previousDirectory, withIntermediateDirectories: true)
        let collision = previousDirectory.appendingPathComponent(
            "FitnessPlaylistApp-1.0.0.app",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: collision, withIntermediateDirectories: true)
        try Data("keep-me".utf8).write(to: collision.appendingPathComponent("marker.txt"))

        let zipBytes = Data("fake-zip-payload-for-collision".utf8)
        let archiveURL = root.appendingPathComponent("update.zip")
        try zipBytes.write(to: archiveURL)
        let key = Curve25519.Signing.PrivateKey()
        let feed = try makeSignedFeed(version: "2.0.0", bytes: zipBytes, key: key)
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: FakeFeedProvider(.success(feed)),
            downloader: FakeDownloader(fileURL: archiveURL),
            extractor: FakeExtractor(marker: "new-2.0"),
            relauncher: FakeRelauncher(),
            publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString()
        )

        do {
            try await updater.installUpdate(feed)
            XCTFail("a previous-version collision must not overwrite")
        } catch let error as AppUpdaterError {
            guard case let .previousVersionCollision(url) = error else {
                return XCTFail("expected .previousVersionCollision, got \(error)")
            }
            XCTAssertEqual(url.standardizedFileURL, collision.standardizedFileURL)
        }

        XCTAssertEqual(try marker(in: appURL), "current-1.0")
        XCTAssertEqual(try marker(in: collision), "keep-me")
    }

    // MARK: - Rollback

    func testRollbackRestoresPreviousBundle() throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-2.0")
        let previousDirectory = root.appendingPathComponent("PreviousVersions", isDirectory: true)
        try FileManager.default.createDirectory(at: previousDirectory, withIntermediateDirectories: true)
        let previous = previousDirectory.appendingPathComponent(
            "FitnessPlaylistApp-1.0.0.app",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("previous-1.0".utf8).write(to: previous.appendingPathComponent("marker.txt"))

        let relauncher = FakeRelauncher()
        let updater = AppUpdater(
            appBundleURL: appURL,
            currentVersion: "2.0.0",
            feedProvider: FakeFeedProvider(.failure(AppUpdaterError.feedRequestFailed("unused"))),
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "unused"),
            relauncher: relauncher,
            defaults: makeUserDefaults()
        )

        try updater.rollback()

        XCTAssertEqual(try marker(in: appURL), "previous-1.0")
        let failed = previousDirectory.appendingPathComponent(
            "FitnessPlaylistApp-2.0.0-failed.app",
            isDirectory: true
        )
        XCTAssertEqual(try marker(in: failed), "current-2.0")
        XCTAssertEqual(relauncher.relaunchedURLs, [appURL])
    }

    func testRollbackWithoutPreviousVersionIsANamedError() throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-2.0")
        let updater = AppUpdater(
            appBundleURL: appURL,
            currentVersion: "2.0.0",
            feedProvider: FakeFeedProvider(.failure(AppUpdaterError.feedRequestFailed("unused"))),
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "unused"),
            relauncher: FakeRelauncher(),
            defaults: makeUserDefaults()
        )

        XCTAssertThrowsError(try updater.rollback()) { error in
            guard let updaterError = error as? AppUpdaterError,
                  case .noPreviousVersion = updaterError else {
                return XCTFail("expected .noPreviousVersion, got \(error)")
            }
        }
        XCTAssertEqual(try marker(in: appURL), "current-2.0")
    }

    // MARK: - Diagnostics

    func testDiagnosticsContainNoUserPaths() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (content_sha256, analyzer_version, bpm_state)
                VALUES (?, ?, ?)
                """,
                arguments: ["hash-a", "fixture-bpm-v1", "detected"]
            )
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (content_sha256, analyzer_version, bpm_state)
                VALUES (?, ?, ?)
                """,
                arguments: ["hash-b", "fixture-bpm-v1", "detected"]
            )
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (content_sha256, analyzer_version, bpm_state)
                VALUES (?, ?, ?)
                """,
                arguments: ["hash-c", "fixture-loudness-v1", "detected"]
            )
            try db.execute(
                sql: """
                INSERT INTO playlist (id, kind, name, notes, version, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    UUID().uuidString,
                    "class",
                    "/Users/fixture/Secret-Class",
                    "fixture-secret-TOKEN-9f3a",
                    1,
                    0,
                    0
                ]
            )
        }

        let url = try DiagnosticsExport(store: store, appVersion: "1.2.3").makeRedactedLog()
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let text = try String(contentsOf: url, encoding: .utf8)

        XCTAssertFalse(text.contains("/Users/"), "user paths must never appear")
        XCTAssertFalse(text.contains("Secret-Class"), "playlist names are not exported")
        XCTAssertFalse(text.contains("fixture-secret-TOKEN-9f3a"), "planted secret must not leak")
        XCTAssertTrue(text.contains("App version: 1.2.3"))
        XCTAssertTrue(text.contains("Schema version: \(LibraryStore.schemaVersion)"))
        XCTAssertTrue(text.contains("fixture-bpm-v1"))
        XCTAssertTrue(text.contains("fixture-loudness-v1"))
        XCTAssertTrue(text.contains("Track count: 0"))
        XCTAssertTrue(text.contains("Playlist count: 1"))
    }

    func testDiagnosticsIncludeErrorKindsWithoutPaths() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let kinds = RecentErrorKinds()
        let secret = URL(fileURLWithPath: "/Users/fixture/Secret Library/track.mp3")
        kinds.record(AnalysisError.unreadableFile(url: secret, reason: "decode failed"))
        kinds.record(AnalysisError.unreadableFile(url: secret, reason: "secret-token"))

        let url = try DiagnosticsExport(
            store: store,
            appVersion: "1.2.3",
            recentErrorKinds: { kinds.snapshot() }
        ).makeRedactedLog()
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let text = try String(contentsOf: url, encoding: .utf8)

        XCTAssertTrue(text.contains("Recent analysis errors (kinds only)"))
        XCTAssertTrue(text.contains("AnalysisError"))
        XCTAssertFalse(text.contains("/Users/"), "paths must never be exported")
        XCTAssertFalse(text.contains("secret-token"), "messages must never be exported")
    }

    func testDiagnosticsErrorSectionSaysNoneWhenEmpty() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let text = try DiagnosticsExport(store: store).buildLog()
        XCTAssertTrue(text.contains("Recent analysis errors (kinds only)"))
        XCTAssertTrue(text.contains("none recorded"))
    }

    @MainActor
    func testFlowExportDiagnosticsUnavailableThrowsTypedError() throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current")
        let updater = AppUpdater(
            appBundleURL: appURL,
            currentVersion: "1.0.0",
            feedProvider: FakeFeedProvider(.failure(AppUpdaterError.feedRequestFailed("unused"))),
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "unused"),
            relauncher: FakeRelauncher(),
            defaults: makeUserDefaults()
        )
        let flow = UpdateFlowController(updater: updater)
        XCTAssertThrowsError(try flow.exportDiagnostics()) { error in
            guard let exportError = error as? DiagnosticsExportError,
                  exportError == .unavailable else {
                return XCTFail("expected .unavailable, got \(error)")
            }
        }
    }

    // MARK: - Rollback selection

    func testRollbackSelectsHighestVersionNotNewestModificationDate() throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-3.0")
        let previousDirectory = root.appendingPathComponent("PreviousVersions", isDirectory: true)
        try FileManager.default.createDirectory(at: previousDirectory, withIntermediateDirectories: true)

        let olderVersion = previousDirectory.appendingPathComponent(
            "FitnessPlaylistApp-1.5.0.app",
            isDirectory: true
        )
        let higherVersion = previousDirectory.appendingPathComponent(
            "FitnessPlaylistApp-2.0.0.app",
            isDirectory: true
        )
        for (url, marker) in [(olderVersion, "v1.5"), (higherVersion, "v2.0")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: url.appendingPathComponent("marker.txt"))
        }
        // Skew mtimes the wrong way: the lower version is the newest file.
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: olderVersion.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000)],
            ofItemAtPath: higherVersion.path
        )

        let updater = AppUpdater(
            appBundleURL: appURL,
            currentVersion: "3.0.0",
            feedProvider: FakeFeedProvider(.failure(AppUpdaterError.feedRequestFailed("unused"))),
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "unused"),
            relauncher: FakeRelauncher(),
            defaults: makeUserDefaults()
        )

        try updater.rollback()

        XCTAssertEqual(try marker(in: appURL), "v2.0")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: olderVersion.path),
            "the lower retained version must not be deleted"
        )
    }

    // MARK: - Flow controller (menu surface logic)

    @MainActor
    func testFlowManualCheckThenInstallSwapsAndRetainsPrevious() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-1.0")
        let zipBytes = Data("fake-zip-payload-for-flow-install".utf8)
        let archiveURL = root.appendingPathComponent("update.zip")
        try zipBytes.write(to: archiveURL)

        let key = Curve25519.Signing.PrivateKey()
        let feed = try makeSignedFeed(version: "2.0.0", bytes: zipBytes, key: key)
        let feedProvider = FakeFeedProvider(.success(feed))
        let relauncher = FakeRelauncher()
        let updater = makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: feedProvider,
            downloader: FakeDownloader(fileURL: archiveURL),
            extractor: FakeExtractor(marker: "new-2.0"),
            relauncher: relauncher,
            publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString()
        )
        let flow = UpdateFlowController(updater: updater)

        let proceeded = await flow.checkForUpdates(manual: true, isLiveActive: false)
        XCTAssertTrue(proceeded)
        XCTAssertEqual(flow.state, .updateAvailable(feed))
        XCTAssertEqual(feedProvider.callCount, 1)

        let installed = await flow.installAvailableUpdate()
        XCTAssertTrue(installed)
        XCTAssertEqual(try marker(in: appURL), "new-2.0")
        let previous = root
            .appendingPathComponent("PreviousVersions", isDirectory: true)
            .appendingPathComponent("FitnessPlaylistApp-1.0.0.app", isDirectory: true)
        XCTAssertEqual(try marker(in: previous), "current-1.0")
        XCTAssertEqual(relauncher.relaunchedURLs, [appURL])
    }

    @MainActor
    func testFlowRefusesCheckWhileLiveActiveWithoutFeedCall() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current")
        let feed = ReleaseFeed(
            version: "2.0.0",
            zipURL: "https://example.invalid/app.zip",
            sha256: String(repeating: "0", count: 64),
            signature: ""
        )
        let feedProvider = FakeFeedProvider(.success(feed))
        let flow = UpdateFlowController(updater: makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: feedProvider,
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "never"),
            relauncher: FakeRelauncher()
        ))

        let proceeded = await flow.checkForUpdates(manual: true, isLiveActive: true)

        XCTAssertFalse(proceeded)
        XCTAssertEqual(feedProvider.callCount, 0, "Live mode must refuse before any network call")
        XCTAssertEqual(flow.state, .idle)
    }

    @MainActor
    func testFlowFrozenManualCheckStillProceeds() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current")
        let feed = ReleaseFeed(
            version: "2.0.0",
            zipURL: "https://example.invalid/app.zip",
            sha256: String(repeating: "0", count: 64),
            signature: ""
        )
        let feedProvider = FakeFeedProvider(.success(feed))
        let flow = UpdateFlowController(updater: makeUpdater(
            appURL: appURL,
            currentVersion: "1.0.0",
            feed: feedProvider,
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "never"),
            relauncher: FakeRelauncher()
        ))
        flow.updater.freezeUpdates = true

        let proceeded = await flow.checkForUpdates(manual: true, isLiveActive: false)
        XCTAssertTrue(proceeded)
        XCTAssertEqual(feedProvider.callCount, 1)
        XCTAssertEqual(flow.state, .updateAvailable(feed))

        _ = await flow.checkForUpdates(manual: false, isLiveActive: false)
        XCTAssertEqual(flow.state, .frozen)
        XCTAssertEqual(feedProvider.callCount, 1, "frozen prompts still make zero network calls")
    }

    @MainActor
    func testFlowRollbackRestoresPreviousBundle() throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current-2.0")
        let previousDirectory = root.appendingPathComponent("PreviousVersions", isDirectory: true)
        try FileManager.default.createDirectory(at: previousDirectory, withIntermediateDirectories: true)
        let previous = previousDirectory.appendingPathComponent(
            "FitnessPlaylistApp-1.0.0.app",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("previous-1.0".utf8).write(to: previous.appendingPathComponent("marker.txt"))

        let relauncher = FakeRelauncher()
        let updater = AppUpdater(
            appBundleURL: appURL,
            currentVersion: "2.0.0",
            feedProvider: FakeFeedProvider(.failure(AppUpdaterError.feedRequestFailed("unused"))),
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "unused"),
            relauncher: relauncher,
            defaults: makeUserDefaults()
        )
        let flow = UpdateFlowController(updater: updater)

        XCTAssertTrue(flow.rollback())

        XCTAssertEqual(try marker(in: appURL), "previous-1.0")
        let failed = previousDirectory.appendingPathComponent(
            "FitnessPlaylistApp-2.0.0-failed.app",
            isDirectory: true
        )
        XCTAssertEqual(try marker(in: failed), "current-2.0")
        XCTAssertEqual(relauncher.relaunchedURLs, [appURL])
    }

    @MainActor
    func testFlowExportDiagnosticsReturnsRedactedLog() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root, marker: "current")
        let updater = AppUpdater(
            appBundleURL: appURL,
            currentVersion: "1.0.0",
            feedProvider: FakeFeedProvider(.failure(AppUpdaterError.feedRequestFailed("unused"))),
            downloader: FakeDownloader(fileURL: appURL),
            extractor: FakeExtractor(marker: "unused"),
            relauncher: FakeRelauncher(),
            defaults: makeUserDefaults()
        )
        let flow = UpdateFlowController(
            updater: updater,
            diagnostics: DiagnosticsExport(store: store, appVersion: "9.9.9")
        )

        let url = try flow.exportDiagnostics()
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let text = try String(contentsOf: url, encoding: .utf8)

        XCTAssertTrue(text.contains("App version: 9.9.9"))
        XCTAssertFalse(text.contains("/Users/"))
    }
}
