import XCTest
@testable import FitnessPlaylistApp

/// Live kiosk state machine tests. The controller owns audio interruption
/// semantics (Task 4); these tests pin the Live surface: held banners offer only
/// resume, end-of-program stops and holds, auto-advance is engine-native, the
/// unlock needs a >=1.2 s hold, a programless resume is a no-op, and the
/// program-elapsed math matches the Task 8 overlap timeline exactly.
@MainActor
final class LiveTests: XCTestCase {
    private let playlistID = UUID()
    private var liveViewModels: [LiveViewModel] = []

    override nonisolated func tearDown() {
        MainActor.assumeIsolated {
            for viewModel in liveViewModels { viewModel.deactivate() }
            liveViewModels.removeAll()
        }
        super.tearDown()
    }

    // MARK: - Fakes

    private final class FakeEngine: PlaybackControlling, PlaybackActivityReporting, VolumeControlling {
        var onInterruption: ((Interruption) -> Void)?
        var currentPositionSeconds: Double = 0
        var currentItemIndex: Int = 0
        var programDurationSeconds: Double = 0
        var isPlaying = false

        var events: [String] = []
        var playCount = 0
        var pauseCount = 0
        var loadCalls: [(program: [ResolvedItem], startAt: Int)] = []
        var jumpCalls: [Int] = []
        var restartCount = 0
        var startAtCalls: [(itemIndex: Int, positionSeconds: Double)] = []
        var masterGainCalls: [Double] = []
        var duckCalls: [Bool] = []

        func load(program: [ResolvedItem], startAt index: Int) {
            events.append("load")
            loadCalls.append((program, index))
            currentItemIndex = index
            currentPositionSeconds = 0
            isPlaying = false
        }

        func play() {
            events.append("play")
            playCount += 1
            isPlaying = true
        }

        func pause() {
            events.append("pause")
            pauseCount += 1
            isPlaying = false
        }

        func duck(_ on: Bool) {
            duckCalls.append(on)
        }

        func jumpToItem(_ index: Int) {
            events.append("jump")
            jumpCalls.append(index)
            currentItemIndex = index
            currentPositionSeconds = 0
        }

        func restartCurrentItem() {
            events.append("restart")
            restartCount += 1
            currentPositionSeconds = 0
        }

        func startAt(itemIndex: Int, positionSeconds: Double) {
            events.append("startAt")
            startAtCalls.append((itemIndex, positionSeconds))
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
            isPlaying = false
        }

        func setMasterGainDB(_ db: Double) {
            masterGainCalls.append(db)
        }

        func fire(_ interruption: Interruption) {
            onInterruption?(interruption)
        }

        func firstEventIndex(of name: String) -> Int? {
            events.firstIndex(of: name)
        }
    }

    private final class FakeSleep: LiveSleepAsserting {
        var beginCount = 0
        var endCount = 0
        func begin() { beginCount += 1 }
        func end() { endCount += 1 }
    }

    private struct FakeOutput: LiveOutputProviding {
        var info: LiveOutputInfo
        func currentOutput() -> LiveOutputInfo { info }
    }

