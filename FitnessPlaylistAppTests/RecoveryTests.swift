import XCTest
@testable import FitnessPlaylistApp

final class RecoveryTests: XCTestCase {
    private let playlistID = UUID()

    // MARK: - Fake engine (no audio hardware)

    private final class FakePlaybackEngine: PlaybackControlling {
        var onInterruption: ((Interruption) -> Void)?
        var currentPositionSeconds: Double = 0
        var currentItemIndex: Int = 0
        var programDurationSeconds: Double = 0

        var playCount = 0
        var pauseCount = 0
        var startAtCalls: [(itemIndex: Int, positionSeconds: Double)] = []
        var loadedPrograms: [[ResolvedItem]] = []
        var isPlaying = false

        func load(program: [ResolvedItem], startAt index: Int) {
            loadedPrograms.append(program)
            currentItemIndex = index
            currentPositionSeconds = 0
        }

        func play() {
            playCount += 1
            isPlaying = true
        }

        func pause() {
            pauseCount += 1
            isPlaying = false
        }

        func duck(_ on: Bool) {}

        func jumpToItem(_ index: Int) {
            currentItemIndex = index
            currentPositionSeconds = 0
        }

        func restartCurrentItem() {}

        func startAt(itemIndex: Int, positionSeconds: Double) {
            startAtCalls.append((itemIndex, positionSeconds))
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
            isPlaying = false
        }

        func fire(_ interruption: Interruption) {
            onInterruption?(interruption)
        }
    }

    // MARK: - Fake clock

    private final class FakeClock: RecoveryClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        private var interval: TimeInterval = 0
        private var handler: (() -> Void)?
        private var accumulated: TimeInterval = 0

        func startTicking(every interval: TimeInterval, _ handler: @escaping () -> Void) {
            self.interval = interval
            self.handler = handler
            accumulated = 0
        }

        func stopTicking() {
            handler = nil
        }

