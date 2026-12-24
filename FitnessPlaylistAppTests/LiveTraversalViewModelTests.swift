import XCTest
@testable import FitnessPlaylistApp

/// Live traversal state + auto-follow tests. These pin the VM's view of the
/// whole-class plan: the current entry/source position, active/next cue, next
/// song skipping silence, held-snapshot traversal, and the 8 s manual-scroll
/// follow pause.
@MainActor
final class LiveTraversalViewModelTests: XCTestCase {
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

        var playCount = 0
        var pauseCount = 0
        var jumpCalls: [Int] = []
        var restartCount = 0
        var startAtCalls: [(itemIndex: Int, positionSeconds: Double)] = []
        var masterGainCalls: [Double] = []
        var duckCalls: [Bool] = []

        func load(program: [ResolvedItem], startAt index: Int) {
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
            jumpCalls.append(index)
            currentItemIndex = index
            currentPositionSeconds = 0
        }

        func restartCurrentItem() {
            restartCount += 1
            currentPositionSeconds = 0
        }

        func startAt(itemIndex: Int, positionSeconds: Double) {
            startAtCalls.append((itemIndex, positionSeconds))
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
            isPlaying = false
        }

        func setMasterGainDB(_ db: Double) {
            masterGainCalls.append(db)
        }
    }

    private final class NoopClock: RecoveryClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) {}
        func stopTicking() {}
    }

    private final class TestClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
    }

    // MARK: - Fixtures

    private func makeTrack(id: UUID, title: String, sampleRate: Double = 100) -> Track {
        let url = URL(fileURLWithPath: "/tmp/\(id.uuidString).wav")
        return Track(
            id: id,
            contentSHA256: id.uuidString,
            title: title,
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: 100_000,
            sampleRate: sampleRate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: .present,
            missingSince: nil,
            importedAt: Date(timeIntervalSinceReferenceDate: 0),
            bpmTag: nil
        )
    }

    private func makeItem(
        sourceItemID: UUID = UUID(),
        trackID: UUID?,
        isSilence: Bool = false,
        durationSeconds: Double,
        inFrame: Int64 = 0,
        outFrame: Int64? = nil,
        segmentID: UUID? = nil
    ) -> ResolvedItem {
        ResolvedItem(
            sourceItemID: sourceItemID,
            trackID: trackID,
            url: isSilence ? nil : URL(fileURLWithPath: "/tmp/live-traversal.wav"),
            isSilence: isSilence,
            durationSeconds: durationSeconds,
            inFrame: inFrame,
            outFrame: outFrame ?? Int64(durationSeconds * 100),
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            transitionOutSeconds: 0,
            gainDB: 0,
            segmentID: segmentID
        )
    }

    private func makeSection(
        id: UUID = UUID(),
        itemID: UUID,
        start: Double,
        end: Double? = nil,
        tag: CueTag = .none,
        note: String = ""
    ) -> SongSection {
        SongSection(
            id: id,
            playlistItemID: itemID,
            startSeconds: start,
            endSeconds: end,
            tag: tag,
            note: note
        )
    }

    private func makeJournal() throws -> PlaybackJournal {
        PlaybackJournal(store: try LibraryStore.makeInMemoryForTesting())
    }

    private func makeViewModel(
        program: [ResolvedItem]?,
        traversal: LiveTraversal = .empty,
        tracks: [UUID: Track] = [:],
        engine: FakeEngine,
        journal: PlaybackJournal,
        controller: RecoveryController? = nil,
        clock: TestClock = TestClock()
    ) -> LiveViewModel {
        let titles = Dictionary(uniqueKeysWithValues: tracks.values.map { ($0.id, $0.title) })
        let recovery = controller ?? RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        let viewModel = LiveViewModel(
            controller: recovery,
            engine: engine,
            playlistID: playlistID,
            program: program,
            info: LiveProgramInfo(
                playlistName: "Morning Class",
                notes: "",
                trackTitle: { titles[$0] },
                segmentName: { _ in nil },
                traversal: traversal
            ),
            outputProvider: FakeOutput(info: LiveOutputInfo(name: "System output", kind: .wired)),
            sleep: FakeSleep(),
            now: { clock.now }
        )
        liveViewModels.append(viewModel)
        return viewModel
    }

    private struct FakeOutput: LiveOutputProviding {
        var info: LiveOutputInfo
        func currentOutput() -> LiveOutputInfo { info }
    }

    private final class FakeSleep: LiveSleepAsserting {
        func begin() {}
        func end() {}
    }

    // MARK: - Tests

    func testTraversalStateUpdatesFromCurrentItemAndCue() throws {
        let item1 = UUID()
        let item2 = UUID()
        let track1ID = UUID()
        let track2ID = UUID()
        let track1 = makeTrack(id: track1ID, title: "Warmup")
        let track2 = makeTrack(id: track2ID, title: "Cooldown")
        let program = [
            makeItem(sourceItemID: item1, trackID: track1ID, durationSeconds: 60),
            makeItem(sourceItemID: item2, trackID: track2ID, durationSeconds: 60)
        ]
        let cue1 = makeSection(itemID: item1, start: 10, end: 20, tag: .build, note: "Lift")
        let cue2 = makeSection(itemID: item1, start: 50, end: 55, tag: .drop, note: "Peak")
        let traversal = LiveTraversal.make(
            program: program,
            tracks: [track1ID: track1, track2ID: track2],
            details: [:],
            sections: [item1: [cue1, cue2]],
            segmentNames: [:]
        )

        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: program,
            traversal: traversal,
            tracks: [track1ID: track1, track2ID: track2],
            engine: engine,
            journal: journal
        )
        viewModel.beginLive()
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 15
        viewModel.tick()

        XCTAssertEqual(viewModel.currentEntryIndex, 0)
        XCTAssertEqual(viewModel.currentSourceSeconds, 15, accuracy: 0.000_001)
        XCTAssertEqual(viewModel.activeCueID, cue1.id)
        XCTAssertEqual(viewModel.nextCue?.id, cue2.id)
        XCTAssertEqual(viewModel.nextSongTitle, "Cooldown")
        XCTAssertEqual(viewModel.entries, traversal.entries)

        engine.currentPositionSeconds = 55
        viewModel.tick()
        XCTAssertNil(viewModel.activeCueID)
        XCTAssertNil(viewModel.nextCue)
        XCTAssertEqual(viewModel.nextSongTitle, "Cooldown")
    }

    func testHeldSnapshotDrivesTraversalCue() throws {
        let itemID = UUID()
        let trackID = UUID()
        let track = makeTrack(id: trackID, title: "Warmup")
        let program = [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 60)]
        let activeCue = makeSection(itemID: itemID, start: 15, end: 30, tag: .steady, note: "Hold")
        let nextCue = makeSection(itemID: itemID, start: 40, end: 50, tag: .drop, note: "Peak")
        let traversal = LiveTraversal.make(
            program: program,
            tracks: [trackID: track],
            details: [:],
            sections: [itemID: [activeCue, nextCue]],
            segmentNames: [:]
        )

        let engine = FakeEngine()
        let journal = try makeJournal()
        journal.save(PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 20,
            inCrossfade: false,
            savedAt: Date()
        ))
        let controller = RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        _ = controller.restoreHeldStateOnLaunch()

        let viewModel = makeViewModel(
            program: program,
            traversal: traversal,
            tracks: [trackID: track],
            engine: engine,
            journal: journal,
            controller: controller
        )
        viewModel.presentRestoredHold()

        guard case .heldPaused = viewModel.state else {
            return XCTFail("Expected heldPaused, got \(viewModel.state)")
        }
        XCTAssertEqual(viewModel.currentEntryIndex, 0)
        XCTAssertEqual(viewModel.currentSourceSeconds, 20, accuracy: 0.000_001)
        XCTAssertEqual(viewModel.activeCueID, activeCue.id)
        XCTAssertEqual(viewModel.nextCue?.id, nextCue.id)
        XCTAssertEqual(engine.playCount, 0, "presenting a held snapshot must not start audio")
    }

    func testNextSongSkipsSilenceEntry() throws {
        let itemA = UUID()
        let itemSilence = UUID()
        let itemB = UUID()
        let trackAID = UUID()
        let trackBID = UUID()
        let trackA = makeTrack(id: trackAID, title: "Track A")
        let trackB = makeTrack(id: trackBID, title: "Track B")
        let program = [
            makeItem(sourceItemID: itemA, trackID: trackAID, durationSeconds: 30),
            makeItem(sourceItemID: itemSilence, trackID: nil, isSilence: true, durationSeconds: 10),
            makeItem(sourceItemID: itemB, trackID: trackBID, durationSeconds: 30)
        ]
        let traversal = LiveTraversal.make(
            program: program,
            tracks: [trackAID: trackA, trackBID: trackB],
            details: [:],
            sections: [:],
            segmentNames: [:]
        )
        XCTAssertEqual(traversal.entries.count, 3)
        XCTAssertTrue(traversal.entries[1].isSilence)

        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: program,
            traversal: traversal,
            tracks: [trackAID: trackA, trackBID: trackB],
            engine: engine,
            journal: journal
        )
        viewModel.beginLive()
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 5
        viewModel.tick()

        XCTAssertEqual(viewModel.nextSongTitle, "Track B")
    }

    func testManualScrollPausesFollowForEightSeconds() throws {
        let itemID = UUID()
        let trackID = UUID()
        let track = makeTrack(id: trackID, title: "Warmup")
        let program = [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 60)]
        let traversal = LiveTraversal.make(
            program: program,
            tracks: [trackID: track],
            details: [:],
            sections: [:],
            segmentNames: [:]
        )

        let engine = FakeEngine()
        let journal = try makeJournal()
        let clock = TestClock()
        let viewModel = makeViewModel(
            program: program,
            traversal: traversal,
            tracks: [trackID: track],
            engine: engine,
            journal: journal,
            clock: clock
        )
        viewModel.beginLive()
        viewModel.tick()
        XCTAssertTrue(viewModel.autoFollowActive)

        viewModel.noteManualScroll()
        XCTAssertFalse(viewModel.autoFollowActive)

        clock.now = clock.now.addingTimeInterval(7)
        viewModel.tick()
        XCTAssertFalse(viewModel.autoFollowActive, "7 s after a manual scroll must still be paused")

        clock.now = clock.now.addingTimeInterval(1.01)
        viewModel.tick()
        XCTAssertTrue(viewModel.autoFollowActive, "follow resumes after 8 s")

        viewModel.noteManualScroll()
        clock.now = clock.now.addingTimeInterval(5)
        viewModel.tick()
        XCTAssertFalse(viewModel.autoFollowActive)

        viewModel.noteManualScroll()
        clock.now = clock.now.addingTimeInterval(5)
        viewModel.tick()
        XCTAssertFalse(viewModel.autoFollowActive, "a second scroll resets the 8 s timer")

        clock.now = clock.now.addingTimeInterval(3.01)
        viewModel.tick()
        XCTAssertTrue(viewModel.autoFollowActive)
    }

    func testTrailingSilenceNextSongTitleIsNilWhenTraversalExists() throws {
        let itemA = UUID()
        let itemSilence = UUID()
        let trackAID = UUID()
        let trackA = makeTrack(id: trackAID, title: "Track A")
        let program = [
            makeItem(sourceItemID: itemA, trackID: trackAID, durationSeconds: 30),
            makeItem(sourceItemID: itemSilence, trackID: nil, isSilence: true, durationSeconds: 10)
        ]
        let traversal = LiveTraversal.make(
            program: program,
            tracks: [trackAID: trackA],
            details: [:],
            sections: [:],
            segmentNames: [:]
        )
        XCTAssertFalse(traversal.entries.isEmpty)
        XCTAssertTrue(traversal.entries[1].isSilence)

        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: program,
            traversal: traversal,
            tracks: [trackAID: trackA],
            engine: engine,
            journal: journal
        )
        viewModel.beginLive()
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 5
        viewModel.tick()
        XCTAssertNil(viewModel.nextSongTitle, "trailing silence must not be named as the next song")

        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 1
        viewModel.tick()
        XCTAssertNil(viewModel.nextSongTitle)
    }

    func testNextSongTitleFallsBackToLegacyWhenTraversalEmpty() throws {
        let itemA = UUID()
        let itemB = UUID()
        let trackAID = UUID()
        let trackBID = UUID()
        let trackA = makeTrack(id: trackAID, title: "Track A")
        let trackB = makeTrack(id: trackBID, title: "Track B")
        let program = [
            makeItem(sourceItemID: itemA, trackID: trackAID, durationSeconds: 30),
            makeItem(sourceItemID: itemB, trackID: trackBID, durationSeconds: 30)
        ]
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: program,
            traversal: .empty,
            tracks: [trackAID: trackA, trackBID: trackB],
            engine: engine,
            journal: journal
        )
        XCTAssertTrue(viewModel.entries.isEmpty)
        viewModel.beginLive()
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 5
        viewModel.tick()
        XCTAssertEqual(viewModel.nextSongTitle, "Track B")
    }

    func testDeactivateResetsAutoFollow() throws {
        let itemID = UUID()
        let trackID = UUID()
        let track = makeTrack(id: trackID, title: "Warmup")
        let program = [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 60)]
        let traversal = LiveTraversal.make(
            program: program,
            tracks: [trackID: track],
            details: [:],
            sections: [:],
            segmentNames: [:]
        )
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: program,
            traversal: traversal,
            tracks: [trackID: track],
            engine: engine,
            journal: journal
        )
        viewModel.beginLive()
        viewModel.noteManualScroll()
        XCTAssertFalse(viewModel.autoFollowActive)
        viewModel.deactivate()
        XCTAssertTrue(viewModel.autoFollowActive)
    }

    func testEmptyProgramResetsTraversalFields() throws {
        let itemID = UUID()
        let trackID = UUID()
        let track = makeTrack(id: trackID, title: "Warmup")
        let program = [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 60)]
        let traversal = LiveTraversal.make(
            program: program,
            tracks: [trackID: track],
            details: [:],
            sections: [itemID: [makeSection(itemID: itemID, start: 10, end: 20, tag: .build, note: "Lift")]],
            segmentNames: [:]
        )
        let engine = FakeEngine()
        let journal = try makeJournal()
        let viewModel = makeViewModel(
            program: nil,
            traversal: traversal,
            tracks: [trackID: track],
            engine: engine,
            journal: journal
        )
        XCTAssertEqual(viewModel.currentEntryIndex, 0)
        XCTAssertEqual(viewModel.currentSourceSeconds, 0)
        XCTAssertNil(viewModel.activeCueID)
        XCTAssertNil(viewModel.nextCue)
        XCTAssertNil(viewModel.nextSongTitle)
        XCTAssertEqual(viewModel.entries, traversal.entries)
    }
}