    private final class TestClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
    }

    /// Journaling cadence is irrelevant here; a no-op clock keeps the tests
    /// free of real dispatch timers.
    private final class NoopClock: RecoveryClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) {}
        func stopTicking() {}
    }

    /// Drivable journaling clock: `advance` fires the controller tick once, so a
    /// test can prove the tick stops after completion.
    private final class ManualClock: RecoveryClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        private var handler: (() -> Void)?

        func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) {
            handler = tick
        }

        func stopTicking() {
            handler = nil
        }

        func advance(by seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
            handler?()
        }
    }

    // MARK: - Fixtures

    private func makeItem(
        durationSeconds: Double,
        transitionOutSeconds: Double = 0,
        segmentID: UUID? = nil,
        isSilence: Bool = false
    ) -> ResolvedItem {
        ResolvedItem(
            sourceItemID: UUID(),
            trackID: isSilence ? nil : UUID(),
            url: isSilence ? nil : URL(fileURLWithPath: "/tmp/live-fixture.wav"),
            isSilence: isSilence,
            durationSeconds: durationSeconds,
            inFrame: 0,
            outFrame: 0,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            transitionOutSeconds: transitionOutSeconds,
            gainDB: 0,
            segmentID: segmentID
        )
    }

    private func makeJournal() throws -> PlaybackJournal {
        PlaybackJournal(store: try LibraryStore.makeInMemoryForTesting())
    }

    private func makeViewModel(
        program: [ResolvedItem]?,
        engine: FakeEngine,
        journal: PlaybackJournal,
        controller: RecoveryController? = nil,
        sleep: FakeSleep = FakeSleep(),
        output: LiveOutputInfo = LiveOutputInfo(name: "System output", kind: .wired),
        clock: TestClock = TestClock()
    ) -> LiveViewModel {
        let recovery = controller ?? RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        let viewModel = LiveViewModel(
            controller: recovery,
            engine: engine,
            playlistID: playlistID,
            program: program,
            info: LiveProgramInfo(
                playlistName: "Morning Class",
                notes: "Warm up on beats",
                trackTitle: { _ in "Track" },
                segmentName: { _ in "Warmup" }
            ),
            outputProvider: FakeOutput(info: output),
            sleep: sleep,
            now: { clock.now }
        )
        liveViewModels.append(viewModel)
        return viewModel
    }

    // MARK: - Brief tests

    func testHeldBannerOffersOnlyResume() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(program: [makeItem(durationSeconds: 60)], engine: engine, journal: journal)
        viewModel.beginLive()
        XCTAssertEqual(viewModel.state, .playing)

        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 12
        engine.fire(.deviceChanged)
        viewModel.tick()

        guard case let .heldPaused(reason, snapshot) = viewModel.state else {
            return XCTFail("Expected heldPaused, got \(viewModel.state)")
        }
        XCTAssertTrue(reason.lowercased().contains("device"), reason)
        XCTAssertEqual(snapshot.positionSeconds, 12, accuracy: 0.000_001)
        XCTAssertTrue(viewModel.canResume)
        XCTAssertFalse(viewModel.canNext)
        XCTAssertFalse(viewModel.canRestart)
        XCTAssertFalse(viewModel.canDuck)
        XCTAssertFalse(viewModel.canChangeVolume)
        XCTAssertTrue(engine.jumpCalls.isEmpty, "held banner must not offer skip")
    }

    func testEndOfPlaylistStopsAndHolds() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: [makeItem(durationSeconds: 30), makeItem(durationSeconds: 60)],
            engine: engine,
            journal: journal
        )
        viewModel.beginLive()
        XCTAssertEqual(engine.playCount, 1)

        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 60
        engine.isPlaying = false
        viewModel.tick()

        XCTAssertEqual(viewModel.state, .complete)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
        XCTAssertEqual(engine.playCount, 1, "end of playlist must not loop or autoplay")
    }

    func testUnlockRequiresHold() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let clock = TestClock()
        let viewModel = makeViewModel(
            program: [makeItem(durationSeconds: 60)],
            engine: engine,
            journal: journal,
            clock: clock
        )
        var didUnlock = false
        viewModel.onUnlock = { didUnlock = true }

        viewModel.beginUnlockHold()
        clock.now = clock.now.addingTimeInterval(0.5)
        XCTAssertFalse(viewModel.continueUnlockHold(), "a tap shorter than 1.2 s must not unlock")
        XCTAssertFalse(didUnlock)

        viewModel.cancelUnlockHold()
        viewModel.beginUnlockHold()
        clock.now = clock.now.addingTimeInterval(1.3)
        XCTAssertTrue(viewModel.continueUnlockHold(), "a >=1.2 s hold must unlock")
        XCTAssertTrue(didUnlock)
    }

    func testAutoAdvanceUsesStoredTransitions() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let program = [
            makeItem(durationSeconds: 30, transitionOutSeconds: 4),
            makeItem(durationSeconds: 30)
        ]
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)
        viewModel.beginLive()

        XCTAssertEqual(engine.loadCalls.count, 1)
        XCTAssertEqual(engine.loadCalls.first?.program.first?.transitionOutSeconds, 4.0)

        // The engine advances on its own stored transitions; the VM must not
        // double-schedule a load/jump when the index moves.
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 5
        viewModel.tick()

        XCTAssertEqual(engine.loadCalls.count, 1)
        XCTAssertTrue(engine.jumpCalls.isEmpty)
        XCTAssertTrue(engine.startAtCalls.isEmpty)
        XCTAssertEqual(viewModel.state, .playing)
    }

    // MARK: - Resume requires a populated program (Task 4 carry)

    func testResumeWithoutProgramIsNoOpAndStaysHeld() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 20,
            inCrossfade: false,
            savedAt: Date()
        )
        journal.save(snapshot)
        let controller = RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        _ = controller.restoreHeldStateOnLaunch()

        let viewModel = makeViewModel(
            program: nil,
            engine: engine,
            journal: journal,
            controller: controller
        )
        viewModel.presentRestoredHold()

        guard case .heldPaused = viewModel.state else {
            return XCTFail("Expected heldPaused, got \(viewModel.state)")
        }
        viewModel.resume()

        guard case .heldPaused = viewModel.state else {
            return XCTFail("programless resume must stay held, got \(viewModel.state)")
        }
        XCTAssertTrue(engine.startAtCalls.isEmpty, "must not start audio without a program")
        XCTAssertEqual(engine.playCount, 0, "must never play without a program")
    }

    func testRestoredResumeRestoresBeforePlaying() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 20,
            inCrossfade: false,
            savedAt: Date()
        )
        journal.save(snapshot)
        let controller = RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        _ = controller.restoreHeldStateOnLaunch()

        let viewModel = makeViewModel(
            program: [makeItem(durationSeconds: 60)],
            engine: engine,
            journal: journal,
            controller: controller
        )
        viewModel.presentRestoredHold()
        viewModel.resume()

        XCTAssertEqual(viewModel.state, .playing)
        XCTAssertEqual(engine.playCount, 1)
        let firstStartAt = try XCTUnwrap(engine.firstEventIndex(of: "startAt"))
        let firstPlay = try XCTUnwrap(engine.firstEventIndex(of: "play"))
        XCTAssertLessThan(firstStartAt, firstPlay, "restore/startAt must precede play")
    }

    // MARK: - Exact program-elapsed math (Task 8 timeline)

    func testProgramElapsedWithoutOverlap() {
        let program = [
            makeItem(durationSeconds: 10),
            makeItem(durationSeconds: 20),
            makeItem(durationSeconds: 30)
        ]
        XCTAssertEqual(
            LiveTime.programElapsedSeconds(resolved: program, currentIndex: 1, localPosition: 5),
            15,
            accuracy: 0.000_001
        )
        XCTAssertEqual(LiveTime.programDurationSeconds(resolved: program), 60, accuracy: 0.000_001)
    }

    func testProgramElapsedDuringOverlap() {
        let program = [
            makeItem(durationSeconds: 30, transitionOutSeconds: 4),
            makeItem(durationSeconds: 30)
        ]
        // Item 1 starts at 26 s (30 - 4 s overlap). At 1.5 s into it the program
        // is 27.5 s elapsed; the overlap shrinks the class to 56 s.
        XCTAssertEqual(
            LiveTime.programElapsedSeconds(resolved: program, currentIndex: 1, localPosition: 1.5),
            27.5,
            accuracy: 0.000_001
        )
        XCTAssertEqual(LiveTime.programDurationSeconds(resolved: program), 56, accuracy: 0.000_001)
    }

    func testOverlapClampsToShorterIncomingItem() {
        let program = [
            makeItem(durationSeconds: 30, transitionOutSeconds: 10),
            makeItem(durationSeconds: 6)
        ]
        // clampTransition(10, 30, 6) = 6; item 1 starts at 24 s.
        XCTAssertEqual(
            LiveTime.programElapsedSeconds(resolved: program, currentIndex: 1, localPosition: 2),
            26,
            accuracy: 0.000_001
        )
        XCTAssertEqual(LiveTime.programDurationSeconds(resolved: program), 30, accuracy: 0.000_001)
    }

    func testSegmentWindowUsesSegmentIDGrouping() throws {
        let segmentID = UUID()
        let program = [
            makeItem(durationSeconds: 20, segmentID: segmentID),
            makeItem(durationSeconds: 10, segmentID: segmentID),
            makeItem(durationSeconds: 30, segmentID: segmentID, isSilence: true),
            makeItem(durationSeconds: 10)
        ]
        let window = try XCTUnwrap(
            LiveTime.segmentWindow(resolved: program, currentIndex: 1)
        )
        XCTAssertEqual(window.segmentID, segmentID)
        XCTAssertEqual(window.startSeconds, 0, accuracy: 0.000_001)
        XCTAssertEqual(window.durationSeconds, 60, accuracy: 0.000_001)

        let elapsed = LiveTime.programElapsedSeconds(resolved: program, currentIndex: 1, localPosition: 5)
        XCTAssertEqual(window.startSeconds + window.durationSeconds - elapsed, 35, accuracy: 0.000_001)
    }

    // MARK: - Supporting rulings

    func testDuckReleaseSurvivesHoldAndResume() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(program: [makeItem(durationSeconds: 60)], engine: engine, journal: journal)
        viewModel.beginLive()

        viewModel.duckHeld(true)
        XCTAssertEqual(engine.duckCalls, [true])

        engine.fire(.deviceChanged)
        viewModel.tick()
        XCTAssertTrue(viewModel.canResume)

        // Release arrives after the interruption flipped the VM to held; it must
        // still reach the engine so the -12 dB latch cannot survive.
        viewModel.duckHeld(false)
        XCTAssertEqual(engine.duckCalls.last, false)
        XCTAssertEqual(engine.duckCalls.filter { $0 }, [true])

        viewModel.resume()
        XCTAssertEqual(viewModel.state, .playing)
        XCTAssertEqual(engine.duckCalls.last, false, "resume must also unlatch duck")
    }

    func testCompleteStopsControllerJournalingAndStaysTerminal() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let clock = ManualClock()
        let controller = RecoveryController(engine: engine, journal: journal, clock: clock)
        let viewModel = makeViewModel(
            program: [makeItem(durationSeconds: 30)],
            engine: engine,
            journal: journal,
            controller: controller
        )
        viewModel.beginLive()

        let savesAtStart = journal.saveCount
        clock.advance(by: 0.25)
        XCTAssertGreaterThan(journal.saveCount, savesAtStart, "journaling is active while playing")

        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 30
        engine.isPlaying = false
        viewModel.tick()

        XCTAssertEqual(viewModel.state, .complete)
        XCTAssertNotEqual(controller.state, .playing, "completion pauses the controller")
        let savesAtComplete = journal.saveCount

        clock.advance(by: 1.0)
        viewModel.tick()
        XCTAssertEqual(viewModel.state, .complete, ".complete is terminal")
        XCTAssertEqual(journal.saveCount, savesAtComplete, "no journal snapshot after completion")
    }

    func testLaunchJournalErrorIsExposedTyped() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let journal = PlaybackJournal(store: store, assertOnError: false)
        try store.dbWriter.write { db in
            try db.execute(sql: "DROP TABLE playback_state")
        }
        let engine = FakeEngine()
        let controller = RecoveryController(engine: engine, journal: journal, clock: NoopClock())

        let snapshot = controller.restoreHeldStateOnLaunch()

        XCTAssertNil(snapshot)
        XCTAssertNotNil(controller.lastLaunchJournalError, "shell needs a typed launch journal error")
        guard case .heldPaused = controller.state else {
            return XCTFail("journal failure must publish a held state")
        }
    }

    func testSleepAssertionHeldThroughCompleteAndReleasedOnce() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let sleep = FakeSleep()
        let viewModel = makeViewModel(
            program: [makeItem(durationSeconds: 30)],
            engine: engine,
            journal: journal,
            sleep: sleep
        )
        viewModel.beginLive()
        XCTAssertEqual(sleep.beginCount, 1)

        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 30
        engine.isPlaying = false
        viewModel.tick()
        XCTAssertEqual(viewModel.state, .complete)
        XCTAssertEqual(sleep.endCount, 0, "sleep stays asserted through the complete banner")

        viewModel.deactivate()
        viewModel.deactivate()
        XCTAssertEqual(sleep.endCount, 1, "release exactly once")
    }

    func testWirelessOutputWarnsWithoutBlocking() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: [makeItem(durationSeconds: 30)],
            engine: engine,
            journal: journal,
            output: LiveOutputInfo(name: "AirPods Pro", kind: .bluetooth)
        )
        viewModel.beginLive()

        XCTAssertTrue(viewModel.output.isWireless)
        XCTAssertEqual(viewModel.output.latencyClass, "wireless — latency")
        XCTAssertEqual(engine.playCount, 1, "wireless output must never block")
    }

    func testVolumeClampsToUnityAndDuckRoutesToEngine() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(program: [makeItem(durationSeconds: 30)], engine: engine, journal: journal)
        viewModel.beginLive()

        viewModel.setVolume(6)
        XCTAssertEqual(engine.masterGainCalls.last, 0.0, "master is attenuation-only; positive clamps to unity")
        viewModel.setVolume(-12)
        XCTAssertEqual(engine.masterGainCalls.last, -12.0)

        viewModel.duckHeld(true)
        viewModel.duckHeld(false)
        XCTAssertEqual(engine.duckCalls, [true, false])
    }
}