        func advance(by seconds: TimeInterval) {
            guard let handler else { return }
            accumulated += seconds
            while accumulated >= interval {
                accumulated -= interval
                now = now.addingTimeInterval(interval)
                handler()
            }
        }
    }

    // MARK: - Harness

    private func makeItem(
        durationSeconds: Double,
        transitionOutSeconds: Double = 0
    ) -> ResolvedItem {
        ResolvedItem(
            sourceItemID: UUID(),
            trackID: UUID(),
            url: URL(fileURLWithPath: "/dev/null"),
            isSilence: false,
            durationSeconds: durationSeconds,
            inFrame: 0,
            outFrame: 0,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            transitionOutSeconds: transitionOutSeconds,
            gainDB: 0,
            segmentID: nil
        )
    }

    private func makeController(
        engine: FakePlaybackEngine,
        journal: PlaybackJournal,
        clock: FakeClock = FakeClock(),
        trackName: @escaping (UUID) -> String? = { _ in nil }
    ) -> RecoveryController {
        RecoveryController(
            engine: engine,
            journal: journal,
            clock: clock,
            trackName: trackName
        )
    }

    private func makeJournal(
        assertOnError: Bool = true
    ) throws -> (journal: PlaybackJournal, store: LibraryStore) {
        let store = try LibraryStore.makeInMemoryForTesting()
        return (PlaybackJournal(store: store, assertOnError: assertOnError), store)
    }

    private func heldState(
        _ state: RecoveryState,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> (reason: String, snapshot: PlaybackSnapshot)? {
        guard case let .heldPaused(reason, snapshot) = state else {
            XCTFail("Expected heldPaused, got \(state)", file: file, line: line)
            return nil
        }
        return (reason, snapshot)
    }

    // MARK: - Tests

    func testDeviceChangeHoldsPausedAtPosition() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let controller = makeController(engine: engine, journal: journal)
        controller.beginLive(
            playlistID: playlistID,
            program: [makeItem(durationSeconds: 30), makeItem(durationSeconds: 30)],
            startAt: 0
        )
        let playsBeforeInterruption = engine.playCount

        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 61.5
        engine.fire(.deviceChanged)

        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.lowercased().contains("device"), held.reason)
        XCTAssertEqual(held.snapshot.itemIndex, 1)
        XCTAssertEqual(held.snapshot.positionSeconds, 61.5, accuracy: 0.000_001)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
        XCTAssertEqual(engine.playCount, playsBeforeInterruption, "interruption must never issue play()")
    }

    func testMidCrossfadeRestoresEarlierTrackAtCrossfadeStart() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let clock = FakeClock()
        let controller = makeController(engine: engine, journal: journal, clock: clock)
        let program = [
            makeItem(durationSeconds: 30, transitionOutSeconds: 4),
            makeItem(durationSeconds: 30, transitionOutSeconds: 4),
            makeItem(durationSeconds: 30)
        ]
        controller.beginLive(playlistID: playlistID, program: program, startAt: 1)

        // 1.5 s into the incoming item, still inside the 4 s overlap.
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 1.5
        engine.fire(.deviceChanged)

        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.snapshot.inCrossfade)
        XCTAssertEqual(held.snapshot.itemIndex, 1)
        XCTAssertEqual(held.snapshot.positionSeconds, 1.5, accuracy: 0.000_001)

        controller.resumeFromHold()

        XCTAssertEqual(engine.startAtCalls.count, 1)
        XCTAssertEqual(engine.startAtCalls.first?.itemIndex, 0)
        XCTAssertEqual(engine.startAtCalls.first?.positionSeconds ?? -1, 26, accuracy: 0.000_001)
        XCTAssertEqual(controller.state, .playing)
    }

    func testMissingFileMidClassNeverSkips() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let missingTrack = UUID()
        let controller = makeController(
            engine: engine,
            journal: journal,
            trackName: { id in id == missingTrack ? "Sunrise Sprint" : nil }
        )
        controller.beginLive(
            playlistID: playlistID,
            program: [makeItem(durationSeconds: 30), makeItem(durationSeconds: 30)],
            startAt: 0
        )
        let playsBefore = engine.playCount
        let startsBefore = engine.startAtCalls.count

        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 10
        engine.fire(.fileMissing(trackID: missingTrack))

        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.contains("Sunrise Sprint"), held.reason)
        XCTAssertEqual(held.snapshot.itemIndex, 0)
        XCTAssertEqual(engine.startAtCalls.count, startsBefore, "must not start the next item")
        XCTAssertEqual(engine.playCount, playsBefore, "must not resume audio")
    }

    func testResumeFromHoldIsNoOpWhilePlaying() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let controller = makeController(engine: engine, journal: journal)
        controller.beginLive(
            playlistID: playlistID,
            program: [makeItem(durationSeconds: 30)],
            startAt: 0
        )
        let plays = engine.playCount
        let starts = engine.startAtCalls.count

        controller.resumeFromHold()

        XCTAssertEqual(controller.state, .playing)
        XCTAssertEqual(engine.playCount, plays)
        XCTAssertEqual(engine.startAtCalls.count, starts)
    }

    func testJournalLossBound() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let clock = FakeClock()
        let controller = makeController(engine: engine, journal: journal, clock: clock)
        controller.beginLive(
            playlistID: playlistID,
            program: [makeItem(durationSeconds: 60)],
            startAt: 0
        )

        // 5 s of playback, journal ticks every 250 ms.
        for step in 1...20 {
            engine.currentPositionSeconds = Double(step) * 0.25
            clock.advance(by: 0.25)
        }

        let saved = try XCTUnwrap(journal.load())
        XCTAssertEqual(saved.itemIndex, 0)
        XCTAssertLessThanOrEqual(abs(saved.positionSeconds - 5.0), 1.0)
    }

    func testJournalSaveFailureHoldsPausedAndNamesJournal() throws {
        let engine = FakePlaybackEngine()
        let (journal, store) = try makeJournal(assertOnError: false)
        let clock = FakeClock()
        let controller = makeController(engine: engine, journal: journal, clock: clock)
        controller.beginLive(
            playlistID: playlistID,
            program: [makeItem(durationSeconds: 60)],
            startAt: 0
        )
        XCTAssertEqual(controller.state, .playing)

        try store.dbWriter.write { db in
            try db.execute(sql: "DROP TABLE playback_state")
        }

        engine.currentPositionSeconds = 12
        clock.advance(by: 0.25)

        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.lowercased().contains("journal"), held.reason)
        XCTAssertEqual(held.snapshot.positionSeconds, 12, accuracy: 0.000_001)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
    }

    func testRestoreHeldStateOnLaunchReturnsSnapshotWithoutAudio() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 1,
            positionSeconds: 100,
            inCrossfade: false,
            savedAt: Date()
        )
        journal.save(snapshot)
        let controller = makeController(engine: engine, journal: journal)

        let returned = controller.restoreHeldStateOnLaunch()

        XCTAssertEqual(returned, snapshot)
        _ = try XCTUnwrap(heldState(controller.state))
        XCTAssertEqual(engine.playCount, 0, "relaunch must never start audio")
        XCTAssertTrue(engine.startAtCalls.isEmpty)
    }

    func testRestoreAppliesCrossfadePointPaused() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 1,
            positionSeconds: 0.5,
            inCrossfade: true,
            savedAt: Date()
        )
        journal.save(snapshot)
        let controller = makeController(engine: engine, journal: journal)
        _ = controller.restoreHeldStateOnLaunch()

        controller.restore(
            snapshot: snapshot,
            program: [
                makeItem(durationSeconds: 30, transitionOutSeconds: 4),
                makeItem(durationSeconds: 30)
            ]
        )

        XCTAssertEqual(engine.startAtCalls.count, 1)
        XCTAssertEqual(engine.startAtCalls.first?.itemIndex, 0)
        XCTAssertEqual(engine.startAtCalls.first?.positionSeconds ?? -1, 26, accuracy: 0.000_001)
        XCTAssertEqual(engine.playCount, 0, "restore loads paused, never plays")
        _ = try XCTUnwrap(heldState(controller.state))
    }

    func testJournalLoadFailureSurfacesHeldStateNotSilence() throws {
        let engine = FakePlaybackEngine()
        let (journal, store) = try makeJournal(assertOnError: false)
        try store.dbWriter.write { db in
            try db.execute(sql: "DROP TABLE playback_state")
        }
        let controller = makeController(engine: engine, journal: journal)

        let returned = controller.restoreHeldStateOnLaunch()

        XCTAssertNil(returned)
        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.lowercased().contains("journal"), held.reason)
        XCTAssertEqual(engine.playCount, 0)
    }
}
