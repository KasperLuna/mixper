import XCTest
import AVFoundation
@testable import Mixper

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

    private struct FixtureBPMDetector: BPMDetecting {
        var analyzerVersion: String = "fixture-bpm-v1"
        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {}
        func finish() throws -> BPMResult {
            BPMResult(
                beats: [Beat(timeSeconds: 0.1, isDownbeat: true)],
                bpmDetected: 128,
                confidence: .high,
                octaveAmbiguous: false
            )
        }
    }

    private struct FixtureLoudness: LoudnessMeasuring {
        var analyzerVersion: String = "fixture-loudness-v1"
        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {}
        func finish() throws -> LoudnessResult {
            LoudnessResult(integratedLUFS: -14, truePeakDBTP: -1)
        }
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
            .appendingPathComponent("MixperSourceFolders-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - Copy

    func testStorageModeChoiceCopy() {
        XCTAssertEqual(
            StorageModeChoice.copyDefault.settingTitle,
            "Copy files into Mixper (recommended)"
        )
        XCTAssertEqual(
            StorageModeChoice.copyDefault.settingSummary,
            "Keeps its own copy of each audio file. Safe if the original folder moves or is deleted. Uses extra disk space."
        )
        XCTAssertEqual(StorageModeChoice.copyDefault.rowBadge, "Copied")
        XCTAssertEqual(
            StorageModeChoice.reference.settingTitle,
            "Use files where they are"
        )
        XCTAssertEqual(
            StorageModeChoice.reference.settingSummary,
            "Plays files from this folder without copying. If a file moves or is deleted, its track becomes unavailable. Uses no extra space."
        )
        XCTAssertEqual(StorageModeChoice.reference.rowBadge, "Referenced")
    }

    func testSourceFolderCopyHasExactRemovalAndHelperText() {
        XCTAssertEqual(
            SourceFolderCopy.addButtonTitle,
            "Add a Folder of Music…"
        )
        XCTAssertEqual(SourceFolderCopy.addPanelTitle, "Add a Folder of Music")
        XCTAssertEqual(SourceFolderCopy.addPanelPrompt, "Add Folder")
        XCTAssertEqual(
            SourceFolderCopy.modeSectionLabel,
            "How should Mixper use this folder?"
        )
        XCTAssertEqual(
            SourceFolderCopy.scanGuidance,
            "Adding a folder scans it now. Mixper watches it for new music and analyzes imported Tracks automatically."
        )
        XCTAssertEqual(
            SourceFolderCopy.emptyState,
            "No Source Folders yet. Choose how Mixper should use your folder, then add it."
        )
        XCTAssertEqual(
            SourceFolderCopy.footer,
            "Removing a Source Folder keeps your audio files. Tracks can be restored from Deleted, and Playlist entries show them as unavailable."
        )
        XCTAssertEqual(
            SourceFolderCopy.removalTitle(name: "Music"),
            "Remove Source Folder “Music”?"
        )
        XCTAssertEqual(
            SourceFolderCopy.removalMessage,
            "Tracks from this Source Folder are removed from the Track Library. Audio files are kept and can be restored from Deleted. Playlist entries become unavailable."
        )
        XCTAssertEqual(SourceFolderCopy.removeButtonTitle, "Remove Folder and Tracks")
        XCTAssertEqual(SourceFolderCopy.cancelButtonTitle, "Cancel")
    }

    func testSourceFolderRemovalCopyNeverMentionsTombstones() {
        let copy = [
            SourceFolderCopy.footer,
            SourceFolderCopy.removalTitle(name: "Music"),
            SourceFolderCopy.removalMessage,
            SourceFolderCopy.removeButtonTitle
        ].joined(separator: "\n")
        XCTAssertFalse(copy.lowercased().contains("tombstone"))
    }

    // MARK: - Scanner

    func testRecursiveScanFindsNestedAudioAndIgnoresNonAudioAndHidden() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixperScanner-\(UUID().uuidString)", isDirectory: true)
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

    func testRemovingFolderDeletesTracksAndPreservesSourceFiles() async throws {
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
        let track = try XCTUnwrap(try environment.repository.loadTracks().first)

        let removed = try coordinator.removeFolder(id: folderID)

        XCTAssertEqual(removed, [track.id])
        XCTAssertTrue(try environment.repository.loadSourceFolders().isEmpty)
        XCTAssertTrue(try environment.repository.loadTracks().isEmpty)
        let deleted = try XCTUnwrap(
            try environment.repository.loadTracks(includeUnavailable: true).first
        )
        XCTAssertEqual(deleted.status, .deleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRemovingCopyFolderKeepsManagedCopyAndTombstonesPlaylistEntry() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "RemoveCopy")
        let source = folder.appendingPathComponent("a.wav")
        try copyFixture("tone.wav", to: source)
        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        try await coordinator.addFolder(url: folder, mode: .copyDefault)
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)
        let track = try XCTUnwrap(try environment.repository.loadTracks().first)
        guard case let .managedCopy(copiedURL) = track.storageMode else {
            return XCTFail("expected managed copy")
        }
        let playlists = PlaylistRepository(store: environment.store)
        let playlist = try playlists.createPlaylist(name: "Class")
        try playlists.appendMainTracks(trackIDs: [track.id], playlistID: playlist.id)
        let snapshotBefore = try playlists.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(snapshotBefore.entries.map(\.trackID), [track.id])

        let removed = try coordinator.removeFolder(id: folderID)

        XCTAssertEqual(removed, [track.id])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: copiedURL.path),
            "soft delete must retain the managed copy for Restore"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(
            try environment.repository.loadTrack(id: track.id)?.status,
            .deleted
        )
        let snapshotAfter = try playlists.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(snapshotAfter.entries.map(\.trackID), [track.id], "entry becomes a tombstone")

        let catalog = PlaylistCatalogViewModel(
            store: environment.store,
            repository: environment.repository,
            playlistRepository: playlists
        )
        let card = try XCTUnwrap(catalog.cards.first { $0.id == playlist.id })
        XCTAssertEqual(card.entryCount, 1)
        XCTAssertTrue(card.hasUnavailable)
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

        // Periodic tick skips unchanged processed and failed files and emits no summary.
        await coordinator.scanAllFolders()
        XCTAssertEqual(collector.summaries.count, summariesAfterAdd)
        XCTAssertEqual(
            collector.latest?.importedTrackIDs.count,
            1,
            "latest summary remains the add result; unchanged failures are not re-reported"
        )
        XCTAssertEqual(collector.latest?.undecodable.count, 1)
        XCTAssertEqual(try environment.repository.loadTracks().count, 1)

        // Manual rescan explicitly retries remembered failures and publishes its summary.
        await coordinator.scanNow(id: folderID)
        XCTAssertEqual(collector.summaries.count, summariesAfterAdd + 1)
        XCTAssertEqual(collector.latest?.undecodable.count, 1)

        // Replacing the failed file changes its stamp, so the next periodic tick retries it.
        try FileManager.default.removeItem(at: bad)
        try copyFixture("tone.mp3", to: bad)
        await coordinator.scanAllFolders()
        XCTAssertEqual(try environment.repository.loadTracks().count, 2)
        XCTAssertTrue(collector.latest?.undecodable.isEmpty ?? false)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 1)
    }

    func testNoChangePeriodicScanSuppressesSummaryWhileManualAndActualScansPublish() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "SummaryGating")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))

        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer
        )
        let collector = SummaryCollector()
        coordinator.onImportSummary = { collector.summaries.append($0) }
        try await coordinator.addFolder(url: folder, mode: .reference)
        XCTAssertEqual(collector.summaries.count, 1)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 1)
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)

        await coordinator.scanAllFolders()
        await coordinator.scanAllFolders()
        XCTAssertEqual(
            collector.summaries.count,
            1,
            "no-change periodic scans must not overwrite the visible import banner"
        )

        await coordinator.scanNow(id: folderID)
        XCTAssertEqual(
            collector.summaries.count,
            2,
            "manual empty scan must still publish its summary"
        )
        XCTAssertTrue(collector.latest?.resultLines == ["No new audio files found."])

        // A periodic scan with new candidates publishes imported and duplicate results.
        try copyFixture("tone.aiff", to: folder.appendingPathComponent("b.aiff"))
        try copyFixture("tone.aiff", to: folder.appendingPathComponent("c.aiff"))
        await coordinator.scanAllFolders()
        XCTAssertEqual(collector.summaries.count, 3)
        XCTAssertEqual(collector.latest?.importedTrackIDs.count, 1)
        XCTAssertEqual(collector.latest?.duplicateTrackIDs.count, 1)

        // Another changed candidate publishes its result too.
        try copyFixture("tone.mp3", to: folder.appendingPathComponent("d.mp3"))
        await coordinator.scanAllFolders()
        XCTAssertEqual(collector.summaries.count, 4)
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


    func testRescanDoesNotReviveDeletedTrackAndKeepsTombstoneState() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "NoRevive")
        try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))
        let queue = AnalysisQueue(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            analyzerVersion: "fixture-v1",
            bpmDetectorFactory: { FixtureBPMDetector() },
            loudnessMeasurerFactory: { FixtureLoudness() }
        )
        let coordinator = SourceFolderCoordinator(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            importer: environment.importer,
            analysisQueue: queue
        )
        let collector = SummaryCollector()
        coordinator.onImportSummary = { collector.summaries.append($0) }

        try await coordinator.addFolder(url: folder, mode: .reference)
        queue.waitUntilIdle()
        let track = try XCTUnwrap(try environment.repository.loadTracks().first)
        let folderID = try XCTUnwrap(try environment.repository.loadSourceFolders().first?.id)

        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.02,
            endSeconds: 0.10,
            name: "Build",
            tag: .build
        )
        try environment.repository.saveSegments(trackID: track.id, segments: [segment])
        let playlistRepository = PlaylistRepository(store: environment.store)
        let playlist = try playlistRepository.createPlaylist(name: "Class")
        let entry = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: track.id,
            role: .main,
            position: 0,
            titleOverride: "Saved Title",
            subtitle: "Sub",
            brief: "Brief",
            join: .crossfade1s
        )
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 0.05,
            endSeconds: nil,
            text: "Cue",
            tag: .drop
        )
        let edit = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 0.04,
            endSeconds: 0.08,
            gainDB: 0
        )
        try playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [entry],
                cues: [cue],
                edits: [edit],
                segmentsByTrack: [track.id: [segment]]
            )
        )
        let originalSnapshot = try playlistRepository.loadSnapshot(playlistID: playlist.id)

        try environment.repository.markTrackDeleted(id: track.id)
        try await environment.store.dbWriter.write { db in
            try db.execute(
                sql: "DELETE FROM audio_analysis WHERE content_sha256 = ?",
                arguments: [track.contentSHA256]
            )
        }
        let summariesBefore = collector.summaries.count
        await coordinator.scanNow(id: folderID)
        queue.waitUntilIdle()

        XCTAssertEqual(collector.summaries.count, summariesBefore + 1)
        let summary = try XCTUnwrap(collector.latest)
        XCTAssertTrue(summary.revivedTrackIDs.isEmpty, "automatic rescan must not revive a deleted Track")
        XCTAssertTrue(summary.importedTrackIDs.isEmpty)
        XCTAssertTrue(summary.duplicateTrackIDs.isEmpty)
        XCTAssertTrue(try environment.repository.loadTracks().isEmpty)

        let stillDeleted = try XCTUnwrap(try environment.repository.loadTrack(id: track.id))
        XCTAssertEqual(stillDeleted.status, .deleted)
        XCTAssertNotNil(stillDeleted.deletedAt)
        XCTAssertEqual(try environment.repository.loadSegments(trackID: track.id), [segment])
        XCTAssertEqual(
            try playlistRepository.loadSnapshot(playlistID: playlist.id),
            originalSnapshot,
            "Playlist entry stays a tombstone with its metadata, Cues, and Edits"
        )
        let analysisCount = try await environment.store.dbWriter.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM audio_analysis WHERE content_sha256 = ?",
                arguments: [track.contentSHA256]
            ) ?? 0
        }
        XCTAssertEqual(analysisCount, 0, "suppressed deleted Track must not be re-queued")
    }

    func testConcurrentFolderScansImportAndEnqueueAnalysisOnce() async throws {
        let environment = try makeEnvironment()
        let folder = try makeFolder(environment, name: "ConcurrentDownload")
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
        collector.summaries.removeAll()

        try copyFixture("tone.aiff", to: folder.appendingPathComponent("downloaded.aiff"))
        async let first: Void = coordinator.scanNow(id: folderID)
        async let second: Void = coordinator.scanNow(id: folderID)
        _ = await (first, second)

        let tracks = try environment.repository.loadTracks()
        XCTAssertEqual(tracks.count, 2)
        let importedTotal = collector.summaries.reduce(0) {
            $0 + $1.importedTrackIDs.count
        }
        XCTAssertEqual(importedTotal, 1)
    }
}
