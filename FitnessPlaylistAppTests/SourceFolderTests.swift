import XCTest
@testable import FitnessPlaylistApp

@MainActor
final class SourceFolderTests: XCTestCase {
    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let repository: LibraryRepository
        let root: URL
        let libraryRoot: URL
    }

    private final class LiveFlag {
        var isActive = false
    }

    private final class SummaryCollector {
        var summaries: [ImportSummary] = []
        var latest: ImportSummary? { summaries.last }
    }

    private final class StepGate {
        private var calls = 0
        var liveAfterCall: Int

        init(liveAfterCall: Int) {
            self.liveAfterCall = liveAfterCall
        }

        func check() -> Bool {
            defer { calls += 1 }
            return calls >= liveAfterCall
        }
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistSourceFolders-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            repository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            root: root,
            libraryRoot: libraryRoot
        )
    }

    private func copyFixture(_ name: String, to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(name),
            to: destination
        )
    }

    private func makeFolder(_ environment: Environment, name: String) throws -> URL {
        let folder = environment.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func audioFileCount(in libraryRoot: URL) -> Int {
        let audioRoot = libraryRoot.appendingPathComponent("Audio", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: audioRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        for case let url as URL in enumerator {
            let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isRegular, url.pathExtension.lowercased() != "partial" { count += 1 }
        }
        return count
    }

    // MARK: - Scanner

    func testRecursiveScanFindsNestedAudioAndIgnoresNonAudioAndHidden() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistScanner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let top = root.appendingPathComponent("top.wav")
        let nestedMp3 = root.appendingPathComponent("nested/deep/song.mp3")
        let nestedM4A = root.appendingPathComponent("nested/other/song.m4a")
        let text = root.appendingPathComponent("readme.txt")
        let hiddenFile = root.appendingPathComponent(".hidden.mp3")
        let hiddenDirFile = root.appendingPathComponent(".hidden-dir/secret.wav")
        let cover = root.appendingPathComponent("nested/cover.jpg")
        for url in [top, nestedMp3, nestedM4A, text, hiddenFile, hiddenDirFile, cover] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data([0x01, 0x02, 0x03]).write(to: url)
        }

        let found = SourceFolderScanner.audioFileURLs(recursivelyUnder: root)
        let paths = found.map { $0.standardizedFileURL.path }

        XCTAssertEqual(Set(paths), Set([
            top.standardizedFileURL.path,
            nestedMp3.standardizedFileURL.path,
            nestedM4A.standardizedFileURL.path
        ]))
        XCTAssertEqual(paths.count, 3)
        XCTAssertEqual(paths, paths.sorted(), "scan order must be deterministic")
    }

    func testScanOfMissingRootReturnsEmpty() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString)", isDirectory: true)
        XCTAssertEqual(SourceFolderScanner.audioFileURLs(recursivelyUnder: missing), [])
    }

    // MARK: - Coordinator

    func testAddingFolderImportsExistingAudioRecursively() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "Incoming")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))
        try copyFixture("tone.mp3", to: folder.appendingPathComponent("nested/deep/b.mp3"))
        try Data("not audio".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        let collector = SummaryCollector()
        coordinator.onImportSummary = { collector.summaries.append($0) }

        try await coordinator.addFolder(url: folder, mode: .copyDefault)

        let tracks = try environment.repository.loadTracks()
        XCTAssertEqual(tracks.count, 2)
        let folders = try environment.repository.loadSourceFolders()
        XCTAssertEqual(folders.count, 1)
        XCTAssertEqual(folders.first?.path.standardizedFileURL, folder.standardizedFileURL)
        XCTAssertNotNil(folders.first?.lastScanAt)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 2)
        XCTAssertTrue(collector.latest?.failureLines.isEmpty ?? false)
    }

    func testRescanAfterAddingFileImportsOnlyNewFile() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "Rescan")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        let collector = SummaryCollector()
        coordinator.onImportSummary = { collector.summaries.append($0) }
        try await coordinator.addFolder(url: folder, mode: .copyDefault)
        XCTAssertEqual(try environment.repository.loadTracks().count, 1)
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)

        try copyFixture("tone.aiff", to: folder.appendingPathComponent("sub/b.aiff"))
        // Duplicate content under another name must be skipped by hash.
        try copyFixture("tone.wav", to: folder.appendingPathComponent("duplicate.wav"))
        await coordinator.scanNow(id: folderID)

        let tracks = try environment.repository.loadTracks()
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 1)
        XCTAssertTrue(collector.latest?.failureLines.isEmpty ?? false)

        await coordinator.scanNow(id: folderID)
        XCTAssertEqual(try environment.repository.loadTracks().count, 2)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 0)
    }

    func testRemovingFolderDoesNotRemoveTracksOrSources() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "Remove")
        let source = folder.appendingPathComponent("a.wav")
        try copyFixture("tone.wav", to: source)

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        try await coordinator.addFolder(url: folder, mode: .reference)
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)
        XCTAssertEqual(try environment.repository.loadTracks().count, 1)

        try coordinator.removeFolder(id: folderID)

        XCTAssertTrue(try environment.repository.loadSourceFolders().isEmpty)
        XCTAssertEqual(try environment.repository.loadTracks().count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testReferenceFolderModeLeavesSourceFilesIntactAndUncopied() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "Reference")
        let source = folder.appendingPathComponent("nested/a.wav")
        try copyFixture("tone.wav", to: source)
        let originalBytes = try Data(contentsOf: source)

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        try await coordinator.addFolder(url: folder, mode: .reference)

        let track = try XCTUnwrap(try environment.repository.loadTracks().first)
        guard case let .reference(url) = track.storageMode else {
            return XCTFail("reference folder mode must keep reference storage")
        }
        XCTAssertEqual(url.standardizedFileURL, source.standardizedFileURL)
        XCTAssertEqual(track.sourcePath.standardizedFileURL, source.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: source), originalBytes, "source file must stay untouched")
        XCTAssertEqual(audioFileCount(in: environment.libraryRoot), 0)
    }

    func testCopyFolderModeCopiesInsideLibrary() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "Copy")
        let source = folder.appendingPathComponent("nested/a.wav")
        try copyFixture("tone.wav", to: source)
        let originalBytes = try Data(contentsOf: source)

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        try await coordinator.addFolder(url: folder, mode: .copyDefault)

        let track = try XCTUnwrap(try environment.repository.loadTracks().first)
        guard case let .managedCopy(copiedURL) = track.storageMode else {
            return XCTFail("copy folder mode must store a managed copy")
        }
        let audioPrefix = environment.libraryRoot.appendingPathComponent("Audio", isDirectory: true).path
        XCTAssertTrue(copiedURL.path.hasPrefix(audioPrefix + "/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))
        XCTAssertEqual(try Data(contentsOf: copiedURL), originalBytes)
        XCTAssertEqual(try Data(contentsOf: source), originalBytes, "source stays untouched too")
        XCTAssertEqual(audioFileCount(in: environment.libraryRoot), 1)
    }

    func testSourceFolderPersistenceRoundTrip() throws {
        let environment = try makeEnvironment()
        let folderA = try makeFolder(environment, name: "A")
        let folderB = try makeFolder(environment, name: "B")

        let addedCopy = try environment.repository.addSourceFolder(url: folderA, mode: .copyDefault)
        let addedReference = try environment.repository.addSourceFolder(url: folderB, mode: .reference)
        XCTAssertEqual(addedCopy.mode, .copyDefault)
        XCTAssertEqual(addedReference.mode, .reference)
        XCTAssertNil(addedCopy.lastScanAt)

        let loaded = try environment.repository.loadSourceFolders()
        XCTAssertEqual(loaded.count, 2)
        let loadedCopy = try XCTUnwrap(loaded.first { $0.id == addedCopy.id })
        let loadedReference = try XCTUnwrap(loaded.first { $0.id == addedReference.id })
        XCTAssertEqual(loadedCopy.mode, .copyDefault)
        XCTAssertEqual(loadedReference.mode, .reference)
        XCTAssertEqual(loadedCopy.path.standardizedFileURL, folderA.standardizedFileURL)
        XCTAssertEqual(loadedReference.path.standardizedFileURL, folderB.standardizedFileURL)

        let scanDate = Date(timeIntervalSince1970: 1_700_000_000)
        try environment.repository.updateSourceFolderScan(id: addedCopy.id, lastScanAt: scanDate)
        let rescanned = try XCTUnwrap(try environment.repository.loadSourceFolder(id: addedCopy.id))
        XCTAssertEqual(rescanned.lastScanAt, scanDate)

        try environment.repository.removeSourceFolder(id: addedCopy.id)
        XCTAssertNil(try environment.repository.loadSourceFolder(id: addedCopy.id))
        XCTAssertEqual(try environment.repository.loadSourceFolders().map(\.id), [addedReference.id])
    }

    func testLiveGateDefersImportUntilInactive() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "LiveGated")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))
        let live = LiveFlag()
        live.isActive = true
        let collector = SummaryCollector()

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer,
            isLiveActive: { live.isActive }
        )
        coordinator.onImportSummary = { collector.summaries.append($0) }
        try await coordinator.addFolder(url: folder, mode: .reference)

        XCTAssertEqual(try environment.repository.loadTracks().count, 0)
        XCTAssertNil(collector.latest, "no import or summary runs while Live is active")

        live.isActive = false
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)
        await coordinator.scanNow(id: folderID)
        XCTAssertEqual(try environment.repository.loadTracks().count, 1)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 1)
    }

    func testLiveActivationMidScanStopsRemainingImportsCleanly() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "MidScanLive")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))
        try copyFixture("tone.aiff", to: folder.appendingPathComponent("b.aiff"))
        try copyFixture("tone.mp3", to: folder.appendingPathComponent("c.mp3"))
        // Checks: 0 = scan entry, 1 = before first file, 2 = before second file.
        let gate = StepGate(liveAfterCall: 2)
        let collector = SummaryCollector()

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer,
            isLiveActive: { gate.check() }
        )
        coordinator.onImportSummary = { collector.summaries.append($0) }
        try await coordinator.addFolder(url: folder, mode: .reference)

        XCTAssertEqual(try environment.repository.loadTracks().count, 1)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 1)
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)
        XCTAssertNil(
            try environment.repository.loadSourceFolder(id: folderID)?.lastScanAt,
            "aborted scan must not record a completed scan time"
        )

        gate.liveAfterCall = Int.max
        await coordinator.scanNow(id: folderID)

        XCTAssertEqual(try environment.repository.loadTracks().count, 3)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 2)
        XCTAssertNotNil(try environment.repository.loadSourceFolder(id: folderID)?.lastScanAt)
    }

    func testPeriodicTickRemembersFailuresAndOnlyRetriesWhenFileChanges() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "FailedCache")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("good.wav"))
        let bad = folder.appendingPathComponent("bad.mp3")
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: bad)

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        let collector = SummaryCollector()
        coordinator.onImportSummary = { collector.summaries.append($0) }
        try await coordinator.addFolder(url: folder, mode: .reference)

        XCTAssertEqual(try environment.repository.loadTracks().count, 1)
        XCTAssertEqual(collector.latest?.undecodable.count, 1)
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)
        let summariesAfterAdd = collector.summaries.count

        // Periodic tick skips unchanged processed and failed files.
        await coordinator.scanAllFolders()
        XCTAssertEqual(collector.summaries.count, summariesAfterAdd + 1)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 0)
        XCTAssertTrue(
            collector.latest?.undecodable.isEmpty ?? false,
            "unchanged failed file must not re-report on every tick"
        )
        XCTAssertEqual(try environment.repository.loadTracks().count, 1)

        // Manual rescan explicitly retries remembered failures.
        await coordinator.scanNow(id: folderID)
        XCTAssertEqual(collector.latest?.undecodable.count, 1)

        // Replacing the failed file changes its stamp, so the next periodic tick retries it.
        try FileManager.default.removeItem(at: bad)
        try copyFixture("tone.mp3", to: bad)
        await coordinator.scanAllFolders()
        XCTAssertEqual(try environment.repository.loadTracks().count, 2)
        XCTAssertTrue(collector.latest?.undecodable.isEmpty ?? false)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 1)
    }

    func testImportedTracksAreEnqueuedForAnalysis() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "Analysis")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))
        let queue = AnalysisQueue(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            analyzerVersion: "test",
            bpmDetectorFactory: { fatalError("not used while Live pause holds queue") },
            loudnessMeasurerFactory: { fatalError("not used while Live pause holds queue") }
        )
        queue.setLiveActive(true)
        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer,
            analysisQueue: queue
        )

        try await coordinator.addFolder(url: folder, mode: .reference)

        XCTAssertEqual(queue.snapshot().queued, 1)
    }
}
