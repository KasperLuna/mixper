import XCTest
@testable import Mixper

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

    private final class MutableOutput: LiveOutputProviding {
        var info: LiveOutputInfo
        init(_ info: LiveOutputInfo) { self.info = info }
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

    private final class PeakLoaderBox {
        var peaks: WaveformPeaks?
        var calls = 0

        func load(_ track: Track) -> WaveformPeaks? {
            calls += 1
            return peaks
        }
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

    private func makeLiveEntry(
        entry: PlaylistEntry,
        track: Track,
        cues: [PlaylistCue] = [],
        segments: [TrackSegment] = [],
        edits: [PlaylistEdit] = [],
        isTombstone: Bool
    ) -> LiveEntry {
        let duration = Double(max(track.durationFrames, 0)) / max(track.sampleRate, 1)
        let mapping = PlaylistTiming.mapping(trackDuration: duration, edits: edits)
        return LiveEntry(
            id: entry.id,
            entry: entry,
            track: track,
            title: track.title,
            subtitle: entry.subtitle,
            brief: entry.brief,
            role: entry.role,
            effectiveDuration: mapping.effectiveDuration,
            cues: [],
            sourceCues: cues,
            segments: segments,
            edits: edits,
            sourceMapping: mapping,
            programItemIndices: [],
            isTombstone: isTombstone,
            isSkipped: isTombstone,
            autoGainDB: nil
        )
    }

    private func buildProgram(
        entries: [PlaylistEntry],
        tracks: [Track],
        cues: [PlaylistCue] = [],
        edits: [PlaylistEdit] = [],
        analyses: [UUID: AudioAnalysis] = [:],
        skipUnavailable: Bool = false
    ) -> PlaybackProgram {
        PlaybackProgramBuilder.build(
            playlist: makePlaylist(),
            entries: entries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            segments: [:],
            cues: cues,
            edits: edits,
            analyses: analyses,
            skipUnavailable: skipUnavailable
        )
    }

    private func makeJournal() throws -> PlaybackJournal {
        PlaybackJournal(store: try LibraryStore.makeInMemoryForTesting())
    }

    private func makeFailingJournal() throws -> PlaybackJournal {
        let store = try LibraryStore.makeInMemoryForTesting()
        try store.dbWriter.write { db in
            try db.execute(sql: "DROP TABLE playback_state")
        }
        return PlaybackJournal(store: store, assertOnError: false)
    }

    private func makeViewModel(
        program: PlaybackProgram?,
        engine: FakeEngine,
        journal: PlaybackJournal? = nil,
        traversal: LiveTraversal? = nil,
        output: LiveOutputInfo = LiveOutputInfo(name: "System output", kind: .wired),
        outputProvider: LiveOutputProviding? = nil,
        clock: TestClock = TestClock()
    ) -> LiveViewModel {
        let resolvedJournal: PlaybackJournal
        if let journal {
            resolvedJournal = journal
        } else {
            resolvedJournal = try! PlaybackJournal(store: LibraryStore.makeInMemoryForTesting())
        }
        let provider = outputProvider ?? FakeOutput(info: output)
        let recovery = RecoveryController(
            engine: engine,
            journal: resolvedJournal,
            clock: NoopClock(),
            outputName: { provider.currentOutput().name }
        )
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
            outputProvider: provider,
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

    func testJumpToEntryWhilePlayingAndPaused() throws {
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
        let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
        let vm = makeViewModel(program: program, engine: engine, journal: journal)

        vm.beginLive()
        XCTAssertEqual(vm.currentProgramEntryID, entryA.id)
        XCTAssertTrue(vm.canJump(to: entryB.id))
        vm.jump(to: entryB.id)
        XCTAssertEqual(vm.currentProgramEntryID, entryB.id)
        XCTAssertEqual(vm.currentEffectivePosition, 0, accuracy: 0.001)
        XCTAssertEqual(engine.playCount, 0, "jump while paused must not autoplay")

        vm.resume()
        XCTAssertEqual(vm.state, .playing)
        vm.jump(to: entryA.id)
        XCTAssertEqual(vm.currentProgramEntryID, entryA.id)
        XCTAssertEqual(engine.jumpCalls.last, 0, "playing jump lands on entry A's first chunk")
    }

    func testJumpInertForTombstoneAndComplete() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let trackA = makeTrack(title: "A", durationSeconds: 10)
        let trackB = makeTrack(title: "B", durationSeconds: 10)
        let missing = makeTrack(title: "Missing", durationSeconds: 10, status: .deleted)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryMissing = makeEntry(playlistID: playlistID, trackID: missing.id, position: 1)
        let entryB = makeEntry(
            playlistID: playlistID,
            trackID: trackB.id,
            position: 2,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let entries = [entryA, entryMissing, entryB]
        let tracks = [trackA, missing, trackB]
        let program = buildProgram(entries: entries, tracks: tracks, skipUnavailable: true)
        let traversal = LiveTraversal.make(
            program: program,
            playlistEntries: entries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            skipUnavailable: true
        )
        let vm = makeViewModel(program: program, engine: engine, journal: journal, traversal: traversal)
        vm.beginLive()
        XCTAssertFalse(vm.canJump(to: entryMissing.id))
        vm.jump(to: entryMissing.id)
        XCTAssertEqual(vm.currentProgramEntryID, entryA.id)

        vm.resume()
        engine.currentItemIndex = program.items.count - 1
        engine.currentPositionSeconds = program.items.last?.durationSeconds ?? 0
        engine.isPlaying = false
        vm.tick()
        XCTAssertEqual(vm.state, .complete)
        XCTAssertFalse(vm.canJump(to: entryA.id))
        vm.jump(to: entryA.id)
        XCTAssertEqual(vm.state, .complete)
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

    func testHoldGestureLatchesUntilRelease() {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        var hold = LiveHoldGestureState()
        hold.begin(at: t0)
        XCTAssertTrue(hold.isPressed)
        XCTAssertFalse(hold.advance(to: t0.addingTimeInterval(0.5), duration: 0.6))
        XCTAssertEqual(hold.progress, 0.5 / 0.6, accuracy: 0.001)
        XCTAssertFalse(hold.hasFired)

        XCTAssertTrue(hold.advance(to: t0.addingTimeInterval(0.6), duration: 0.6))
        XCTAssertTrue(hold.hasFired)
        XCTAssertEqual(hold.progress, 1, accuracy: 1e-9)

        // Continued drag events while still pressed must not re-arm or re-fire.
        hold.begin(at: t0.addingTimeInterval(0.7))
        XCTAssertTrue(hold.isPressed)
        XCTAssertTrue(hold.hasFired)
        XCTAssertFalse(hold.advance(to: t0.addingTimeInterval(0.8), duration: 0.6))
        XCTAssertFalse(hold.advance(to: t0.addingTimeInterval(2.0), duration: 0.6))
        XCTAssertTrue(hold.hasFired)

        hold.end()
        XCTAssertFalse(hold.isPressed)
        XCTAssertFalse(hold.hasFired)
        XCTAssertEqual(hold.progress, 0, accuracy: 1e-9)

        // A fresh press after release arms and fires once again.
        let t1 = t0.addingTimeInterval(10)
        hold.begin(at: t1)
        XCTAssertFalse(hold.advance(to: t1.addingTimeInterval(0.3), duration: 0.6))
        XCTAssertTrue(hold.advance(to: t1.addingTimeInterval(0.61), duration: 0.6))

        // Unlock-style latch: once marked fired, the same press cannot re-arm.
        var unlock = LiveHoldGestureState()
        unlock.begin(at: t0)
        unlock.updateProgress(0.4)
        XCTAssertEqual(unlock.progress, 0.4, accuracy: 0.001)
        unlock.markFired()
        XCTAssertTrue(unlock.hasFired)
        unlock.begin(at: t0.addingTimeInterval(0.2))
        XCTAssertTrue(unlock.isPressed)
        XCTAssertTrue(unlock.hasFired, "begin during the same press must not re-arm")
        XCTAssertFalse(unlock.advance(to: t0.addingTimeInterval(2.0), duration: 1.2))
        unlock.end()
        XCTAssertFalse(unlock.hasFired)
    }

    func testLiveWaveformModelForwardsUserScrubAndSuppressesPlaybackSync() {
        let playlistID = UUID()
        let track = makeTrack(title: "Scrub", durationSeconds: 20)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let liveEntry = makeLiveEntry(entry: entry, track: track, isTombstone: false)
        let model = LiveWaveformModel(loadPeaks: { _ in nil })
        var forwarded: [Double] = []
        model.onPlayheadScrubbed = { forwarded.append($0) }

        model.update(entry: liveEntry, sourceSeconds: 2)
        XCTAssertTrue(forwarded.isEmpty, "engine-to-editor sync must not scrub")

        model.editor.playheadSourceSeconds = 7.5
        XCTAssertEqual(forwarded.count, 1)
        XCTAssertEqual(forwarded.last ?? -1, 7.5, accuracy: 1e-9)

        model.update(entry: liveEntry, sourceSeconds: 9)
        XCTAssertEqual(forwarded.count, 1, "playback sync must stay suppressed")
        XCTAssertEqual(model.editor.playheadSourceSeconds, 9, accuracy: 1e-9)
    }

    func testLiveWaveformModelReloadsSameEntryChangesAndRetriesPeaks() {
        let trackID = UUID()
        let missingTrack = makeTrack(
            id: trackID,
            title: "Wave",
            durationSeconds: 20,
            status: .missing
        )
        let presentTrack = makeTrack(
            id: trackID,
            title: "Wave",
            durationSeconds: 20,
            status: .present
        )
        let entry = makeEntry(
            playlistID: playlistID,
            trackID: trackID,
            position: 0
        )
        let peaks = WaveformPeaks(
            contentSHA256: presentTrack.contentSHA256,
            resolvedPeaksPerSecond: 1,
            channels: 1,
            encoding: WaveformPeaks.encoding,
            data: WaveformPeaks.encode(minima: [0], maxima: [1000]),
            generatedFromSHA256: presentTrack.contentSHA256
        )
        let loader = PeakLoaderBox()
        let model = LiveWaveformModel(loadPeaks: { loader.load($0) })

        let missingEntry = makeLiveEntry(
            entry: entry,
            track: missingTrack,
            isTombstone: true
        )
        model.update(entry: missingEntry, sourceSeconds: 3)
        XCTAssertEqual(model.unavailableMessage, "Unavailable")
        XCTAssertNil(model.editor.track, "unavailable Track must not feed the waveform")
        XCTAssertNil(model.editor.peaks)
        XCTAssertEqual(model.editor.playheadSourceSeconds, 0, accuracy: 1e-9)
        XCTAssertTrue(model.editor.isReadOnly)
        XCTAssertEqual(loader.calls, 0, "no peak load for an unavailable Track")

        // Same entry/track IDs transition missing -> present; peaks still pending.
        let presentEntry = makeLiveEntry(
            entry: entry,
            track: presentTrack,
            isTombstone: false
        )
        model.update(entry: presentEntry, sourceSeconds: 4)
        XCTAssertNil(model.unavailableMessage)
        XCTAssertEqual(model.editor.track?.status, .present)
        XCTAssertNil(model.editor.peaks)
        XCTAssertEqual(model.editor.playheadSourceSeconds, 4, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(loader.calls, 1)

        // Analysis completes: same entry must retry nil peaks and pick them up.
        loader.peaks = peaks
        model.update(entry: presentEntry, sourceSeconds: 5)
        XCTAssertEqual(model.editor.peaks, peaks)
        XCTAssertEqual(model.editor.playheadSourceSeconds, 5, accuracy: 1e-9)
        let callsAfterPeaks = loader.calls

        // Same-entry Cue/Segment/Edit changes must refresh annotations.
        let cue1 = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entry.id,
            startSeconds: 2,
            endSeconds: nil,
            text: "Cue 1",
            tag: .build
        )
        let cue2 = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entry.id,
            startSeconds: 6,
            endSeconds: nil,
            text: "Cue 2",
            tag: .drop
        )
        let segment1 = TrackSegment(
            id: UUID(),
            trackID: trackID,
            startSeconds: 1,
            endSeconds: 8,
            name: "Build",
            tag: .build
        )
        let segment2 = TrackSegment(
            id: UUID(),
            trackID: trackID,
            startSeconds: 8,
            endSeconds: 16,
            name: "Drop",
            tag: .drop
        )
        let cut = makeCut(
            playlistID: playlistID,
            entryID: entry.id,
            start: 10,
            end: 14
        )
        let level = PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entry.id,
            kind: .level,
            startSeconds: 2,
            endSeconds: 6,
            gainDB: -3
        )

        let baseEntry = makeLiveEntry(
            entry: entry,
            track: presentTrack,
            cues: [cue1],
            segments: [segment1],
            edits: [],
            isTombstone: false
        )
        model.update(entry: baseEntry, sourceSeconds: 7)
        XCTAssertEqual(model.editor.cues.map(\.id), [cue1.id])
        XCTAssertEqual(model.editor.segments.map(\.id), [segment1.id])
        XCTAssertTrue(model.editor.edits.isEmpty)
        XCTAssertEqual(model.editor.playheadSourceSeconds, 7, accuracy: 1e-9)

        let changedEntry = makeLiveEntry(
            entry: entry,
            track: presentTrack,
            cues: [cue1, cue2],
            segments: [segment1, segment2],
            edits: [cut, level],
            isTombstone: false
        )
        model.update(entry: changedEntry, sourceSeconds: 9)
        XCTAssertEqual(model.editor.cues.map(\.id), [cue1.id, cue2.id])
        XCTAssertEqual(model.editor.segments.map(\.id), [segment1.id, segment2.id])
        XCTAssertEqual(model.editor.edits.map(\.id), [cut.id, level.id])
        XCTAssertEqual(model.editor.peaks, peaks)
        XCTAssertEqual(model.editor.track?.status, .present)
        XCTAssertEqual(model.editor.playheadSourceSeconds, 9, accuracy: 1e-9)
        XCTAssertGreaterThan(loader.calls, callsAfterPeaks)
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

    func testDeactivateResetsUnlockHoldProgressWithoutChangingPlayback() throws {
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
        viewModel.resume()
        XCTAssertEqual(viewModel.state, .playing)
        let playCount = engine.playCount
        let pauseCount = engine.pauseCount

        viewModel.beginUnlockHold()
        clock.now = clock.now.addingTimeInterval(1.3)
        XCTAssertTrue(viewModel.continueUnlockHold())
        XCTAssertEqual(viewModel.unlockProgress, 1)
        XCTAssertFalse(viewModel.isUnlocking)

        viewModel.deactivate()

        XCTAssertEqual(viewModel.unlockProgress, 0)
        XCTAssertFalse(viewModel.isUnlocking)
        XCTAssertEqual(viewModel.state, .playing)
        XCTAssertEqual(engine.playCount, playCount)
        XCTAssertEqual(engine.pauseCount, pauseCount)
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


    // MARK: - Final review fix-wave regressions

    func testJournalSaveFailureBannerIsAlarmWithJournalReason() throws {
        let engine = FakeEngine()
        let journal = try makeFailingJournal()
        let track = makeTrack(durationSeconds: 30)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive()

        let state = viewModel.viewState
        XCTAssertEqual(state.banner.kind, .interruption)
        XCTAssertTrue(state.banner.isAlarm)
        XCTAssertTrue(
            state.banner.message?.lowercased().contains("journal") ?? false,
            state.banner.message ?? ""
        )
        XCTAssertEqual(engine.playCount, 0, "prepare never plays audio")
    }

    func testDeviceChangeNamesOutputAndRefreshesBadgeWhileHeld() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let provider = MutableOutput(
            LiveOutputInfo(name: "USB DAC", kind: .wired)
        )
        let viewModel = makeViewModel(
            program: program,
            engine: engine,
            journal: journal,
            outputProvider: provider
        )
        viewModel.beginLive()
        viewModel.resume()
        XCTAssertEqual(viewModel.output.name, "USB DAC")
        XCTAssertEqual(viewModel.output.latencyClass, "wired — low latency")

        provider.info = LiveOutputInfo(name: "AirPods Pro", kind: .bluetooth)
        engine.fire(.deviceChanged)
        viewModel.tick()

        XCTAssertEqual(viewModel.output.name, "AirPods Pro")
        XCTAssertTrue(viewModel.isWireless)
        let state = viewModel.viewState
        XCTAssertEqual(state.outputName, "AirPods Pro")
        XCTAssertTrue(state.banner.isAlarm)
        XCTAssertTrue(
            state.banner.message?.contains("AirPods Pro") ?? false,
            state.banner.message ?? ""
        )
        XCTAssertTrue(state.banner.message?.contains("0:00") ?? false)
    }

    func testReplaceProgramPreservesCompleteFromEditRoundTrip() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(durationSeconds: 30)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)
        viewModel.beginLive()
        viewModel.resume()
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 30
        engine.isPlaying = false
        viewModel.tick()
        viewModel.tick()
        XCTAssertEqual(viewModel.state, .complete)

        let cut = makeCut(playlistID: playlistID, entryID: entry.id, start: 5, end: 10)
        let editedProgram = buildProgram(entries: [entry], tracks: [track], edits: [cut])
        let info = LiveProgramInfo(
            playlistName: "Morning Class",
            notes: "",
            traversal: LiveTraversal.make(program: editedProgram, skipUnavailable: true)
        )
        viewModel.replaceProgram(editedProgram, info: info)

        XCTAssertEqual(viewModel.state, .complete)
        XCTAssertEqual(engine.playCount, 1)
    }

    func testLiveViewStateShowsAutoGainOnRowsAndCueSheet() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(title: "Main", durationSeconds: 20)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let analysis = AudioAnalysis(
            contentSHA256: track.contentSHA256,
            analyzerVersion: "test",
            bpmTag: nil,
            bpmDetected: nil,
            bpmEffective: nil,
            bpmState: .unmeasured,
            bpmLocked: false,
            octaveAmbiguous: false,
            integratedLUFS: -20,
            truePeakDBTP: -2,
            appliedGainDB: 3.5,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
        let analyses = [track.id: analysis]
        let program = buildProgram(entries: [entry], tracks: [track], analyses: analyses)
        XCTAssertEqual(program.entries.first?.autoGainDB ?? 0, 3.5, accuracy: 0.0001)
        let traversal = LiveTraversal.make(
            program: program,
            playlistEntries: [entry],
            tracks: [track.id: track],
            analyses: analyses,
            autoNormalize: true,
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
        XCTAssertEqual(state.entries.first?.autoGainDB ?? 0, 3.5, accuracy: 0.0001)
        XCTAssertEqual(state.cueSheet.first?.autoGainDB ?? 0, 3.5, accuracy: 0.0001)

        let offTraversal = LiveTraversal.make(
            program: program,
            playlistEntries: [entry],
            tracks: [track.id: track],
            analyses: analyses,
            autoNormalize: false,
            skipUnavailable: true
        )
        XCTAssertNil(offTraversal.entries.first?.autoGainDB)
    }

    // MARK: - Live scrub

    func testScrubRequiresUnlockedToggleAndStaysInCurrentEntry() throws {
        let engine = FakeEngine()
        let clock = TestClock()
        let trackA = makeTrack(title: "A", durationSeconds: 20)
        let trackB = makeTrack(title: "B", durationSeconds: 20)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlistID, trackID: trackB.id, position: 1)
        let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
        let vm = makeViewModel(program: program, engine: engine, clock: clock)
        vm.beginLive()
        vm.resume()
        XCTAssertEqual(vm.state, .playing)
        XCTAssertFalse(vm.isScrubUnlocked)

        let startAtCount = engine.startAtCalls.count
        XCTAssertFalse(vm.scrub(toEffectiveFraction: 0.5))
        XCTAssertEqual(engine.startAtCalls.count, startAtCount)

        vm.toggleScrubUnlock()
        XCTAssertTrue(vm.isScrubUnlocked)
        XCTAssertTrue(vm.scrub(toEffectiveFraction: 0.5))
        XCTAssertEqual(vm.currentProgramEntryID, entryA.id)
        XCTAssertEqual(vm.currentEffectivePosition, 10, accuracy: 0.01)
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 0)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 10, accuracy: 0.01)
        XCTAssertEqual(vm.state, .playing)
        XCTAssertEqual(engine.startAtCalls.count, startAtCount + 1)

        vm.toggleScrubUnlock()
        XCTAssertFalse(vm.isScrubUnlocked)
        XCTAssertFalse(vm.scrub(toEffectiveFraction: 0.25))
    }

    func testScrubSourceTimeRespectsHardCutMapping() throws {
        let engine = FakeEngine()
        let clock = TestClock()
        let track = makeTrack(durationSeconds: 10)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlistID, entryID: entry.id, start: 2, end: 4)
        let program = buildProgram(entries: [entry], tracks: [track], edits: [cut])
        let vm = makeViewModel(program: program, engine: engine, clock: clock)
        vm.beginLive()
        vm.resume()
        vm.toggleScrubUnlock()

        XCTAssertTrue(vm.scrub(toSourceTime: 1.0))
        XCTAssertEqual(vm.currentEffectivePosition, 1, accuracy: 0.01)
        XCTAssertEqual(vm.currentSourceSeconds, 1, accuracy: 0.02)

        // Source 3.0 lies in the 2..4 Hard Cut; snap forward to 4.0 = effective 2.0.
        XCTAssertTrue(vm.scrub(toSourceTime: 3.0))
        XCTAssertEqual(vm.currentEffectivePosition, 2, accuracy: 0.01)
        XCTAssertEqual(vm.currentSourceSeconds, 4, accuracy: 0.05)
        XCTAssertEqual(vm.currentProgramEntryID, entry.id)

        XCTAssertTrue(vm.scrub(toEffectiveFraction: 0.25))
        XCTAssertEqual(vm.currentEffectivePosition, 2, accuracy: 0.01)
        XCTAssertEqual(vm.currentSourceSeconds, 4, accuracy: 0.05)
    }

    func testScrubWhileHeldPausedNeverStartsPlayback() throws {
        let engine = FakeEngine()
        let clock = TestClock()
        let track = makeTrack(durationSeconds: 20)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let vm = makeViewModel(program: program, engine: engine, clock: clock)
        vm.beginLive()
        XCTAssertEqual(engine.playCount, 0)

        vm.toggleScrubUnlock()
        XCTAssertTrue(vm.scrub(toEffectiveFraction: 0.5))
        XCTAssertEqual(engine.playCount, 0)
        XCTAssertFalse(vm.state == .playing)
        XCTAssertEqual(vm.currentEffectivePosition, 10, accuracy: 0.01)
    }

    func testScrubNotUnlockableAtCompleteAndLocksOnNavigation() throws {
        let engine = FakeEngine()
        let clock = TestClock()
        let trackA = makeTrack(title: "A", durationSeconds: 10)
        let trackB = makeTrack(title: "B", durationSeconds: 10)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryB = makeEntry(
            playlistID: playlistID,
            trackID: trackB.id,
            position: 1,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
        let vm = makeViewModel(program: program, engine: engine, clock: clock)
        vm.beginLive()
        vm.resume()
        vm.tick()

        vm.toggleScrubUnlock()
        XCTAssertTrue(vm.isScrubUnlocked)
        vm.togglePlayPause()
        XCTAssertFalse(vm.isScrubUnlocked)
        vm.resume()
        vm.toggleScrubUnlock()
        XCTAssertTrue(vm.isScrubUnlocked)
        vm.next()
        XCTAssertFalse(vm.isScrubUnlocked)

        engine.currentItemIndex = program.items.count - 1
        engine.currentPositionSeconds = program.items.last?.durationSeconds ?? 0
        engine.isPlaying = false
        vm.tick()
        XCTAssertTrue(vm.isComplete)
        vm.toggleScrubUnlock()
        XCTAssertFalse(vm.isScrubUnlocked)
        XCTAssertFalse(vm.scrub(toEffectiveFraction: 0.5))
    }

    // MARK: - Play count completion

    func testCompletedEntriesReportOnceAndSkippedEntriesDoNot() throws {
        let engine = FakeEngine()
        let trackA = makeTrack(title: "A", durationSeconds: 10)
        let trackB = makeTrack(title: "B", durationSeconds: 10)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryB = makeEntry(
            playlistID: playlistID,
            trackID: trackB.id,
            position: 1,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
        let vm = makeViewModel(program: program, engine: engine)
        var completed: [UUID] = []
        vm.onTrackCompleted = { completed.append($0) }

        vm.beginLive()
        vm.resume()
        vm.tick()
        XCTAssertTrue(completed.isEmpty)

        engine.currentItemIndex = program.items.count - 1
        engine.currentPositionSeconds = 0
        engine.isPlaying = true
        vm.tick()
        XCTAssertEqual(completed, [trackA.id])

        engine.currentPositionSeconds = program.items.last?.durationSeconds ?? 0
        engine.isPlaying = false
        vm.tick()
        XCTAssertEqual(completed, [trackA.id, trackB.id])
        vm.tick()
        XCTAssertEqual(completed, [trackA.id, trackB.id], "completion fires once")
    }

    func testNextAndJumpDoNotReportCompletion() throws {
        let engine = FakeEngine()
        let trackA = makeTrack(title: "A", durationSeconds: 10)
        let trackB = makeTrack(title: "B", durationSeconds: 10)
        let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
        let entryB = makeEntry(
            playlistID: playlistID,
            trackID: trackB.id,
            position: 1,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
        let vm = makeViewModel(program: program, engine: engine)
        var completed: [UUID] = []
        vm.onTrackCompleted = { completed.append($0) }

        vm.beginLive()
        vm.resume()
        vm.tick()
        vm.next()
        vm.tick()
        XCTAssertTrue(completed.isEmpty)

        vm.restartCurrent()
        engine.currentItemIndex = program.items.count - 1
        engine.currentPositionSeconds = program.items.last?.durationSeconds ?? 0
        engine.isPlaying = false
        vm.tick()
        XCTAssertEqual(completed, [trackB.id])
    }

    func testHeldPauseResumeDoesNotDuplicateCompletion() throws {
        let engine = FakeEngine()
        let track = makeTrack(title: "A", durationSeconds: 10)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let vm = makeViewModel(program: program, engine: engine)
        var completed: [UUID] = []
        vm.onTrackCompleted = { completed.append($0) }

        vm.beginLive()
        vm.resume()
        vm.tick()
        vm.togglePlayPause()
        XCTAssertNotEqual(vm.state, .playing)
        vm.resume()
        vm.tick()
        XCTAssertTrue(completed.isEmpty)
        engine.currentItemIndex = program.items.count - 1
        engine.currentPositionSeconds = program.items.last?.durationSeconds ?? 0
        engine.isPlaying = false
        vm.tick()
        XCTAssertEqual(completed, [track.id])
    }

    func testLiveVolumeClampsToSliderRangeAndForwardsWhilePlaying() throws {
        let engine = FakeEngine()
        let clock = TestClock()
        let track = makeTrack(durationSeconds: 20)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let program = buildProgram(entries: [entry], tracks: [track])
        let vm = makeViewModel(program: program, engine: engine, clock: clock)
        vm.beginLive()
        vm.resume()
        XCTAssertTrue(vm.canChangeVolume)

        vm.setVolume(-7)
        XCTAssertEqual(vm.volumeDB, -7, accuracy: 1e-9)
        vm.setVolume(4)
        XCTAssertEqual(vm.volumeDB, 0, accuracy: 1e-9)
        vm.setVolume(-100)
        XCTAssertEqual(vm.volumeDB, -40, accuracy: 1e-9)
        XCTAssertEqual(engine.masterGainCalls.suffix(3), [-7, 0, -40])
    }

    func testLiveCueFocusFallsBackToLastStartedCueAndNeverTrackTitle() throws {
        let engine = FakeEngine()
        let journal = try makeJournal()
        let track = makeTrack(title: "Track Title", durationSeconds: 60)
        let entry = makeEntry(playlistID: playlistID, trackID: track.id, position: 0)
        let first = PlaylistCue(
            id: UUID(), playlistID: playlistID, entryID: entry.id,
            startSeconds: 5, endSeconds: 8, text: "First cue", tag: .steady
        )
        let second = PlaylistCue(
            id: UUID(), playlistID: playlistID, entryID: entry.id,
            startSeconds: 12, endSeconds: 14, text: "Second cue", tag: .build
        )
        let program = buildProgram(
            entries: [entry],
            tracks: [track],
            cues: [first, second]
        )
        let viewModel = makeViewModel(program: program, engine: engine, journal: journal)

        viewModel.beginLive(seed: LivePosition(entryID: entry.id, effectivePosition: 0))
        var state = viewModel.viewState
        XCTAssertEqual(state.heroText, "", "no active/last cue must not fall back to Track title")
        XCTAssertNil(state.activeCueTag)

        viewModel.beginLive(seed: LivePosition(entryID: entry.id, effectivePosition: 6))
        state = viewModel.viewState
        XCTAssertEqual(state.heroText, "First cue")
        XCTAssertEqual(state.activeCueTag, .steady)
        XCTAssertNotNil(state.activeCueRemainingSeconds)

        // Between cues: no active range, but the last used cue stays focused.
        viewModel.beginLive(seed: LivePosition(entryID: entry.id, effectivePosition: 10))
        state = viewModel.viewState
        XCTAssertEqual(state.heroText, "First cue")
        XCTAssertEqual(state.activeCueTag, .steady)
        XCTAssertNil(state.activeCueRemainingSeconds)
        XCTAssertNil(state.activeCueText)

        viewModel.beginLive(seed: LivePosition(entryID: entry.id, effectivePosition: 15))
        state = viewModel.viewState
        XCTAssertEqual(state.heroText, "Second cue")
        XCTAssertEqual(state.activeCueTag, .build)
    }
}
