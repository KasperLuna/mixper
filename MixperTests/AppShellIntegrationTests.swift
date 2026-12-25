import XCTest
import AVFoundation
import Combine
@testable import Mixper

@MainActor
final class AppShellIntegrationTests: XCTestCase {
    // MARK: - Fakes

    private final class FakeEngine: PlaybackControlling, PlaybackActivityReporting, VolumeControlling {
        var onInterruption: ((Interruption) -> Void)?
        var currentPositionSeconds: Double = 0
        var currentItemIndex: Int = 0
        var programDurationSeconds: Double = 0
        var isPlaying = false
        var playCount = 0
        var pauseCount = 0
        var volumeCalls: [Double] = []
        var duckCalls: [Bool] = []
        var loadCalls: [(program: [ResolvedItem], startAt: Int)] = []
        var startAtCalls: [(itemIndex: Int, positionSeconds: Double)] = []

        func load(program: [ResolvedItem], startAt index: Int) {
            loadCalls.append((program, index))
            currentItemIndex = index
            currentPositionSeconds = 0
            isPlaying = false
        }

        func play() {
            playCount += 1
            isPlaying = true
        }

        func pause() {
            pauseCount += 1
            isPlaying = false
        }

        func duck(_ on: Bool) {
            duckCalls.append(on)
        }

        func jumpToItem(_ index: Int) {
            currentItemIndex = index
            currentPositionSeconds = 0
        }

        func restartCurrentItem() {
            currentPositionSeconds = 0
        }

        func startAt(itemIndex: Int, positionSeconds: Double) {
            startAtCalls.append((itemIndex, positionSeconds))
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
            isPlaying = false
        }

        func setMasterGainDB(_ db: Double) {
            volumeCalls.append(db)
        }
    }

