import XCTest
@testable import FitnessPlaylistApp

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
        var onStartAt: (() -> Void)?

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
            onStartAt?()
        }

        func setMasterGainDB(_ db: Double) {
            masterGainCalls.append(db)
        }

        func fire(_ interruption: Interruption) {
            onInterruption?(interruption)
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

    private final class NoopClock: RecoveryClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) {}
        func stopTicking() {}
    }

    // MARK: - Fixtures

    private func makeTrack(
        id: UUID = UUID(),
        title: String = "Track",
        durationSeconds: Double,
        status: Track.Status = .present
    ) -> Track {
        let rate = 100.0
        let url = URL(fileURLWithPath: "/tmp/\(id.uuidString).wav")
        return Track(
            id: id,
            contentSHA256: id.uuidString,
            title: title,
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * rate).rounded()),
            sampleRate: rate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: status,
            missingSince: nil,
            importedAt: Date(timeIntervalSinceReferenceDate: 0),
            bpmTag: nil
        )
    }

    private func makePlaylist() -> Playlist {
        Playlist(
            id: playlistID,
            name: "Morning Class",
            autoNormalize: true,
            createdAt: Date(timeIntervalSinceReferenceDate: 0),
            updatedAt: Date(timeIntervalSinceReferenceDate: 0)
        )
    }

    private func makeEntry(
        playlistID: UUID,
        trackID: UUID,
        role: PlaylistEntryRole = .main,
        position: Int,
        join: Join = .crossfade1s
    ) -> PlaylistEntry {
        PlaylistEntry(
            id: UUID(),
            playlistID: playlistID,
            trackID: trackID,
            role: role,
            position: position,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: join
        )
    }

    private func makeCut(
        playlistID: UUID,
        entryID: UUID,
        start: Double,
        end: Double
    ) -> PlaylistEdit {
        PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            kind: .hardCut,
            startSeconds: start,
            endSeconds: end,
            gainDB: 0
        )
    }

    private func buildProgram(
        entries: [PlaylistEntry],
        tracks: [Track],
        edits: [PlaylistEdit] = [],
        skipUnavailable: Bool = false
    ) -> PlaybackProgram {
        PlaybackProgramBuilder.build(
            playlist: makePlaylist(),
            entries: entries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            segments: [:],
            cues: [],
            edits: edits,
            analyses: [:],
            skipUnavailable: skipUnavailable
        )
    }

    private func makeJournal() throws -> PlaybackJournal {
        PlaybackJournal(store: try LibraryStore.makeInMemoryForTesting())
    }

    private func makeViewModel(
        program: PlaybackProgram?,
        engine: FakeEngine,
        journal: PlaybackJournal,
        traversal: LiveTraversal? = nil,
        output: LiveOutputInfo = LiveOutputInfo(name: "System output", kind: .wired),
        clock: TestClock = TestClock()
    ) -> LiveViewModel {
        let recovery = RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        let resolvedTraversal: LiveTraversal
        if let traversal {
            resolvedTraversal = traversal
        } else if let program {
            resolvedTraversal = LiveTraversal.make(program: program, skipUnavailable: true)
        } else {
            resolvedTraversal = .empty
        }
        let viewModel = LiveViewModel(
            controller: recovery,
            engine: engine,
            playlistID: playlistID,
            program: program,
            info: LiveProgramInfo(
                playlistName: "Morning Class",
                notes: "",
                traversal: resolvedTraversal
            ),
            outputProvider: FakeOutput(info: output),
            sleep: FakeSleep(),
            now: { clock.now }
        )
        liveViewModels.append(viewModel)
        return viewModel
    }

    // MARK: - Tests

    func testNoAutoplayOnBeginLive() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()

        XCTAssertEqual(engine.playCount, 0, "Go Live must never autoplay")
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(viewModel.currentProgramEntryID, entry.id)
        XCTAssertEqual(viewModel.currentPosition, 0, accuracy: 1e-9)
        XCTAssertNotEqual(viewModel.state, .playing)
        XCTAssertFalse(viewModel.isComplete)
        if case .heldPaused = viewModel.state {
            // paused at sequence start, ready for an explicit resume
        } else {
            XCTFail("Expected paused hold after beginLive, got \(viewModel.state)")
        }

        viewModel.resume()
        XCTAssertEqual(engine.playCount, 1, "resume is the explicit play path")
    }

    func testFirstGoLivePausedAtFirstSequenceEntry() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let walkInTrack = makeTrack(title: "Walk In", durationSeconds: 10)
        let mainTrack = makeTrack(title: "Main", durationSeconds: 20)
        let walkIn = makeEntry(
            playlistID: playlistID,
            trackID: walkInTrack.id,
            role: .walkIn,
            position: 0
        )
        let main = makeEntry(
            playlistID: playlistID,
            trackID: mainTrack.id,
            role: .main,
            position: 1
        )
        let program = buildProgram(entries: [walkIn, main], tracks: [walkInTrack, mainTrack])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()

        XCTAssertEqual(viewModel.currentProgramEntryID, walkIn.id)
        XCTAssertEqual(engine.currentItemIndex, 0)
        XCTAssertEqual(engine.currentPositionSeconds, 0)
        XCTAssertEqual(engine.playCount, 0)
        XCTAssertEqual(viewModel.currentSourceSeconds, 0, accuracy: 1e-9)

        let engine2 = FakeEngine()
        let journal2 = try makeJournal()
        let program2 = buildProgram(entries: [main], tracks: [mainTrack])
        let viewModel2 = makeViewModel(program: program2, engine: engine2, journal: journal2)
        viewModel2.beginLive()
        XCTAssertEqual(viewModel2.currentProgramEntryID, main.id, "no walk-in starts at first Main")
        XCTAssertEqual(engine2.playCount, 0)
    }

    func testPreservesPositionAcrossEditLiveToggle() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(durationSeconds: 30)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()
        viewModel.togglePlayPause()
        XCTAssertEqual(engine.playCount, 1)
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 12
        viewModel.tick()
        XCTAssertEqual(viewModel.currentPosition, 12, accuracy: 1e-9)

        viewModel.deactivate()
        viewModel.beginLive()

        XCTAssertEqual(engine.playCount, 1, "returning to Live stays paused")
        XCTAssertEqual(viewModel.currentProgramEntryID, entry.id)
        XCTAssertEqual(viewModel.currentPosition, 12, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentSourceSeconds, 12, accuracy: 1e-9)
        XCTAssertNotEqual(viewModel.state, .playing)
    }

    func testNextAndRestartJumpToLogicalEntryFirstChunk() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let trackA = makeTrack(title: "A", durationSeconds: 30)
        let trackB = makeTrack(title: "B", durationSeconds: 30)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryB = makeEntry(
            playlistID: playlistID,
            trackID: trackB.id,
            position: 1,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let cutA = makeCut(playlistID: playlistID, entryID: entryA.id, start: 10, end: 20)
        let cutB = makeCut(playlistID: playlistID, entryID: entryB.id, start: 10, end: 20)
        let program = buildProgram(
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [cutA, cutB]
        )
        XCTAssertEqual(program.items.count, 4)
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()
        viewModel.togglePlayPause()
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 3
        viewModel.tick()
        XCTAssertEqual(viewModel.currentProgramEntryID, entryA.id)

        viewModel.next()
        XCTAssertEqual(engine.jumpCalls, [2], "Next lands on entry B's first chunk")
        XCTAssertEqual(engine.currentItemIndex, 2)
        XCTAssertEqual(viewModel.currentProgramEntryID, entryB.id)

        engine.currentItemIndex = 3
        engine.currentPositionSeconds = 4
        viewModel.tick()
        XCTAssertEqual(viewModel.currentProgramEntryID, entryB.id)
        viewModel.restartCurrent()
        XCTAssertEqual(engine.jumpCalls.last, 2, "Restart jumps to the logical entry's first chunk")
        XCTAssertEqual(engine.currentItemIndex, 2)
        XCTAssertEqual(viewModel.currentProgramEntryID, entryB.id)
    }

    func testFollowPausesForEightSecondsAfterManualScroll() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let clock = TestClock()
        let track = makeTrack(durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let viewModel = makeViewModel(
            program: program,
            engine: engine,
            journal: journal,
            clock: clock
        )
        viewModel.beginLive()
        viewModel.tick()
        XCTAssertTrue(viewModel.autoFollowActive)

        viewModel.noteManualScroll()
        XCTAssertFalse(viewModel.autoFollowActive)
        clock.now = clock.now.addingTimeInterval(7.9)
        viewModel.tick()
        XCTAssertFalse(viewModel.autoFollowActive, "follow stays paused for 8 seconds")

        clock.now = clock.now.addingTimeInterval(0.2)
        viewModel.tick()
        XCTAssertTrue(viewModel.autoFollowActive, "follow resumes after 8 seconds")
    }

    func testUnlockHoldDurationAndHeldRestartNext() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let clock = TestClock()
        let trackA = makeTrack(title: "A", durationSeconds: 30)
        let trackB = makeTrack(title: "B", durationSeconds: 30)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlistID, trackID: trackB.id, position: 1)
        let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
        let viewModel = makeViewModel(
            program: program,
            engine: engine,
            journal: journal,
            clock: clock
        )
        var didUnlock = false
        viewModel.onUnlock = { didUnlock = true }

        viewModel.beginUnlockHold()
        clock.now = clock.now.addingTimeInterval(0.5)
        XCTAssertFalse(viewModel.continueUnlockHold(), "hold shorter than 1.2 s must not unlock")
        XCTAssertFalse(didUnlock)
        viewModel.cancelUnlockHold()
        XCTAssertFalse(viewModel.isUnlocking)

        viewModel.beginUnlockHold()
        clock.now = clock.now.addingTimeInterval(1.3)
        XCTAssertTrue(viewModel.continueUnlockHold(), "hold of 1.2 s or more unlocks")
        XCTAssertTrue(didUnlock)

        viewModel.beginLive()
        XCTAssertFalse(viewModel.canRestart)
        XCTAssertFalse(viewModel.canNext)
        viewModel.next()
        viewModel.restartCurrent()
        XCTAssertTrue(engine.jumpCalls.isEmpty)
        XCTAssertEqual(engine.restartCount, 0)

        viewModel.resume()
        XCTAssertTrue(viewModel.canRestart)
        XCTAssertTrue(viewModel.canNext)

        engine.fire(.deviceChanged)
        viewModel.tick()
        XCTAssertFalse(viewModel.canRestart)
        XCTAssertFalse(viewModel.canNext)
        XCTAssertFalse(viewModel.canDuck)
        XCTAssertFalse(viewModel.canChangeVolume)
        XCTAssertTrue(viewModel.canResume)
    }

    func testOutputChangeHoldsAndResumeExplicit() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let viewModel = makeViewModel(
            program: program,
            engine: engine,
            journal: journal,
            output: LiveOutputInfo(name: "AirPods Pro", kind: .bluetooth)
        )

        viewModel.beginLive()
        XCTAssertTrue(viewModel.isWireless)
        XCTAssertTrue(viewModel.output.isWireless)
        XCTAssertEqual(viewModel.output.latencyClass, "wireless — latency")

        viewModel.resume()
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(viewModel.state, .playing)

        engine.fire(.deviceChanged)
        viewModel.tick()

        guard case let .heldPaused(reason, _) = viewModel.state else {
            return XCTFail("Expected heldPaused after output change, got \(viewModel.state)")
        }
        XCTAssertTrue(reason.lowercased().contains("device"), reason)
        XCTAssertTrue(viewModel.canResume)
        XCTAssertEqual(engine.playCount, 1, "output change must not auto-resume")

        viewModel.resume()
        XCTAssertEqual(viewModel.state, .playing)
        XCTAssertEqual(engine.playCount, 2, "resume is explicit")
    }

    func testCompleteAtProgramEnd() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let trackA = makeTrack(durationSeconds: 10)
        let trackB = makeTrack(durationSeconds: 20)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryB = makeEntry(
            playlistID: playlistID,
            trackID: trackB.id,
            position: 1,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()
        viewModel.resume()
        XCTAssertEqual(engine.playCount, 1)

        engine.currentItemIndex = program.items.count - 1
        engine.currentPositionSeconds = program.items.last?.durationSeconds ?? 0
        engine.isPlaying = false
        viewModel.tick()

        XCTAssertTrue(viewModel.isComplete)
        XCTAssertEqual(viewModel.state, .complete)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
        XCTAssertEqual(engine.playCount, 1, "completion must not loop or autoplay")
        XCTAssertFalse(viewModel.canNext)
        XCTAssertFalse(viewModel.canRestart)
        XCTAssertFalse(viewModel.canResume)

        viewModel.tick()
        XCTAssertEqual(viewModel.state, .complete, "completion is terminal")
        XCTAssertEqual(engine.playCount, 1)
    }

    func testCautionUnavailableCountForSkippedTombstone() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let trackA = makeTrack(title: "Main A", durationSeconds: 20)
        let missingTrack = makeTrack(title: "Main B", durationSeconds: 20, status: .deleted)
        let trackC = makeTrack(title: "Main C", durationSeconds: 20)
        let mainA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let mainB = makeEntry(playlistID: playlistID, trackID: missingTrack.id, position: 1)
        let mainC = makeEntry(playlistID: playlistID, trackID: trackC.id, position: 2)
        let allEntries = [mainA, mainB, mainC]
        let tracks = [trackA, missingTrack, trackC]
        let program = buildProgram(entries: allEntries, tracks: tracks, skipUnavailable: true)
        let traversal = LiveTraversal.make(
            program: program,
            playlistEntries: allEntries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            skipUnavailable: true
        )
        let viewModel = makeViewModel(
            program: program,
            engine: engine,
            journal: journal,
            traversal: traversal
        )

        viewModel.beginLive()

        XCTAssertEqual(viewModel.cautionUnavailableCount, 1)
        XCTAssertEqual(viewModel.entries.map(\.id), allEntries.map(\.id))
        XCTAssertTrue(viewModel.entries.first { $0.id == mainB.id }?.isTombstone == true)
        XCTAssertEqual(viewModel.currentProgramEntryID, mainA.id)
        viewModel.resume()
        viewModel.next()
        XCTAssertEqual(viewModel.currentProgramEntryID, mainC.id)
    }

    func testLiveViewStateShowsCautionForSkippedTombstones() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let trackA = makeTrack(title: "Main A", durationSeconds: 20)
        let missingTrack = makeTrack(title: "Main B", durationSeconds: 20, status: .deleted)
        let trackC = makeTrack(title: "Main C", durationSeconds: 20)
        let mainA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let mainB = makeEntry(playlistID: playlistID, trackID: missingTrack.id, position: 1)
        let mainC = makeEntry(playlistID: playlistID, trackID: trackC.id, position: 2)
        let allEntries = [mainA, mainB, mainC]
        let tracks = [trackA, missingTrack, trackC]
        let program = buildProgram(entries: allEntries, tracks: tracks, skipUnavailable: true)
        let traversal = LiveTraversal.make(
            program: program,
            playlistEntries: allEntries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            skipUnavailable: true
        )
        let viewModel = makeViewModel(
            program: program,
            engine: engine,
            journal: journal,
            traversal: traversal
        )

        viewModel.beginLive()
        let state = viewModel.viewState

        XCTAssertEqual(state.skippedUnavailableCount, 1)
        XCTAssertEqual(
            state.cautionText,
            "1 unavailable track skipped — shown in the tracklist."
        )
        XCTAssertEqual(state.banner.kind, .readyPaused)
        XCTAssertFalse(state.banner.isAlarm, "initial paused state is ready, not an alarm")
        XCTAssertEqual(state.entries.map(\.id), allEntries.map(\.id))
        let skippedRow = try XCTUnwrap(state.entries.first { $0.id == mainB.id })
        XCTAssertTrue(skippedRow.isUnavailable)
        XCTAssertTrue(skippedRow.isSkipped)
        XCTAssertEqual(skippedRow.cautionText, "Unavailable")
        XCTAssertFalse(skippedRow.isCurrent)
        XCTAssertTrue(
            try XCTUnwrap(state.entries.first { $0.id == mainA.id }).isCurrent
        )
        XCTAssertEqual(state.currentEntryID, mainA.id)

        let skippedSheet = try XCTUnwrap(state.cueSheet.first { $0.id == mainB.id })
        XCTAssertTrue(skippedSheet.isUnavailable)
        XCTAssertTrue(skippedSheet.isSkipped)
        XCTAssertEqual(skippedSheet.cautionText, "Unavailable")
        XCTAssertFalse(skippedSheet.isCurrent)

        viewModel.resume()
        viewModel.next()
        let nextState = viewModel.viewState
        XCTAssertEqual(nextState.currentEntryID, mainC.id)
        XCTAssertEqual(
            nextState.cautionText,
            state.cautionText,
            "caution banner stays persistent across entries"
        )
        XCTAssertEqual(nextState.banner.kind, .none)

        engine.fire(.deviceChanged)
        viewModel.tick()
        let heldState = viewModel.viewState
        XCTAssertEqual(heldState.banner.kind, .interruption)
        XCTAssertTrue(heldState.banner.isAlarm)
        XCTAssertTrue(heldState.banner.message?.contains("device") ?? false)
    }

    func testPresentRestoredHoldUsesLogicalEntryPaused() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let trackA = makeTrack(title: "A", durationSeconds: 10)
        let trackB = makeTrack(title: "B", durationSeconds: 30)
        let entryA = makeEntry(
            playlistID: playlistID,
            trackID: trackA.id,
            position: 0,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let entryB = makeEntry(playlistID: playlistID, trackID: trackB.id, position: 1)
        let cutB = makeCut(playlistID: playlistID, entryID: entryB.id, start: 10, end: 20)
        let program = buildProgram(
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [cutB]
        )
        // entryB effective 8 = first post-cut chunk (source 0–10) local 8.
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 0,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entryB.id,
            effectivePositionSeconds: 8,
            sourcePositionSeconds: 8
        )
        journal.save(snapshot)
        let controller = RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        XCTAssertNotNil(controller.restoreHeldStateOnLaunch())
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)
        let viewModel = LiveViewModel(
            controller: controller,
            engine: engine,
            playlistID: playlistID,
            program: program,
            info: LiveProgramInfo(
                playlistName: "Morning Class",
                notes: "",
                traversal: traversal
            ),
            outputProvider: FakeOutput(info: LiveOutputInfo(name: "System output", kind: .wired)),
            sleep: FakeSleep(),
            now: { Date(timeIntervalSinceReferenceDate: 0) }
        )
        liveViewModels.append(viewModel)

        viewModel.presentRestoredHold()

        XCTAssertEqual(engine.playCount, 0, "restored hold never autoplays")
        XCTAssertEqual(viewModel.currentProgramEntryID, entryB.id)
        XCTAssertEqual(viewModel.currentPosition, 18, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentSourceSeconds, 8, accuracy: 1e-9)
        XCTAssertNotEqual(viewModel.state, .playing)

        viewModel.resume()
        XCTAssertEqual(engine.playCount, 1, "resume is explicit")
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 1)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 8, accuracy: 1e-9)
    }

    // MARK: - Review regressions

    func testInterruptedRestoreNeverPlays() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(title: "Main", durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let snapshot = PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 12,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entry.id,
            effectivePositionSeconds: 12,
            sourcePositionSeconds: 12
        )
        journal.save(snapshot)
        let controller = RecoveryController(engine: engine, journal: journal, clock: NoopClock())
        XCTAssertNotNil(controller.restoreHeldStateOnLaunch())
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)
        let viewModel = LiveViewModel(
            controller: controller,
            engine: engine,
            playlistID: playlistID,
            program: program,
            info: LiveProgramInfo(
                playlistName: "Morning Class",
                notes: "",
                traversal: traversal
            ),
            outputProvider: FakeOutput(info: LiveOutputInfo(name: "System output", kind: .wired)),
            sleep: FakeSleep(),
            now: { Date(timeIntervalSinceReferenceDate: 0) }
        )
        liveViewModels.append(viewModel)
        viewModel.presentRestoredHold()

        var interrupted = false
        engine.onStartAt = {
            guard !interrupted else { return }
            interrupted = true
            engine.fire(.fileMissing(trackID: track.id))
        }

        viewModel.resume()

        XCTAssertTrue(interrupted)
        XCTAssertEqual(engine.playCount, 0, "an interrupted restore must never play")
        XCTAssertFalse(engine.isPlaying)
        guard case let .heldPaused(reason, _) = viewModel.state else {
            return XCTFail("Expected interruption hold, got \(viewModel.state)")
        }
        XCTAssertTrue(reason.lowercased().contains("missing"), reason)
        XCTAssertTrue(viewModel.canResume)

        // Explicit retry after the interruption hold restores then plays.
        viewModel.resume()
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(viewModel.state, .playing)
    }

    func testCompleteStaysTerminalAcrossDeactivateAndReentry() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(durationSeconds: 30)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()
        viewModel.resume()
        let loadsBeforeComplete = engine.loadCalls.count
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 30
        engine.isPlaying = false
        viewModel.tick()
        XCTAssertEqual(viewModel.state, .complete)

        viewModel.deactivate()
        viewModel.beginLive()

        XCTAssertEqual(viewModel.state, .complete, "completion survives Edit↔Live re-entry")
        XCTAssertTrue(viewModel.isComplete)
        XCTAssertEqual(engine.playCount, 1, "re-entry must not autoplay")
        XCTAssertEqual(
            engine.loadCalls.count,
            loadsBeforeComplete,
            "re-entry must not reset a completed program to 0:00"
        )
        viewModel.tick()
        XCTAssertEqual(viewModel.state, .complete)
    }

    func testHoldReasonsUseEffectiveTimeAfterCut() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlistID, entryID: entry.id, start: 10, end: 20)
        let program = buildProgram(entries: [entry], tracks: [track], edits: [cut])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()
        viewModel.resume()
        // Second chunk local 15 s = logical effective 25 s (chunk-local would
        // have been reported as 0:15).
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 15
        viewModel.tick()
        XCTAssertEqual(viewModel.currentEffectivePosition, 25, accuracy: 1e-9)

        viewModel.togglePlayPause()
        let pauseReason = try XCTUnwrap(viewModel.heldReason)
        XCTAssertTrue(pauseReason.contains("0:25"), pauseReason)
        XCTAssertFalse(pauseReason.contains("0:15"), pauseReason)

        viewModel.resume()
        XCTAssertEqual(viewModel.state, .playing)
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 15
        engine.fire(.deviceChanged)
        viewModel.tick()
        let holdReason = try XCTUnwrap(viewModel.heldReason)
        XCTAssertTrue(holdReason.contains("0:25"), holdReason)
        XCTAssertFalse(holdReason.contains("0:15"), holdReason)
    }

    func testReplaceProgramPreservesLogicalEffectivePositionAcrossCutShift() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let trackA = makeTrack(title: "A", durationSeconds: 10)
        let trackB = makeTrack(title: "B", durationSeconds: 60)
        let entryA = makeEntry(
            playlistID: playlistID,
            trackID: trackA.id,
            position: 0,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let entryB = makeEntry(playlistID: playlistID, trackID: trackB.id, position: 1)
        let oldCut = makeCut(playlistID: playlistID, entryID: entryB.id, start: 10, end: 20)
        let oldProgram = buildProgram(
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [oldCut]
        )
        let viewModel = makeViewModel(program: oldProgram, engine: engine, journal: journal)
        viewModel.beginLive()
        viewModel.resume()

        // Old program: B chunks are 0–10 (global 1) and 20–60 (global 2);
        // chunk 2 local 15 = Effective 25, Source 35.
        engine.currentItemIndex = 2
        engine.currentPositionSeconds = 15
        viewModel.tick()
        XCTAssertEqual(viewModel.currentProgramEntryID, entryB.id)
        XCTAssertEqual(viewModel.currentEffectivePosition, 25, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentSourceSeconds, 35, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentPosition, 35, accuracy: 1e-9)
        XCTAssertEqual(
            viewModel.currentLogicalPosition,
            LivePosition(entryID: entryB.id, effectivePosition: 25)
        )
        viewModel.deactivate()

        // Edit shifts the cut to 10–30; same logical B + Effective 25 now maps
        // to Source 45 in the rebuilt program's post-cut chunk.
        let newCut = makeCut(playlistID: playlistID, entryID: entryB.id, start: 10, end: 30)
        let newProgram = buildProgram(
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [newCut]
        )
        let newInfo = LiveProgramInfo(
            playlistName: "Morning Class",
            notes: "",
            traversal: LiveTraversal.make(program: newProgram, skipUnavailable: true)
        )
        viewModel.replaceProgram(newProgram, info: newInfo)

        XCTAssertEqual(engine.playCount, 1, "program replacement never autoplays")
        XCTAssertNotEqual(viewModel.state, .playing)
        XCTAssertEqual(viewModel.currentProgramEntryID, entryB.id)
        XCTAssertEqual(viewModel.currentEffectivePosition, 25, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentSourceSeconds, 45, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentPosition, 35, accuracy: 1e-9)
        XCTAssertEqual(engine.currentItemIndex, 2)
        XCTAssertEqual(engine.currentPositionSeconds, 15, accuracy: 1e-9)

        viewModel.beginLive()
        XCTAssertEqual(engine.playCount, 1, "re-entry stays paused")
        XCTAssertEqual(viewModel.currentProgramEntryID, entryB.id)
        XCTAssertEqual(viewModel.currentEffectivePosition, 25, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentSourceSeconds, 45, accuracy: 1e-9)
    }

    func testBeginLiveSeedClampsAndSnapsOutOfCuts() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(title: "Main", durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlistID, entryID: entry.id, start: 10, end: 20)
        let program = buildProgram(entries: [entry], tracks: [track], edits: [cut])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        // Effective 12 is Source 22 (outside the 10–20 cut).
        viewModel.beginLive(
            seed: LivePosition(entryID: entry.id, effectivePosition: 12)
        )
        XCTAssertEqual(engine.playCount, 0)
        XCTAssertEqual(viewModel.currentProgramEntryID, entry.id)
        XCTAssertEqual(viewModel.currentEffectivePosition, 12, accuracy: 1e-9)
        XCTAssertEqual(viewModel.currentSourceSeconds, 22, accuracy: 1e-9)
        XCTAssertEqual(engine.currentItemIndex, 1)
        XCTAssertEqual(engine.currentPositionSeconds, 2, accuracy: 1e-9)

        let engine2 = FakeEngine()
        let journal2 = try makeJournal()
        let viewModel2 = makeViewModel(program: program, engine: engine2, journal: journal2)
        viewModel2.beginLive(
            seed: LivePosition(entryID: entry.id, effectivePosition: 999)
        )
        XCTAssertEqual(engine2.playCount, 0)
        XCTAssertEqual(viewModel2.currentEffectivePosition, 50, accuracy: 1e-9)
        XCTAssertEqual(viewModel2.currentSourceSeconds, 60, accuracy: 1e-9)

        let engine3 = FakeEngine()
        let journal3 = try makeJournal()
        let viewModel3 = makeViewModel(program: program, engine: engine3, journal: journal3)
        viewModel3.beginLive(
            seed: LivePosition(entryID: entry.id, effectivePosition: -5)
        )
        XCTAssertEqual(engine3.playCount, 0)
        XCTAssertEqual(viewModel3.currentEffectivePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel3.currentSourceSeconds, 0, accuracy: 1e-9)
    }
}
