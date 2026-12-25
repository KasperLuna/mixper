import XCTest
import AVFoundation
import GRDB
@testable import Mixper

@MainActor
final class LibraryViewModelTests: XCTestCase {
    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let libraryRepository: LibraryRepository
        let playlistRepository: PlaylistRepository
        let root: URL
        let libraryRoot: URL
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixperLibraryVM-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            libraryRepository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlistRepository: PlaylistRepository(store: store),
            root: root,
            libraryRoot: libraryRoot
        )
    }

    private func sourceFixture(
        _ name: String,
        as destinationName: String? = nil,
        into environment: Environment
    ) throws -> URL {
        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(destinationName ?? name)
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(name),
            to: destination
        )
        return destination
    }

    private func distinctWAV(into environment: Environment, name: String = "distinct.wav") throws -> URL {
        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var data = try Data(contentsOf: fixturesDirectory.appendingPathComponent("tone.wav"))
        if data.isEmpty { data = Data([0]) }
        let index = min(200, data.count - 1)
        data[index] ^= 0x01
        let destination = directory.appendingPathComponent(name)
        try data.write(to: destination)
        return destination
    }

    private func insertAnalysis(
        into store: LibraryStore,
        track: Track,
        bpmDetected: Double?,
        bpmEffective: Double? = nil,
        state: String = "measured_high",
        locked: Bool = false,
        analyzerVersion: String = "fixture-analysis-v1"
    ) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (
                    content_sha256, analyzer_version, bpm_tag, bpm_detected,
                    bpm_effective, bpm_state, bpm_locked, octave_ambiguous,
                    integrated_lufs, true_peak_dbtp, applied_gain_db,
                    peak_limited, loudness_shortfall_lu, analyzed_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    track.contentSHA256,
                    analyzerVersion,
                    track.bpmTag,
                    bpmDetected,
                    bpmEffective ?? bpmDetected,
                    state,
                    locked ? 1 : 0,
                    0,
                    -14.0,
                    -1.0,
                    0.0,
                    0,
                    0.0,
                    Int64(Date().timeIntervalSince1970)
                ]
            )
        }
    }

    private func makeViewModel(
        environment: Environment,
        analysisQueue: AnalysisQueue? = nil,
        analysisMonitor: AnalysisMonitor? = nil,
        sourceFolderCoordinator: SourceFolderCoordinator? = nil
    ) -> LibraryViewModel {
        LibraryViewModel(
            store: environment.store,
            repository: environment.libraryRepository,
            playlistRepository: environment.playlistRepository,
            importer: environment.importer,
            analysisQueue: analysisQueue,
            analysisMonitor: analysisMonitor,
            sourceFolderCoordinator: sourceFolderCoordinator
        )
    }

    // MARK: - Fixture-only analysis detectors

    private enum FixtureError: Error {
        case failed
    }

    private final class FailureToggle {
        private let lock = NSLock()
        private var failing = false

        var fails: Bool {
            get {
                lock.lock()
                defer { lock.unlock() }
                return failing
            }
            set {
                lock.lock()
                failing = newValue
                lock.unlock()
            }
        }
    }

    private struct FixtureBPMDetector: BPMDetecting {
        let toggle: FailureToggle
        var analyzerVersion: String = "fixture-bpm-v1"

        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {
            if toggle.fails { throw FixtureError.failed }
        }

        func finish() throws -> BPMResult {
            if toggle.fails { throw FixtureError.failed }
            return BPMResult(
                beats: [Beat(timeSeconds: 0.25, isDownbeat: true)],
                bpmDetected: 128,
                confidence: .high,
                octaveAmbiguous: false
            )
        }
    }

    private struct FixtureLoudnessMeasurer: LoudnessMeasuring {
        var analyzerVersion: String = "fixture-loudness-v1"

        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {}

        func finish() throws -> LoudnessResult {
            LoudnessResult(integratedLUFS: -14, truePeakDBTP: -1)
        }
    }

    private func makeQueue(environment: Environment, toggle: FailureToggle) -> AnalysisQueue {
        AnalysisQueue(
            store: environment.store,
            libraryRoot: environment.libraryRoot,
            analyzerVersion: "fixture-composed-v1",
            bpmDetectorFactory: { FixtureBPMDetector(toggle: toggle) },
            loudnessMeasurerFactory: { FixtureLoudnessMeasurer() }
        )
    }

    // MARK: - Tests

    func testSearchSortAndBPMBandFilter() throws {
        let env = try makeEnvironment()
        let sources = [
            try sourceFixture("tone.wav", into: env),
            try sourceFixture("tone.aiff", into: env),
            try sourceFixture("tone.mp3", into: env),
            try distinctWAV(into: env)
        ]
        let tracks = try sources.map { try env.importer.importFile(at: $0, mode: .reference) }
        XCTAssertEqual(Set(tracks.map(\.id)).count, 4, "fixtures must be four distinct tracks")

        let alpha = tracks[0]
        let bravo = tracks[1]
        let charlie = tracks[2]
        let delta = tracks[3]
        try env.libraryRepository.updateTrackMetadata(id: alpha.id, title: "Alpha", artist: "Zed", genre: "House")
        try env.libraryRepository.updateTrackMetadata(id: bravo.id, title: "Bravo", artist: "Amy", genre: "Pop")
        try env.libraryRepository.updateTrackMetadata(id: charlie.id, title: "Charlie", artist: "Bob", genre: "Rock")
        try env.libraryRepository.updateTrackMetadata(id: delta.id, title: "Delta", artist: "Cat", genre: "House")

        try insertAnalysis(into: env.store, track: alpha, bpmDetected: 128)
        try insertAnalysis(into: env.store, track: bravo, bpmDetected: 64)
        try insertAnalysis(into: env.store, track: charlie, bpmDetected: 90)
        try insertAnalysis(into: env.store, track: delta, bpmDetected: nil, state: "no_bpm")

        let vm = makeViewModel(environment: env)

        XCTAssertEqual(vm.visibleRows.map(\.track.title), ["Alpha", "Bravo", "Charlie", "Delta"])

        vm.searchText = "amy"
        XCTAssertEqual(vm.visibleRows.map(\.track.title), ["Bravo"])
        vm.searchText = "house"
        XCTAssertEqual(vm.visibleRows.map(\.track.title), ["Alpha", "Delta"])
        vm.searchText = "nothing-matches"
        XCTAssertTrue(vm.visibleRows.isEmpty)
        vm.searchText = ""

        vm.sort = LibrarySort(field: .artist, ascending: false)
        XCTAssertEqual(vm.visibleRows.map(\.track.title), ["Alpha", "Delta", "Charlie", "Bravo"])

        vm.sort = LibrarySort(field: .bpm, ascending: true)
        XCTAssertEqual(vm.visibleRows.map(\.track.id), [bravo.id, charlie.id, alpha.id, delta.id])

        vm.sort = LibrarySort(field: .title, ascending: true)
        vm.bpmFilter = BPMFilter(targetBPM: 128, tolerance: 2)
        XCTAssertEqual(vm.visibleRows.map(\.track.title), ["Alpha", "Bravo"])
        XCTAssertEqual(vm.matchKind(for: vm.rows.first { $0.id == alpha.id }!), .exact)
        XCTAssertEqual(vm.matchKind(for: vm.rows.first { $0.id == bravo.id }!), .doubled)
        XCTAssertNil(vm.matchKind(for: vm.rows.first { $0.id == charlie.id }!))

        vm.searchText = "alpha"
        XCTAssertEqual(vm.visibleRows.map(\.track.title), ["Alpha"])
    }

    func testInlineBPMCorrectionPersistsAndRefreshesRow() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        try insertAnalysis(
            into: env.store,
            track: track,
            bpmDetected: 120,
            state: "measured_low"
        )

        let vm = makeViewModel(environment: env)
        let initial = try XCTUnwrap(vm.rows.first { $0.id == track.id })
        XCTAssertEqual(initial.effectiveBPM ?? 0, 120, accuracy: 1e-9)
        XCTAssertTrue(initial.isLowConfidence)

        vm.updateBPM(trackID: track.id, bpm: 126)

        let updated = try XCTUnwrap(vm.rows.first { $0.id == track.id })
        XCTAssertEqual(updated.effectiveBPM ?? 0, 126, accuracy: 1e-9)
        XCTAssertEqual(updated.analysis?.bpmEffective ?? 0, 126, accuracy: 1e-9)
        XCTAssertEqual(updated.analysis?.bpmLocked, true)
        XCTAssertFalse(updated.isLowConfidence)

        let reloaded = makeViewModel(environment: env)
        let persisted = try XCTUnwrap(reloaded.rows.first { $0.id == track.id })
        XCTAssertEqual(persisted.effectiveBPM ?? 0, 126, accuracy: 1e-9)
        XCTAssertEqual(persisted.analysis?.bpmLocked, true)
    }

    func testMultiSelectAddToPlaylistAppendsToMain() throws {
        let env = try makeEnvironment()
        let alpha = try env.importer.importFile(at: try sourceFixture("tone.wav", into: env), mode: .reference)
        let bravo = try env.importer.importFile(at: try sourceFixture("tone.aiff", into: env), mode: .reference)
        let charlie = try env.importer.importFile(at: try sourceFixture("tone.mp3", into: env), mode: .reference)
        try env.libraryRepository.updateTrackMetadata(id: alpha.id, title: "Alpha", artist: "", genre: nil)
        try env.libraryRepository.updateTrackMetadata(id: bravo.id, title: "Bravo", artist: "", genre: nil)
        try env.libraryRepository.updateTrackMetadata(id: charlie.id, title: "Charlie", artist: "", genre: nil)

        let playlist = try env.playlistRepository.createPlaylist(name: "Spin")
        let vm = makeViewModel(environment: env)
        vm.addToPlaylist(trackIDs: [alpha.id], playlistID: playlist.id)

        vm.selection = [charlie.id, bravo.id]
        vm.addSelectionToPlaylist(playlistID: playlist.id)

        let snapshot = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(snapshot.entries.map(\.role), [.main, .main, .main])
        XCTAssertEqual(snapshot.entries.map(\.trackID), [alpha.id, bravo.id, charlie.id])
        XCTAssertEqual(snapshot.entries.map(\.position), [0, 1, 2])
        XCTAssertTrue(snapshot.entries.allSatisfy { $0.join == .crossfade1s })
    }

    func testDeleteKeepsAudioFilesAndPlaylistTombstoneForRestore() throws {
        let env = try makeEnvironment()
        let managedSource = try sourceFixture("tone.wav", into: env)
        let referenceSource = try sourceFixture("tone.aiff", into: env)
        let managed = try env.importer.importFile(at: managedSource, mode: .copyDefault)
        let referenced = try env.importer.importFile(at: referenceSource, mode: .reference)
        let managedURL: URL
        guard case let .managedCopy(url) = managed.storageMode else {
            return XCTFail("expected managed copy")
        }
        managedURL = url

        let segment = TrackSegment(
            id: UUID(),
            trackID: managed.id,
            startSeconds: 0,
            endSeconds: 0.2,
            name: "Build",
            tag: .build
        )
        try env.libraryRepository.saveSegments(trackID: managed.id, segments: [segment])

        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let vm = makeViewModel(environment: env)
        vm.addToPlaylist(trackIDs: [managed.id, referenced.id], playlistID: playlist.id)

        vm.selection = [managed.id, referenced.id]
        vm.deleteSelection()
        let pending = try XCTUnwrap(vm.pendingDeletion)
        XCTAssertEqual(pending.affectedPlaylists.map(\.id), [playlist.id])
        XCTAssertEqual(vm.rows.count, 2, "nothing is deleted before confirmation")

        vm.confirmDeleteSelection()

        XCTAssertTrue(vm.pendingDeletion == nil)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: managedURL.path),
            "soft delete retains the managed copy for restore"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: referenceSource.path))
        XCTAssertTrue(vm.visibleRows.isEmpty, "active Library excludes deleted Tracks")
        XCTAssertEqual(vm.rows.count, 2, "deleted Tracks stay visible in Deleted")
        XCTAssertEqual(vm.deletedTrackCount, 2)

        XCTAssertEqual(try env.libraryRepository.loadTrack(id: managed.id)?.status, .deleted)
        XCTAssertEqual(try env.libraryRepository.loadTrack(id: referenced.id)?.status, .deleted)
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: managed.id), [segment])

        let snapshot = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(snapshot.entries.map(\.trackID), [managed.id, referenced.id])
    }

    func testDropImportEnqueuesAnalysis() async throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let notes = env.root.appendingPathComponent("notes.txt")
        try Data("not audio".utf8).write(to: notes)

        let toggle = FailureToggle()
        let queue = makeQueue(environment: env, toggle: toggle)
        let monitor = AnalysisMonitor(queue: queue)
        queue.setLiveActive(true)
        let vm = makeViewModel(environment: env, analysisQueue: queue, analysisMonitor: monitor)

        let summary = await vm.importFromDrop(urls: [source, notes])

        XCTAssertEqual(summary.importedTrackIDs.count, 1)
        let trackID = try XCTUnwrap(summary.importedTrackIDs.first)
        XCTAssertEqual(summary.failureLines.count, 1)
        XCTAssertTrue(try XCTUnwrap(summary.failureLines.first).contains("notes.txt"))
        XCTAssertEqual(vm.rows.map(\.id), [trackID])
        XCTAssertEqual(vm.rows.first?.analysisJob?.state, .queued)
        XCTAssertEqual(vm.analysisSnapshot.queued, 1)
        XCTAssertEqual(vm.analysisJobs.map(\.trackID), [trackID])

        queue.setLiveActive(false)
        queue.waitUntilIdle()
        monitor.refresh()
        vm.refresh()
        XCTAssertEqual(vm.analysisSnapshot.completedCount, 1)
        XCTAssertNotNil(vm.rows.first?.analysis)
    }

    func testSourceFolderPopoverAddRemoveState() async throws {
        let env = try makeEnvironment()
        let folder = env.root.appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("tone.wav")
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent("tone.wav"),
            to: source
        )

        let coordinator = SourceFolderCoordinator(
            store: env.store,
            libraryRoot: env.libraryRoot,
            importer: env.importer
        )
        var playlistsChanged = 0
        let vm = makeViewModel(
            environment: env,
            sourceFolderCoordinator: coordinator
        )
        vm.onPlaylistsChanged = { playlistsChanged += 1 }
        XCTAssertTrue(vm.sourceFolders.isEmpty)
        XCTAssertTrue(vm.rows.isEmpty)

        await vm.addSourceFolder(url: folder, mode: .copyDefault)

        XCTAssertEqual(vm.sourceFolders.count, 1)
        let added = try XCTUnwrap(vm.sourceFolders.first)
        XCTAssertEqual(added.path.standardizedFileURL, folder.standardizedFileURL)
        XCTAssertEqual(added.mode, .copyDefault)
        XCTAssertNotNil(added.lastScanAt)
        XCTAssertEqual(vm.rows.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let track = try XCTUnwrap(vm.rows.first?.track)
        guard case let .managedCopy(copiedURL) = track.storageMode else {
            return XCTFail("expected managed copy from folder import")
        }

        vm.removeSourceFolder(id: added.id)

        XCTAssertTrue(vm.sourceFolders.isEmpty)
        XCTAssertTrue(vm.visibleRows.isEmpty, "removing a Source Folder deletes its Tracks")
        XCTAssertTrue(vm.rows.contains { $0.id == track.id && $0.isDeleted })
        XCTAssertEqual(playlistsChanged, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: copiedURL.path),
            "soft source-folder removal retains the managed copy for restore"
        )
        XCTAssertEqual(
            try env.libraryRepository.loadTrack(id: track.id)?.status,
            .deleted
        )
    }

    func testAnalysisQueuePopoverCountsAndRetry() async throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let toggle = FailureToggle()
        toggle.fails = true
        let queue = makeQueue(environment: env, toggle: toggle)
        let monitor = AnalysisMonitor(queue: queue)
        queue.setLiveActive(true)
        let vm = makeViewModel(environment: env, analysisQueue: queue, analysisMonitor: monitor)

        let summary = await vm.importFiles(urls: [source], mode: .reference)
        let trackID = try XCTUnwrap(summary.importedTrackIDs.first)

        let queued = vm.analysisSnapshot
        XCTAssertEqual(queued.active, 0)
        XCTAssertEqual(queued.queued, 1)
        XCTAssertEqual(queued.failed, 0)
        XCTAssertEqual(queued.completedCount, 0)
        let queuedJob = try XCTUnwrap(vm.analysisJobs.first { $0.trackID == trackID })
        XCTAssertEqual(queuedJob.state, .queued)
        XCTAssertEqual(queuedJob.stage, .waveform)
        XCTAssertEqual(queuedJob.queuePosition, 1)

        queue.setLiveActive(false)
        queue.waitUntilIdle()
        monitor.refresh()
        vm.refresh()

        let failed = vm.analysisSnapshot
        XCTAssertEqual(failed.active, 0)
        XCTAssertEqual(failed.queued, 0)
        XCTAssertEqual(failed.failed, 1)
        XCTAssertEqual(failed.completedCount, 0)
        let failedJob = try XCTUnwrap(vm.analysisJobs.first { $0.trackID == trackID })
        guard case let .failed(reason) = failedJob.state else {
            return XCTFail("expected failed job, got \(failedJob.state)")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertNil(vm.rows.first?.analysis)

        toggle.fails = false
        vm.retryAnalysis(trackID: trackID)
        queue.waitUntilIdle()
        monitor.refresh()
        vm.refresh()

        let completed = vm.analysisSnapshot
        XCTAssertEqual(completed.active, 0)
        XCTAssertEqual(completed.queued, 0)
        XCTAssertEqual(completed.failed, 0)
        XCTAssertEqual(completed.completedCount, 1)
        let completedJob = try XCTUnwrap(vm.analysisJobs.first { $0.trackID == trackID })
        XCTAssertEqual(completedJob.state, .completed)
        XCTAssertNotNil(vm.rows.first?.analysis)
    }

    func testDeletedTrackStaysDeletedAfterSourceFolderRescan() async throws {
        let env = try makeEnvironment()
        let folder = env.root.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("tone.wav")
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent("tone.wav"),
            to: source
        )
        let coordinator = SourceFolderCoordinator(
            store: env.store,
            libraryRoot: env.libraryRoot,
            importer: env.importer
        )
        let vm = makeViewModel(environment: env, sourceFolderCoordinator: coordinator)
        await vm.addSourceFolder(url: folder, mode: .reference)
        let folderID = try XCTUnwrap(vm.sourceFolders.first?.id)
        let track = try XCTUnwrap(vm.rows.first?.track)

        vm.selection = [track.id]
        vm.deleteSelection()
        vm.confirmDeleteSelection()
        XCTAssertTrue(vm.visibleRows.isEmpty)
        XCTAssertEqual(try env.libraryRepository.loadTrack(id: track.id)?.status, .deleted)

        await coordinator.scanNow(id: folderID)
        vm.refresh()

        XCTAssertTrue(vm.visibleRows.isEmpty, "deleted Track must not pop back from a watched Source Folder")
        XCTAssertEqual(vm.deletedTrackCount, 1)
        XCTAssertEqual(try env.libraryRepository.loadTrack(id: track.id)?.status, .deleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testHasAvailableTracksReflectsPresentRows() async throws {
        let env = try makeEnvironment()
        let vm = makeViewModel(environment: env)
        XCTAssertFalse(vm.hasAvailableTracks)

        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        vm.refresh()
        XCTAssertTrue(vm.hasAvailableTracks)

        try env.libraryRepository.markTrackDeleted(id: track.id)
        vm.refresh()
        XCTAssertFalse(vm.hasAvailableTracks, "deleted-only rows are not available tracks")

        try await env.store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE track SET status = ?, deleted_at = NULL WHERE id = ?",
                arguments: [Track.Status.missing.rawValue, track.id.uuidString]
            )
        }
        vm.refresh()
        XCTAssertFalse(vm.hasAvailableTracks, "missing-only rows are not available tracks")
    }

    func testHasActiveTrackFiltersReactsToEachFilter() throws {
        let env = try makeEnvironment()
        let vm = makeViewModel(environment: env)
        XCTAssertFalse(vm.hasActiveTrackFilters)

        vm.searchText = "   "
        XCTAssertFalse(vm.hasActiveTrackFilters, "whitespace-only search is not an active filter")

        vm.searchText = "  house  "
        XCTAssertTrue(vm.hasActiveTrackFilters)
        vm.searchText = ""

        vm.bpmFilter = BPMFilter(targetBPM: 128, tolerance: 2)
        XCTAssertTrue(vm.hasActiveTrackFilters)
        vm.bpmFilter = nil

        vm.folderFilter = .deleted
        XCTAssertTrue(vm.hasActiveTrackFilters)
        vm.folderFilter = .unfiled
        XCTAssertTrue(vm.hasActiveTrackFilters)
        vm.folderFilter = .folder(UUID())
        XCTAssertTrue(vm.hasActiveTrackFilters)
        vm.folderFilter = .all
        XCTAssertFalse(vm.hasActiveTrackFilters)
    }

    func testClearTrackFiltersResetsSearchBPMAndFolder() throws {
        let env = try makeEnvironment()
        let vm = makeViewModel(environment: env)
        vm.searchText = "house"
        vm.bpmFilter = BPMFilter(targetBPM: 128, tolerance: 2)
        vm.folderFilter = .deleted

        vm.clearTrackFilters()

        XCTAssertEqual(vm.searchText, "")
        XCTAssertNil(vm.bpmFilter)
        XCTAssertEqual(vm.folderFilter, .all)
        XCTAssertFalse(vm.hasActiveTrackFilters)
    }

    func testNeedsSourceFolderForDownloadReflectsSourceFolders() throws {
        let env = try makeEnvironment()
        let vm = makeViewModel(environment: env)
        XCTAssertTrue(vm.needsSourceFolderForDownload)

        let folder = env.root.appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try env.libraryRepository.addSourceFolder(url: folder, mode: .reference)
        vm.refresh()

        XCTAssertFalse(vm.needsSourceFolderForDownload)
    }

    func testTempoFilterTitleAndHelpCopy() {
        XCTAssertEqual(
            LibraryView.tempoFilterTitle(targetBPM: nil, tolerance: nil),
            "Tempo Filter"
        )
        XCTAssertEqual(
            LibraryView.tempoFilterTitle(targetBPM: 128, tolerance: 2),
            "Tempo 128 ±2 BPM"
        )
        XCTAssertEqual(
            LibraryView.tempoFilterTitle(targetBPM: 127.5, tolerance: 1.26),
            "Tempo 127.5 ±1.3 BPM"
        )
        XCTAssertEqual(
            LibraryView.tempoFilterHelp(targetBPM: 128, tolerance: 2),
            "Show Tracks within ± 2 BPM of 128."
        )
    }

    func testAnalysisStatusVocabularyMatchesInspector() {
        let url = URL(fileURLWithPath: "/tmp/status-test.wav")
        let track = Track(
            id: UUID(),
            contentSHA256: "status-hash",
            title: "Track",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: 0,
            sampleRate: 44_100,
            channelCount: 1,
            storageMode: .reference(url),
            sourcePath: url,
            status: .present,
            missingSince: nil,
            importedAt: Date(),
            bpmTag: nil
        )
        func analysis(_ state: BPMState) -> AudioAnalysis {
            AudioAnalysis(
                contentSHA256: track.contentSHA256,
                analyzerVersion: "fixture",
                bpmTag: nil,
                bpmDetected: nil,
                bpmEffective: nil,
                bpmState: state,
                bpmLocked: false,
                octaveAmbiguous: false,
                integratedLUFS: nil,
                truePeakDBTP: nil,
                appliedGainDB: nil,
                peakLimited: false,
                loudnessShortfallLU: nil
            )
        }

        XCTAssertEqual(
            LibraryRow(track: track, analysis: nil).analysisStatusText,
            "Waiting"
        )
        XCTAssertEqual(
            LibraryRow(track: track, analysis: analysis(.unmeasured)).analysisStatusText,
            "Not analyzed yet"
        )
        XCTAssertEqual(
            LibraryRow(track: track, analysis: analysis(.noBPM)).analysisStatusText,
            "BPM: none found"
        )
        let queued = AnalysisJob(
            trackID: track.id,
            stage: .bpm,
            state: .queued,
            queuePosition: 2
        )
        XCTAssertEqual(
            LibraryRow(track: track, analysis: nil, analysisJob: queued).analysisStatusText,
            "Waiting #2"
        )
        let running = AnalysisJob(
            trackID: track.id,
            stage: .bpm,
            state: .running,
            queuePosition: nil
        )
        XCTAssertEqual(
            LibraryRow(track: track, analysis: nil, analysisJob: running).analysisStatusText,
            "Analyzing BPM…"
        )
    }
}
