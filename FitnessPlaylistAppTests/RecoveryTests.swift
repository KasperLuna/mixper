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
        var onStartAt: (() -> Void)?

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
            onStartAt?()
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


    private func makeChunk(
        sourceItemID: UUID,
        inFrame: Int64,
        outFrame: Int64,
        sampleRate: Double = 100,
        transitionOutSeconds: Double = 0
    ) -> ResolvedItem {
        ResolvedItem(
            sourceItemID: sourceItemID,
            trackID: UUID(),
            url: URL(fileURLWithPath: "/dev/null"),
            isSilence: false,
            durationSeconds: Double(outFrame - inFrame) / sampleRate,
            inFrame: inFrame,
            outFrame: outFrame,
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
        XCTAssertNotNil(controller.lastLaunchJournalError)
        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.lowercased().contains("journal"), held.reason)
        XCTAssertEqual(engine.playCount, 0)
    }

    // MARK: - Logical entry / effective journal

    func testJournalRestoresLogicalEntryEffectivePositionPaused() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let entryA = UUID()
        let entryB = UUID()
        let program = [
            makeChunk(sourceItemID: entryA, inFrame: 0, outFrame: 1_000),
            makeChunk(sourceItemID: entryB, inFrame: 2_000, outFrame: 2_500),
            makeChunk(sourceItemID: entryB, inFrame: 3_000, outFrame: 4_500)
        ]
        // entryB effective position 8 = chunk 1 (5 s) + 3 s into chunk 2.
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 0,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entryB,
            effectivePositionSeconds: 8,
            sourcePositionSeconds: 38
        )
        journal.save(snapshot)

        let controller = makeController(engine: engine, journal: journal)
        let restored = controller.restoreHeldStateOnLaunch()
        XCTAssertEqual(restored, snapshot)
        controller.restore(snapshot: snapshot, program: program)

        XCTAssertEqual(engine.startAtCalls.count, 1)
        XCTAssertEqual(engine.startAtCalls.first?.itemIndex, 2)
        XCTAssertEqual(engine.startAtCalls.first?.positionSeconds ?? -1, 3, accuracy: 1e-9)
        XCTAssertEqual(engine.playCount, 0, "restore resumes paused")
        _ = try XCTUnwrap(heldState(controller.state))
    }

    func testRelaunchNeverAutoPlays() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let entry = UUID()
        let program = [makeChunk(sourceItemID: entry, inFrame: 0, outFrame: 6_000)]
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 12,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entry,
            effectivePositionSeconds: 12,
            sourcePositionSeconds: 12
        )
        journal.save(snapshot)

        let controller = makeController(engine: engine, journal: journal)
        let restored = controller.restoreHeldStateOnLaunch()
        XCTAssertEqual(restored, snapshot)
        XCTAssertEqual(engine.playCount, 0)
        XCTAssertTrue(engine.startAtCalls.isEmpty)

        controller.restore(snapshot: snapshot, program: program)
        XCTAssertEqual(engine.playCount, 0, "relaunch restore must never play")
        XCTAssertEqual(engine.startAtCalls.count, 1)
        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.lowercased().contains("paused"), held.reason)
    }

    func testJournalAfterCutShiftMapsToSourceCorrectly() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let clock = FakeClock()
        let entry = UUID()
        let program = [
            makeChunk(sourceItemID: entry, inFrame: 0, outFrame: 1_000),
            makeChunk(sourceItemID: entry, inFrame: 2_000, outFrame: 6_000)
        ]
        let controller = makeController(engine: engine, journal: journal, clock: clock)
        controller.beginLive(playlistID: playlistID, program: program, startAt: 0)

        // 15 s into the post-cut chunk (source 20–60) = entry effective 25,
        // source 35 s.
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 15
        clock.advance(by: 0.25)

        let saved = try XCTUnwrap(journal.load())
        XCTAssertEqual(saved.itemIndex, 1)
        XCTAssertEqual(saved.positionSeconds, 15, accuracy: 1e-9)
        XCTAssertEqual(saved.entryID, entry)
        XCTAssertEqual(saved.effectivePositionSeconds ?? -1, 25, accuracy: 1e-9)
        XCTAssertEqual(saved.sourcePositionSeconds ?? -1, 35, accuracy: 1e-9)

        let relaunchEngine = FakePlaybackEngine()
        let relaunch = makeController(engine: relaunchEngine, journal: journal)
        let snapshot = try XCTUnwrap(relaunch.restoreHeldStateOnLaunch())
        relaunch.restore(snapshot: snapshot, program: program)

        XCTAssertEqual(relaunchEngine.playCount, 0)
        XCTAssertEqual(relaunchEngine.startAtCalls.count, 1)
        XCTAssertEqual(relaunchEngine.startAtCalls.first?.itemIndex, 1)
        XCTAssertEqual(relaunchEngine.startAtCalls.first?.positionSeconds ?? -1, 15, accuracy: 1e-9)
    }

    // MARK: - Review fix regressions

    func testRestoreReturnsFalseWhenStartAtInterrupts() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let entry = UUID()
        let trackID = UUID()
        let program = [
            ResolvedItem(
                sourceItemID: entry,
                trackID: trackID,
                url: URL(fileURLWithPath: "/dev/null"),
                isSilence: false,
                durationSeconds: 30,
                inFrame: 0,
                outFrame: 3_000,
                fadeInSeconds: 0,
                fadeOutSeconds: 0,
                transitionOutSeconds: 0,
                gainDB: 0,
                segmentID: nil
            )
        ]
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 10,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entry,
            effectivePositionSeconds: 10,
            sourcePositionSeconds: 10
        )
        journal.save(snapshot)
        let controller = makeController(engine: engine, journal: journal)
        _ = controller.restoreHeldStateOnLaunch()
        engine.onStartAt = {
            engine.fire(.fileMissing(trackID: trackID))
        }

        let restored = controller.restore(snapshot: snapshot, program: program)

        XCTAssertFalse(restored)
        XCTAssertEqual(engine.playCount, 0)
        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.lowercased().contains("missing"), held.reason)
    }

    func testHoldReasonsUseEffectiveTimeAfterCut() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let clock = FakeClock()
        let entry = UUID()
        let program = [
            makeChunk(sourceItemID: entry, inFrame: 0, outFrame: 1_000),
            makeChunk(sourceItemID: entry, inFrame: 2_000, outFrame: 6_000)
        ]
        let controller = makeController(engine: engine, journal: journal, clock: clock)
        controller.beginLive(playlistID: playlistID, program: program, startAt: 0)

        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 15
        controller.pause()
        var held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.contains("0:25"), held.reason)
        XCTAssertFalse(held.reason.contains("0:15"), held.reason)

        controller.resumeFromHold()
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 15
        engine.fire(.deviceChanged)
        held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.contains("0:25"), held.reason)
        XCTAssertFalse(held.reason.contains("0:15"), held.reason)
    }


    // MARK: - Final review fix-wave regressions

    func testRestoreNamesOutputDeviceOnDeviceChange() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let controller = RecoveryController(
            engine: engine,
            journal: journal,
            clock: FakeClock(),
            outputName: { "Studio Monitors" }
        )
        controller.beginLive(
            playlistID: playlistID,
            program: [makeItem(durationSeconds: 30)],
            startAt: 0
        )
        engine.currentPositionSeconds = 7
        engine.fire(.deviceChanged)

        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.contains("Studio Monitors"), held.reason)
        XCTAssertTrue(held.reason.contains("0:07"), held.reason)
    }

    func testJournalRestoreAtChunkBoundarySelectsNextChunkZero() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let entry = UUID()
        let program = [
            makeChunk(sourceItemID: entry, inFrame: 0, outFrame: 500),
            makeChunk(sourceItemID: entry, inFrame: 1_000, outFrame: 1_500)
        ]
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 0,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entry,
            effectivePositionSeconds: 5,
            sourcePositionSeconds: 5
        )
        journal.save(snapshot)
        let controller = makeController(engine: engine, journal: journal)
        _ = controller.restoreHeldStateOnLaunch()
        controller.restore(snapshot: snapshot, program: program)

        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 1)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 0, accuracy: 1e-9)
    }

    func testRestoreMissingJournaledEntryDoesNotRemapToArbitraryItem() throws {
        let engine = FakePlaybackEngine()
        let (journal, _) = try makeJournal()
        let entryA = UUID()
        let entryB = UUID()
        let entryC = UUID()
        let program = [
            makeChunk(sourceItemID: entryA, inFrame: 0, outFrame: 1_000),
            makeChunk(sourceItemID: entryC, inFrame: 1_000, outFrame: 2_000)
        ]
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 4,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entryB,
            effectivePositionSeconds: 4,
            sourcePositionSeconds: 4
        )
        journal.save(snapshot)
        let controller = makeController(engine: engine, journal: journal)
        _ = controller.restoreHeldStateOnLaunch()
        let restored = controller.restore(snapshot: snapshot, program: program)

        XCTAssertFalse(restored)
        XCTAssertTrue(engine.startAtCalls.isEmpty, "must not start the wrong Track")
        XCTAssertEqual(engine.playCount, 0)
        XCTAssertTrue(controller.holdAlarm)
        let held = try XCTUnwrap(heldState(controller.state))
        XCTAssertTrue(held.reason.lowercased().contains("available"), held.reason)
    }
}