    private final class NoopClock: RecoveryClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) {}
        func stopTicking() {}
    }

    private struct StaticOutput: LiveOutputProviding {
        var info = LiveOutputInfo(name: "Test Output", kind: .wired)
        func currentOutput() -> LiveOutputInfo { info }
    }

    private final class FakeSleep: LiveSleepAsserting {
        var beginCount = 0
        var endCount = 0
        func begin() { beginCount += 1 }
        func end() { endCount += 1 }
    }

    private struct FixtureBPMDetector: BPMDetecting {
        var analyzerVersion: String = "fixture-bpm-v1"
        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {}
        func finish() throws -> BPMResult {
            BPMResult(
                beats: [Beat(timeSeconds: 0.05, isDownbeat: true)],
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

    private struct Environment {
        let shell: AppShell
        let store: LibraryStore
        let root: URL
        let libraryRoot: URL
        let importer: Importer
        let libraryRepository: LibraryRepository
        let playlistRepository: PlaylistRepository
        let previewEngine: FakeEngine
        let liveEngine: FakeEngine
        let onboarding: OnboardingStore
    }

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private func makeEnvironment(
        store existingStore: LibraryStore? = nil,
        root existingRoot: URL? = nil
    ) throws -> Environment {
        let store = try existingStore ?? LibraryStore.makeInMemoryForTesting()
        let root = existingRoot ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("AppShellIntegration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if existingRoot == nil {
            addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        }

        let previewEngine = FakeEngine()
        let liveEngine = FakeEngine()
        let defaultsName = "AppShellIntegrationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        addTeardownBlock { defaults.removePersistentDomain(forName: defaultsName) }
        let onboarding = OnboardingStore(defaults: defaults)

        let dependencies = AppShellDependencies(
            libraryRoot: root,
            makeStore: { _ in store },
            previewEngine: previewEngine,
            liveEngine: liveEngine,
            recoveryClock: NoopClock(),
            liveOutputProvider: StaticOutput(),
            liveSleep: FakeSleep(),
            makeAnalysisQueue: { store, libraryRoot in
                AnalysisQueue(
                    store: store,
                    libraryRoot: libraryRoot,
                    analyzerVersion: "fixture-v1",
                    bpmDetectorFactory: { FixtureBPMDetector() },
                    loudnessMeasurerFactory: { FixtureLoudnessMeasurer() }
                )
            },
            runBackgroundWork: false,
            playbackJournalAssertOnError: false,
            updater: AppUpdater(defaults: defaults),
            onboardingStore: onboarding
        )
        let shell = AppShell(dependencies: dependencies)
        return Environment(
            shell: shell,
            store: store,
            root: root,
            libraryRoot: root,
            importer: Importer(store: store, libraryRoot: root),
            libraryRepository: LibraryRepository(store: store, libraryRoot: root),
            playlistRepository: PlaylistRepository(store: store),
            previewEngine: previewEngine,
            liveEngine: liveEngine,
            onboarding: onboarding
        )
    }

    private func copyFixture(_ name: String, into environment: Environment) throws -> URL {
        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(name),
            to: destination
        )
        return destination
    }

    @discardableResult
    private func importFixture(
        _ name: String,
        mode: StorageModeChoice = .reference,
        into environment: Environment
    ) throws -> Track {
        let source = try copyFixture(name, into: environment)
        return try environment.importer.importFile(at: source, mode: mode)
    }

    private func makePlaylist(
        name: String,
        trackID: UUID?,
        in environment: Environment
    ) throws -> (Playlist, PlaylistEntry?) {
        let playlist = try environment.playlistRepository.createPlaylist(name: name)
        guard let trackID else { return (playlist, nil) }
        let entry = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: trackID,
            role: .main,
            position: 0,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        try environment.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [entry],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )
        return (playlist, entry)
    }

    // MARK: - Tests

    func testAppShellStartsOnLibraryTab() throws {
        let environment = try makeEnvironment()

        XCTAssertEqual(environment.shell.startTab, .library)
        XCTAssertNil(environment.shell.workspace)
        XCTAssertNil(environment.shell.errorMessage)
        XCTAssertNotNil(environment.shell.library)
        XCTAssertNotNil(environment.shell.catalog)
        XCTAssertFalse(environment.shell.isLiveActive)
        XCTAssertTrue(environment.shell.importMenuEnabled)
        XCTAssertTrue(environment.shell.library?.rows.isEmpty ?? false)
    }

    func testOpenPlaylistDefaultsEditAndBackReturnsToCatalog() throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, _) = try makePlaylist(
            name: "Morning Class",
            trackID: track.id,
            in: environment
        )

        environment.shell.catalog?.open(playlistID: playlist.id)

        let workspace = try XCTUnwrap(environment.shell.workspace)
        XCTAssertEqual(workspace.playlistID, playlist.id)
        XCTAssertEqual(workspace.mode, .edit)
        XCTAssertEqual(environment.shell.startTab, .playlists)
        XCTAssertFalse(environment.shell.isLiveActive)

        environment.shell.closeWorkspace()

        XCTAssertNil(environment.shell.workspace)
        XCTAssertEqual(environment.shell.startTab, .playlists)
        XCTAssertFalse(environment.shell.isLiveActive)
        XCTAssertTrue(
            environment.shell.catalog?.cards.contains { $0.id == playlist.id } ?? false
        )
        XCTAssertTrue(environment.shell.library?.rows.contains { $0.id == track.id } ?? false)
    }

    func testEnteringLiveRecordsOnboardingEntryAndInjectedStore() throws {
        let environment = try makeEnvironment()
        XCTAssertTrue(environment.shell.onboarding === environment.onboarding)
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, _) = try makePlaylist(
            name: "First Class",
            trackID: track.id,
            in: environment
        )
        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        defer { environment.shell.closeWorkspace() }

        XCTAssertFalse(environment.onboarding.hasEnteredLive)

        workspace.requestMode(.live)
        XCTAssertEqual(workspace.mode, .live)
        XCTAssertTrue(environment.onboarding.hasEnteredLive)
        XCTAssertTrue(environment.shell.onboarding.hasEnteredLive)

        workspace.requestMode(.edit)
        XCTAssertTrue(environment.onboarding.hasEnteredLive)
    }

    func testLiveBackConfirmationRoutesThroughAppShellCloseWorkspace() throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, _) = try makePlaylist(
            name: "Live Back",
            trackID: track.id,
            in: environment
        )
        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        defer { environment.shell.closeWorkspace() }
        workspace.requestMode(.live)
        let live = try XCTUnwrap(workspace.liveViewModel)
        live.resume()
        XCTAssertEqual(live.state, .playing)

        workspace.requestLiveExit(.closeWorkspace)
        XCTAssertEqual(workspace.pendingLiveExitConfirmation, .closeWorkspace)
        XCTAssertNotNil(environment.shell.workspace)
        XCTAssertTrue(environment.shell.isLiveActive)

        workspace.confirmLiveExitConfirmation()
        XCTAssertNil(environment.shell.workspace)
        XCTAssertFalse(environment.shell.isLiveActive)
        XCTAssertNil(workspace.onRequestCloseWorkspace)
        XCTAssertGreaterThanOrEqual(environment.liveEngine.pauseCount, 1)
    }

    func testImportMenuDisabledWhileLiveActive() async throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, _) = try makePlaylist(
            name: "Live Safety",
            trackID: track.id,
            in: environment
        )
        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        defer { environment.shell.closeWorkspace() }

        XCTAssertTrue(environment.shell.importMenuEnabled)
        XCTAssertFalse(environment.shell.isLiveActive)

        workspace.requestMode(.live)
        XCTAssertEqual(workspace.mode, .live)
        XCTAssertNotNil(workspace.liveViewModel)
        XCTAssertTrue(environment.shell.isLiveActive)
        XCTAssertFalse(environment.shell.importMenuEnabled)

        let blockedSource = try copyFixture("tone.aiff", into: environment)
        let blockedSummary = await environment.shell.importFiles(
            [blockedSource],
            mode: .reference
        )
        XCTAssertTrue(blockedSummary.importedTrackIDs.isEmpty)
        XCTAssertEqual(
            try environment.libraryRepository.loadTracks(includeUnavailable: true).count,
            1
        )

        workspace.requestMode(.edit)
        XCTAssertEqual(workspace.mode, .edit)
        XCTAssertFalse(environment.shell.isLiveActive)
        XCTAssertTrue(environment.shell.importMenuEnabled)
        XCTAssertGreaterThanOrEqual(environment.liveEngine.pauseCount, 1)

        workspace.requestMode(.live)
        XCTAssertTrue(environment.shell.isLiveActive)
        environment.shell.closeWorkspace()
        XCTAssertNil(environment.shell.workspace)
        XCTAssertFalse(environment.shell.isLiveActive)
        XCTAssertTrue(environment.shell.importMenuEnabled)
        XCTAssertGreaterThanOrEqual(environment.liveEngine.pauseCount, 2)

        let allowedSummary = await environment.shell.importFiles(
            [blockedSource],
            mode: .reference
        )
        XCTAssertEqual(allowedSummary.importedTrackIDs.count, 1)
        environment.shell.analysisQueue?.waitUntilIdle()
        XCTAssertEqual(
            try environment.libraryRepository.loadTracks(includeUnavailable: true).count,
            2
        )
    }

    func testCatalogCreateStaysOnPlaylistsTab() throws {
        let environment = try makeEnvironment()
        environment.shell.startTab = .playlists
        let playlistID = try XCTUnwrap(environment.shell.catalog?.createPlaylist())
        XCTAssertNil(environment.shell.workspace)
        XCTAssertEqual(environment.shell.startTab, .playlists)
        XCTAssertEqual(environment.shell.catalog?.cards.first?.id, playlistID)
        XCTAssertEqual(environment.liveEngine.playCount, 0)
    }


    func testAppShellPublishesLiveMenuGatingChanges() throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, _) = try makePlaylist(
            name: "Menu Gating",
            trackID: track.id,
            in: environment
        )
        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        defer { environment.shell.closeWorkspace() }

        var changes = 0
        let cancellable = environment.shell.objectWillChange.sink { _ in
            changes += 1
        }
        defer { cancellable.cancel() }

        let beforeEnter = changes
        workspace.requestMode(.live)
        XCTAssertTrue(environment.shell.isLiveActive)
        XCTAssertFalse(environment.shell.importMenuEnabled)
        XCTAssertGreaterThan(
            changes,
            beforeEnter,
            "entering Live must invalidate shell observers/menu disabled state"
        )

        let beforeLeave = changes
        workspace.requestMode(.edit)
        XCTAssertFalse(environment.shell.isLiveActive)
        XCTAssertTrue(environment.shell.importMenuEnabled)
        XCTAssertGreaterThan(
            changes,
            beforeLeave,
            "leaving Live must invalidate shell observers/menu disabled state"
        )

        let beforeClose = changes
        workspace.requestMode(.live)
        environment.shell.closeWorkspace()
        XCTAssertFalse(environment.shell.isLiveActive)
        XCTAssertTrue(environment.shell.importMenuEnabled)
        XCTAssertGreaterThan(
            changes,
            beforeClose,
            "closing a Live workspace must invalidate shell observers"
        )
    }

    func testInspectorSegmentEditRefreshesOpenWorkspace() throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, entry) = try makePlaylist(
            name: "Shared Segments",
            trackID: track.id,
            in: environment
        )
        let unwrappedEntry = try XCTUnwrap(entry)
        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        workspace.selectEntry(id: unwrappedEntry.id)

        environment.shell.openTrackInspector(
            trackID: track.id,
            focus: .segments,
            openedFromPlaylist: true
        )
        let inspector = try XCTUnwrap(environment.shell.inspector)
        let added = inspector.addSegment(
            name: "Build",
            tag: .build,
            range: TimeRange(start: 0.02, end: 0.10)
        )
        XCTAssertTrue(added)
        let firstSegment = try XCTUnwrap(inspector.segments.first)
        XCTAssertEqual(workspace.snapshot.segmentsByTrack[track.id]?.map(\.id), [firstSegment.id])
        XCTAssertEqual(workspace.segments(for: unwrappedEntry.id).map(\.id), [firstSegment.id])
        let libraryRow = try XCTUnwrap(environment.shell.library?.rows.first { $0.id == track.id })
        XCTAssertEqual(libraryRow.segmentsCount, 1)

        // The onSegmentsChanged callback itself must refresh the open workspace
        // (not rely on a later onTracksChanged notification).
        let second = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.10,
            endSeconds: 0.20,
            name: "Drop",
            tag: .drop
        )
        var persisted = try environment.libraryRepository.loadSegments(trackID: track.id)
        persisted.append(second)
        try environment.libraryRepository.saveSegments(trackID: track.id, segments: persisted)
        inspector.onSegmentsChanged?(track.id, persisted)

        XCTAssertEqual(
            Set(workspace.snapshot.segmentsByTrack[track.id]?.map(\.id) ?? []),
            Set([firstSegment.id, second.id])
        )
        XCTAssertEqual(
            Set(workspace.segments(for: unwrappedEntry.id).map(\.id)),
            Set([firstSegment.id, second.id])
        )
        let refreshedRow = try XCTUnwrap(
            environment.shell.library?.rows.first { $0.id == track.id }
        )
        XCTAssertEqual(refreshedRow.segmentsCount, 2)
    }

    func testRelaunchRestoresHeldLivePausedWithoutAutoplay() throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, entry) = try makePlaylist(
            name: "Restore Class",
            trackID: track.id,
            in: environment
        )
        let unwrappedEntry = try XCTUnwrap(entry)

        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        workspace.requestMode(.live)
        let live = try XCTUnwrap(workspace.liveViewModel)
        live.resume()
        XCTAssertEqual(live.state, .playing)
        XCTAssertEqual(environment.liveEngine.playCount, 1)

        environment.liveEngine.currentItemIndex = 0
        environment.liveEngine.currentPositionSeconds = 0.12
        live.togglePlayPause()
        XCTAssertNotEqual(live.state, .playing)
        let saved = try XCTUnwrap(PlaybackJournal(store: environment.store).load())
        XCTAssertEqual(saved.playlistID, playlist.id)
        XCTAssertEqual(saved.entryID, unwrappedEntry.id)
        XCTAssertEqual(saved.effectivePositionSeconds ?? -1, 0.12, accuracy: 0.001)

        // Simulate a crash/quit: no explicit Back, so the journal stays.
        let relaunch = try makeEnvironment(store: environment.store, root: environment.root)
        defer { relaunch.shell.closeWorkspace() }
        environment.shell.closeWorkspace()

        XCTAssertEqual(relaunch.shell.startTab, .playlists)
        let restoredWorkspace = try XCTUnwrap(relaunch.shell.workspace)
        XCTAssertEqual(restoredWorkspace.playlistID, playlist.id)
        XCTAssertEqual(restoredWorkspace.mode, .live)
        let restoredLive = try XCTUnwrap(restoredWorkspace.liveViewModel)
        XCTAssertNotEqual(restoredLive.state, .playing)
        XCTAssertEqual(relaunch.liveEngine.playCount, 0, "relaunch must never autoplay")
        XCTAssertTrue(relaunch.liveEngine.startAtCalls.isEmpty)
        XCTAssertEqual(restoredLive.viewState.banner.kind, .restoredHold)
        XCTAssertTrue(restoredLive.viewState.banner.isAlarm)
        XCTAssertEqual(restoredLive.currentProgramEntryID, unwrappedEntry.id)
        XCTAssertEqual(restoredLive.currentEffectivePosition, 0.12, accuracy: 0.001)

        restoredLive.resume()
        XCTAssertEqual(relaunch.liveEngine.playCount, 1, "resume is explicit")
        XCTAssertEqual(restoredLive.state, .playing)
    }

    func testExplicitBackClearsJournalSoRelaunchOpensLibraryFresh() throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, _) = try makePlaylist(
            name: "Back Clears",
            trackID: track.id,
            in: environment
        )
        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        workspace.requestMode(.live)
        let live = try XCTUnwrap(workspace.liveViewModel)
        live.resume()
        live.togglePlayPause()
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertNotNil(try PlaybackJournal(store: environment.store).load())

        environment.shell.closeWorkspace()
        XCTAssertNil(try PlaybackJournal(store: environment.store).load())

        let relaunch = try makeEnvironment(store: environment.store, root: environment.root)
        defer { relaunch.shell.closeWorkspace() }
        XCTAssertEqual(relaunch.shell.startTab, .library)
        XCTAssertNil(relaunch.shell.workspace)
        XCTAssertEqual(relaunch.liveEngine.playCount, 0)
        XCTAssertTrue(relaunch.liveEngine.startAtCalls.isEmpty)
    }


    // MARK: - Final review fix-wave regressions

    func testLaunchReconcileFlagsDeletedSourceAndRestoreShowsPreflight() throws {
        let environment = try makeEnvironment()
        let trackA = try importFixture("tone.wav", into: environment)
        let trackBSource = try copyFixture("tone.aiff", into: environment)
        let trackB = try environment.importer.importFile(
            at: trackBSource,
            mode: .reference
        )
        let playlist = try environment.playlistRepository.createPlaylist(name: "Restore Missing")
        let entryA = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: trackA.id,
            role: .main,
            position: 0,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let entryB = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: trackB.id,
            role: .main,
            position: 1,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        try environment.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [entryA, entryB],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        workspace.requestMode(.live)
        let live = try XCTUnwrap(workspace.liveViewModel)
        live.resume()
        environment.liveEngine.currentItemIndex = 1
        environment.liveEngine.currentPositionSeconds = 0.5
        live.tick()
        live.togglePlayPause()
        XCTAssertNotEqual(live.state, .playing)
        let saved = try XCTUnwrap(PlaybackJournal(store: environment.store).load())
        XCTAssertEqual(saved.entryID, entryB.id)

        // Simulate the journaled Track's source vanishing before the next launch.
        try FileManager.default.removeItem(at: trackBSource)
        let relaunch = try makeEnvironment(store: environment.store, root: environment.root)
        defer { relaunch.shell.closeWorkspace() }
        environment.shell.closeWorkspace()

        let restoredWorkspace = try XCTUnwrap(relaunch.shell.workspace)
        XCTAssertEqual(restoredWorkspace.mode, .edit, "restore waits for explicit preflight")
        XCTAssertNil(restoredWorkspace.liveViewModel, "must not remap to the other entry")
        XCTAssertNotNil(restoredWorkspace.preflightDialog, "preflight lists the unavailable journaled entry")
        XCTAssertEqual(
            restoredWorkspace.preflight().unavailableEntryIDs,
            [entryB.id]
        )
        XCTAssertTrue(
            restoredWorkspace.tracklistSections
                .flatMap(\.rows)
                .first { $0.id == entryB.id }?
                .isUnavailable ?? false
        )
        XCTAssertNotNil(relaunch.shell.launchRestoreNotice)
        XCTAssertEqual(relaunch.liveEngine.playCount, 0)
        XCTAssertTrue(relaunch.liveEngine.startAtCalls.isEmpty)
        let libraryTrackB = try XCTUnwrap(
            try relaunch.libraryRepository.loadTrack(id: trackB.id)
        )
        XCTAssertEqual(libraryTrackB.status, .missing, "launch reconcile marks missing source")
        let catalogCard = try XCTUnwrap(relaunch.shell.catalog?.cards.first { $0.id == playlist.id })
        XCTAssertTrue(catalogCard.hasUnavailable)
    }

    func testLaunchJournalReadErrorSurfacesInShell() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        try store.dbWriter.write { db in
            try db.execute(sql: "DROP TABLE playback_state")
        }
        let environment = try makeEnvironment(store: store)
        XCTAssertNotNil(environment.shell.launchJournalError)
        XCTAssertTrue(
            environment.shell.launchJournalError?.lowercased().contains("journal") ?? false,
            environment.shell.launchJournalError ?? ""
        )
        XCTAssertEqual(environment.shell.startTab, .library)
        XCTAssertNil(environment.shell.workspace)
    }

    func testShellImportRefreshesOpenWorkspaceTrackCatalog() async throws {
        let environment = try makeEnvironment()
        let track = try importFixture("tone.wav", into: environment)
        let (playlist, _) = try makePlaylist(
            name: "Catalog Refresh",
            trackID: track.id,
            in: environment
        )
        environment.shell.catalog?.open(playlistID: playlist.id)
        let workspace = try XCTUnwrap(environment.shell.workspace)
        let newSource = try copyFixture("tone.aiff", into: environment)

        let summary = await environment.shell.importFiles([newSource], mode: .reference)
        XCTAssertEqual(summary.importedTrackIDs.count, 1)
        let importedID = try XCTUnwrap(summary.importedTrackIDs.first)
        XCTAssertNotNil(workspace.tracksByID[importedID])
    }

    func testScanSummaryRoutesToLibraryBanner() async throws {
        let environment = try makeEnvironment()
        let importedID = UUID()
        let summary = ImportSummary(
            importedTrackIDs: [importedID],
            undecodable: [
                (
                    URL(fileURLWithPath: "/tmp/clip.wav"),
                    "not a supported audio file"
                )
            ]
        )

        environment.shell.sourceFolderCoordinator?.onImportSummary?(summary)
        for _ in 0..<10 {
            await Task.yield()
        }

        XCTAssertEqual(environment.shell.lastImportSummary?.importedTrackIDs, [importedID])
        let librarySummary = try XCTUnwrap(environment.shell.library?.lastImportSummary)
        XCTAssertEqual(librarySummary.importedTrackIDs, [importedID])
        XCTAssertEqual(librarySummary.feedbackTitle, "Import finished with issues")
        XCTAssertEqual(
            librarySummary.feedbackLines,
            [
                "Added 1 Track.",
                "Could not import clip.wav: not a supported audio file"
            ]
        )
    }
}
