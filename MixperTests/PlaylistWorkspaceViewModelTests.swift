import XCTest
@testable import Mixper

@MainActor
final class PlaylistWorkspaceViewModelTests: XCTestCase {
    private final class WorkspaceFakeEngine: PlaybackControlling {
        var onInterruption: ((Interruption) -> Void)?
        var currentPositionSeconds: Double = 0
        var currentItemIndex: Int = 0
        var programDurationSeconds: Double = 0
        var playCount = 0
        var pauseCount = 0
        var loadCalls: [(program: [ResolvedItem], startAt: Int)] = []
        var startAtCalls: [(itemIndex: Int, positionSeconds: Double)] = []

        func load(program: [ResolvedItem], startAt index: Int) {
            loadCalls.append((program, index))
            currentItemIndex = index
            currentPositionSeconds = 0
        }

        func play() { playCount += 1 }
        func pause() { pauseCount += 1 }
        func duck(_ on: Bool) {}
        func jumpToItem(_ index: Int) {
            currentItemIndex = index
            currentPositionSeconds = 0
        }
        func restartCurrentItem() { currentPositionSeconds = 0 }
        func startAt(itemIndex: Int, positionSeconds: Double) {
            startAtCalls.append((itemIndex, positionSeconds))
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
        }
    }

    private struct FakeOutputProvider: LiveOutputProviding {
        let info: LiveOutputInfo
        func currentOutput() -> LiveOutputInfo { info }
    }

    private final class RecoveryFakeClock: RecoveryClock {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) {}
        func stopTicking() {}
    }

    private final class SilentSleep: LiveSleepAsserting {
        func begin() {}
        func end() {}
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
            .appendingPathComponent("MixperWorkspace-\(UUID().uuidString)", isDirectory: true)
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

    private func writeWAV(
        seconds: Double,
        frequency: Double = 440,
        name: String,
        into environment: Environment
    ) throws -> URL {
        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sampleRate = 44_100
        let frames = Int((Double(sampleRate) * seconds).rounded())
        let dataSize = frames * 2
        var data = Data(capacity: 44 + dataSize)

        func appendLE32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        appendLE32(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))
        appendLE16(2)
        appendLE16(16)
        data.append(contentsOf: Array("data".utf8))
        appendLE32(UInt32(dataSize))

        var samples = [Int16](repeating: 0, count: frames)
        for index in 0..<frames {
            let value = sin(2 * Double.pi * frequency * Double(index) / Double(sampleRate)) * 12_000
            samples[index] = Int16(value.rounded())
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }

        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func importTrack(
        seconds: Double = 4,
        frequency: Double = 440,
        name: String? = nil,
        into environment: Environment
    ) throws -> Track {
        let source = try writeWAV(
            seconds: seconds,
            frequency: frequency,
            name: name ?? "track-\(UUID().uuidString).wav",
            into: environment
        )
        return try environment.importer.importFile(at: source, mode: .reference)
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

    private func makeViewModel(
        playlistID: UUID,
        environment: Environment,
        engine: PlaybackControlling? = nil,
        analysisMonitor: AnalysisMonitor? = nil,
        liveSessionFactory: LiveSessionFactory? = nil,
        outputProvider: LiveOutputProviding = SystemOutputDeviceProvider()
    ) -> PlaylistWorkspaceViewModel {
        PlaylistWorkspaceViewModel(
            playlistID: playlistID,
            store: environment.store,
            repository: environment.libraryRepository,
            playlistRepository: environment.playlistRepository,
            analysisMonitor: analysisMonitor,
            playbackEngine: engine ?? PlaybackEngine(),
            liveSessionFactory: liveSessionFactory,
            outputProvider: outputProvider
        )
    }

    private func makeSingleEntryLiveWorkspace(
        in environment: Environment,
        engine: WorkspaceFakeEngine = WorkspaceFakeEngine(),
        liveSessionFactory: LiveSessionFactory? = nil
    ) throws -> (
        vm: PlaylistWorkspaceViewModel,
        entry: PlaylistEntry,
        engine: WorkspaceFakeEngine
    ) {
        let track = try importTrack(seconds: 20, frequency: 440, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(
            playlistID: playlist.id,
            trackID: track.id,
            position: 0,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        try save(playlist: playlist, entries: [entry], into: environment)
        let vm = makeViewModel(
            playlistID: playlist.id,
            environment: environment,
            engine: engine,
            liveSessionFactory: liveSessionFactory
        )
        return (vm, entry, engine)
    }

    private func save(
        playlist: Playlist,
        entries: [PlaylistEntry],
        cues: [PlaylistCue] = [],
        edits: [PlaylistEdit] = [],
        segmentsByTrack: [UUID: [TrackSegment]] = [:],
        into environment: Environment
    ) throws {
        try environment.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: entries,
                cues: cues,
                edits: edits,
                segmentsByTrack: segmentsByTrack
            )
        )
    }

    private func assertPersisted(
        _ state: PlaylistSnapshot,
        environment: Environment,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let loaded = try environment.playlistRepository.loadSnapshot(playlistID: state.playlist.id)
        XCTAssertEqual(loaded.playlist.id, state.playlist.id, file: file, line: line)
        XCTAssertEqual(loaded.playlist.name, state.playlist.name, file: file, line: line)
        XCTAssertEqual(loaded.playlist.autoNormalize, state.playlist.autoNormalize, file: file, line: line)
        XCTAssertEqual(loaded.entries, state.entries, file: file, line: line)
        XCTAssertEqual(
            loaded.cues.sorted { $0.id.uuidString < $1.id.uuidString },
            state.cues.sorted { $0.id.uuidString < $1.id.uuidString },
            file: file,
            line: line
        )
        XCTAssertEqual(
            loaded.edits.sorted { $0.id.uuidString < $1.id.uuidString },
            state.edits.sorted { $0.id.uuidString < $1.id.uuidString },
            file: file,
            line: line
        )
        XCTAssertEqual(loaded.segmentsByTrack, state.segmentsByTrack, file: file, line: line)
    }

    // MARK: - Tests

    func testWorkspacePublishesCurrentOutputDevice() throws {
        let env = try makeEnvironment()
        let provider = FakeOutputProvider(info: LiveOutputInfo(name: "Test Speakers", kind: .wired))
        let vm = makeViewModel(
            playlistID: try env.playlistRepository.createPlaylist(name: "Class").id,
            environment: env,
            outputProvider: provider
        )
        XCTAssertEqual(vm.output.name, "Test Speakers")
    }

    func testSeekEditByDeltaSnapsPastHardCutAndClamps() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 30, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(
            playlistID: playlist.id,
            trackID: track.id,
            position: 0,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 6,
            endSeconds: 12,
            gainDB: 0
        )
        try save(playlist: playlist, entries: [entry], edits: [cut], into: env)
        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        vm.selectEntry(id: entry.id)

        vm.setPlayhead(sourceSeconds: 4)
        XCTAssertTrue(vm.seekEdit(bySourceSeconds: 5))
        XCTAssertEqual(vm.playheadSourceSeconds, 12, accuracy: 0.001) // tie breaks forward past cut
        XCTAssertEqual(vm.editPreview.sourcePosition, 12, accuracy: 0.001)
        XCTAssertTrue(vm.seekEdit(bySourceSeconds: -100))
        XCTAssertEqual(vm.playheadSourceSeconds, 0, accuracy: 0.001)

        vm.editPreview.togglePlay()
        XCTAssertTrue(vm.editPreview.isPlaying)
        XCTAssertTrue(vm.seekEdit(bySourceSeconds: 5))
        XCTAssertEqual(vm.playheadSourceSeconds, 5, accuracy: 0.001)
        XCTAssertTrue(vm.editPreview.isPlaying, "seek keeps preview playing")
        XCTAssertTrue(vm.seekEdit(bySourceSeconds: 100))
        XCTAssertEqual(vm.playheadSourceSeconds, 30, accuracy: 0.001) // clamps to track end
    }

    func testSeekEditWithoutSelectionDoesNothing() throws {
        let env = try makeEnvironment()
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertFalse(vm.seekEdit(bySourceSeconds: 5))
    }

    func testLoadAndSelectEntry() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .walkIn, position: 0)
        let main = makeEntry(playlistID: playlist.id, trackID: trackB.id, role: .main, position: 1)
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: main.id,
            startSeconds: 1,
            endSeconds: nil,
            text: "Go",
            tag: .drop
        )
        try save(playlist: playlist, entries: [walkIn, main], cues: [cue], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)

        XCTAssertEqual(vm.snapshot.entries.map(\.id), [walkIn.id, main.id])
        XCTAssertEqual(vm.selectedEntryID, nil)
        XCTAssertEqual(vm.mode, .edit)
        XCTAssertFalse(vm.canUndo)
        XCTAssertFalse(vm.canRedo)
        XCTAssertEqual(vm.tracksByID.count, 2)
        XCTAssertEqual(vm.track(for: main.id)?.id, trackB.id)
        XCTAssertEqual(vm.track(for: main)?.id, trackB.id)
        XCTAssertEqual(vm.cues(for: main.id), [cue])

        vm.selectEntry(id: main.id)
        XCTAssertEqual(vm.selectedEntryID, main.id)

        vm.selectEntry(id: UUID())
        XCTAssertEqual(vm.selectedEntryID, main.id)

        vm.mode = .live
        XCTAssertEqual(vm.mode, .live)
        XCTAssertFalse(vm.canUndo)
    }

    func testAutoSaveEveryMutationAndReloadRoundTrip() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let vm = makeViewModel(playlistID: playlist.id, environment: env)

        XCTAssertTrue(vm.addTracks([track.id]))
        let entryID = try XCTUnwrap(vm.snapshot.entries.first?.id)
        var persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.entries.map(\.id), [entryID])
        XCTAssertEqual(persisted.entries.first?.join, .crossfade1s)

        XCTAssertTrue(vm.setPresentation(entryID: entryID, title: "Warm Up", subtitle: "Sub", brief: "Brief"))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.entries.first?.titleOverride, "Warm Up")
        XCTAssertEqual(persisted.entries.first?.subtitle, "Sub")
        XCTAssertEqual(persisted.entries.first?.brief, "Brief")

        let join = Join(mode: .fadeOutIn, outSeconds: 2, inSeconds: 1.5, beatSnap: true)
        XCTAssertTrue(vm.setJoin(entryID: entryID, join: join))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.entries.first?.join, join)

        XCTAssertTrue(vm.setAutoNormalize(false))
        XCTAssertEqual(try env.playlistRepository.loadPlaylist(id: playlist.id)?.autoNormalize, false)

        let cueID = UUID()
        let cue = PlaylistCue(
            id: cueID,
            playlistID: playlist.id,
            entryID: entryID,
            startSeconds: 2.5,
            endSeconds: nil,
            text: "Push",
            tag: .build
        )
        XCTAssertTrue(vm.insertCue(cue))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.cues.map(\.id), [cueID])

        var updatedCue = cue
        updatedCue.startSeconds = 2.75
        updatedCue.text = "Push harder"
        updatedCue.endSeconds = 3.5
        XCTAssertTrue(vm.updateCue(updatedCue))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.cues.first?.text, "Push harder")
        XCTAssertEqual(persisted.cues.first?.startSeconds, 2.75)
        XCTAssertEqual(persisted.cues.first?.endSeconds, 3.5)

        let tempCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entryID,
            startSeconds: 0.25,
            endSeconds: nil,
            text: "Temp",
            tag: nil
        )
        XCTAssertTrue(vm.insertCue(tempCue))
        XCTAssertTrue(vm.deleteCue(id: tempCue.id))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.cues.map(\.id), [cueID])

        let cutID = UUID()
        let cut = PlaylistEdit(
            id: cutID,
            playlistID: playlist.id,
            entryID: entryID,
            kind: .hardCut,
            startSeconds: 1,
            endSeconds: 2,
            gainDB: 0
        )
        XCTAssertTrue(vm.insertHardCut(cut))

        let levelID = UUID()
        var level = PlaylistEdit(
            id: levelID,
            playlistID: playlist.id,
            entryID: entryID,
            kind: .level,
            startSeconds: 0,
            endSeconds: nil,
            gainDB: 3
        )
        XCTAssertTrue(vm.insertLevel(level))
        level.gainDB = 6
        XCTAssertTrue(vm.updateEdit(level))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.edits.count, 2)
        XCTAssertEqual(persisted.edits.first { $0.id == levelID }?.gainDB, 6)

        XCTAssertTrue(vm.deleteEdit(id: levelID))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.edits.map(\.id), [cutID])
        XCTAssertTrue(vm.insertLevel(level))
        persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.edits.count, 2)
        XCTAssertEqual(persisted.edits.first { $0.id == levelID }?.gainDB, 6)
        XCTAssertEqual(persisted.edits.first { $0.id == cutID }?.kind, .hardCut)

        var segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        XCTAssertTrue(vm.insertSegment(segment))
        var persistedSegments = try env.libraryRepository.loadSegments(trackID: track.id)
        XCTAssertEqual(persistedSegments, [segment])

        segment.endSeconds = 2
        segment.name = "Sprint"
        segment.tag = .build
        XCTAssertTrue(vm.updateSegment(segment))
        persistedSegments = try env.libraryRepository.loadSegments(trackID: track.id)
        XCTAssertEqual(persistedSegments, [segment])

        let tempSegment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 3,
            endSeconds: 3.5,
            name: "Temp",
            tag: .other
        )
        XCTAssertTrue(vm.insertSegment(tempSegment))
        XCTAssertTrue(vm.deleteSegment(id: tempSegment.id))
        persistedSegments = try env.libraryRepository.loadSegments(trackID: track.id)
        XCTAssertEqual(persistedSegments, [segment])

        let loaded = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertFalse(loaded.playlist.autoNormalize)
        XCTAssertEqual(loaded.entries.first?.titleOverride, "Warm Up")
        XCTAssertEqual(loaded.entries.first?.subtitle, "Sub")
        XCTAssertEqual(loaded.entries.first?.brief, "Brief")
        XCTAssertEqual(loaded.entries.first?.join, join)
        XCTAssertEqual(loaded.cues.map(\.id), [cueID])
        XCTAssertEqual(Set(loaded.edits.map(\.id)), [cutID, levelID])
        XCTAssertEqual(loaded.segmentsByTrack, [track.id: [segment]])
        XCTAssertEqual(try env.libraryRepository.loadTrack(id: track.id)?.status, .present)

        let reloadedVM = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(reloadedVM.snapshot.entries.map(\.id), [entryID])
        XCTAssertEqual(reloadedVM.cues(for: entryID).map(\.id), [cueID])
        XCTAssertEqual(Set(reloadedVM.edits(for: entryID).map(\.id)), [cutID, levelID])
        XCTAssertEqual(reloadedVM.segments(for: entryID), [segment])
        XCTAssertFalse(reloadedVM.canUndo)
    }

    func testUndoRedoRestoresEntriesCuesEditsJoinsPresentationAndSegments() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .main, position: 0)
        try save(playlist: playlist, entries: [entryA], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        var states: [PlaylistSnapshot] = [vm.snapshot]

        XCTAssertTrue(vm.setPresentation(entryID: entryA.id, title: "Title", subtitle: "Sub", brief: "Brief"))
        states.append(vm.snapshot)

        let fadeJoin = Join(mode: .fadeOutIn, outSeconds: 2, inSeconds: 1, beatSnap: false)
        XCTAssertTrue(vm.setJoin(entryID: entryA.id, join: fadeJoin))
        states.append(vm.snapshot)

        XCTAssertTrue(vm.insertCue(
            PlaylistCue(
                id: UUID(),
                playlistID: playlist.id,
                entryID: entryA.id,
                startSeconds: 1,
                endSeconds: nil,
                text: "Go",
                tag: .build
            )
        ))
        states.append(vm.snapshot)

        XCTAssertTrue(vm.insertHardCut(
            PlaylistEdit(
                id: UUID(),
                playlistID: playlist.id,
                entryID: entryA.id,
                kind: .hardCut,
                startSeconds: 1,
                endSeconds: 2,
                gainDB: 0
            )
        ))
        states.append(vm.snapshot)

        var segment = TrackSegment(
            id: UUID(),
            trackID: trackA.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        XCTAssertTrue(vm.insertSegment(segment))
        states.append(vm.snapshot)

        segment.endSeconds = 2.5
        segment.name = "Sprint"
        XCTAssertTrue(vm.updateSegment(segment))
        states.append(vm.snapshot)

        XCTAssertTrue(vm.addTracks([trackB.id]))
        states.append(vm.snapshot)

        vm.selectEntry(id: entryA.id)
        XCTAssertEqual(vm.mode, .edit)

        for index in stride(from: states.count - 2, through: 0, by: -1) {
            vm.undo()
            XCTAssertEqual(vm.snapshot, states[index])
            XCTAssertEqual(vm.selectedEntryID, entryA.id)
            XCTAssertEqual(vm.mode, .edit)
            try assertPersisted(states[index], environment: env)
        }
        XCTAssertFalse(vm.canUndo)
        XCTAssertTrue(vm.canRedo)

        vm.undo()
        XCTAssertEqual(vm.snapshot, states[0])

        for index in 1..<states.count {
            vm.redo()
            XCTAssertEqual(vm.snapshot, states[index])
            try assertPersisted(states[index], environment: env)
        }
        XCTAssertFalse(vm.canRedo)

        vm.redo()
        let finalState = try XCTUnwrap(states.last)
        XCTAssertEqual(vm.snapshot, finalState)
        XCTAssertEqual(vm.selectedEntryID, entryA.id)
        XCTAssertEqual(vm.mode, .edit)

        // Live has no undo/redo; both are no-ops without consuming history.
        vm.mode = .live
        XCTAssertTrue(vm.canUndo)
        XCTAssertFalse(vm.canRedo)
        vm.undo()
        XCTAssertEqual(vm.snapshot, finalState)
        XCTAssertTrue(vm.canUndo)
        XCTAssertFalse(vm.canRedo)
        vm.redo()
        XCTAssertEqual(vm.snapshot, finalState)
        XCTAssertTrue(vm.canUndo)
        XCTAssertFalse(vm.canRedo)

        vm.mode = .edit
        vm.undo()
        XCTAssertEqual(vm.snapshot, states[states.count - 2])
        XCTAssertTrue(vm.canRedo)
        vm.mode = .live
        vm.redo()
        XCTAssertEqual(vm.snapshot, states[states.count - 2])
        XCTAssertTrue(vm.canRedo)
        vm.mode = .edit
        vm.redo()
        XCTAssertEqual(vm.snapshot, finalState)
        XCTAssertFalse(vm.canRedo)
        XCTAssertEqual(vm.selectedEntryID, entryA.id)
    }

    func testRedoClearedAfterNewEdit() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        let original = vm.snapshot

        XCTAssertTrue(vm.setPresentation(entryID: entry.id, title: "Edited", subtitle: "", brief: ""))
        XCTAssertTrue(vm.canUndo)
        vm.undo()
        XCTAssertEqual(vm.snapshot, original)
        XCTAssertTrue(vm.canRedo)

        let join = Join(mode: .fadeOutIn, outSeconds: 2, inSeconds: 2, beatSnap: true)
        XCTAssertTrue(vm.setJoin(entryID: entry.id, join: join))
        XCTAssertFalse(vm.canRedo)
        let afterJoin = vm.snapshot

        vm.redo()
        XCTAssertEqual(vm.snapshot, afterJoin)
        try assertPersisted(afterJoin, environment: env)

        vm.undo()
        XCTAssertEqual(vm.snapshot, original)
        XCTAssertEqual(vm.snapshot.entries.first?.titleOverride, nil)
        XCTAssertEqual(vm.snapshot.entries.first?.join, .crossfade1s)
    }

    func testMoveEntryAcrossRolesReordersAndPreservesIdentity() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .walkIn, position: 0)
        let mainA = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .main, position: 1)
        let mainB = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .main, position: 2)
        let mainC = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .main, position: 3)
        let walkOut = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .walkOut, position: 4)
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainB.id,
            startSeconds: 1,
            endSeconds: nil,
            text: "Keep",
            tag: nil
        )
        let edit = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainC.id,
            kind: .level,
            startSeconds: 0,
            endSeconds: nil,
            gainDB: 2
        )
        try save(
            playlist: playlist,
            entries: [walkIn, mainA, mainB, mainC, walkOut],
            cues: [cue],
            edits: [edit],
            into: env
        )
        let originalIDs = Set([walkIn.id, mainA.id, mainB.id, mainC.id, walkOut.id])

        let vm = makeViewModel(playlistID: playlist.id, environment: env)

        XCTAssertTrue(vm.moveEntry(id: mainB.id, toRole: .walkIn, index: 0))
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainB.id, walkIn.id, mainA.id, mainC.id, walkOut.id])
        XCTAssertEqual(vm.snapshot.entries.map(\.role), [.walkIn, .walkIn, .main, .main, .walkOut])
        XCTAssertEqual(vm.snapshot.entries.map(\.position), [0, 1, 2, 3, 4])
        XCTAssertEqual(Set(vm.snapshot.entries.map(\.id)), originalIDs)
        XCTAssertEqual(vm.cues(for: mainB.id), [cue])
        XCTAssertEqual(vm.edits(for: mainC.id), [edit])

        XCTAssertTrue(vm.moveEntry(id: mainC.id, toRole: .walkOut, index: 1))
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainB.id, walkIn.id, mainA.id, walkOut.id, mainC.id])
        XCTAssertEqual(vm.snapshot.entries.map(\.role), [.walkIn, .walkIn, .main, .walkOut, .walkOut])
        XCTAssertEqual(vm.snapshot.entries.map(\.position), [0, 1, 2, 3, 4])

        XCTAssertTrue(vm.moveEntry(id: walkIn.id, toRole: .walkIn, index: 0))
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [walkIn.id, mainB.id, mainA.id, walkOut.id, mainC.id])
        XCTAssertEqual(vm.snapshot.entries.map(\.position), [0, 1, 2, 3, 4])
        XCTAssertEqual(Set(vm.snapshot.entries.map(\.id)), originalIDs)

        try assertPersisted(vm.snapshot, environment: env)
    }

    func testMoveEntryBeforeOrAfterTargetWithinAndAcrossRoles() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let mainA = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 0)
        let mainB = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 1)
        let mainC = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 2)
        let walkOut = makeEntry(playlistID: playlist.id, trackID: track.id, role: .walkOut, position: 3)
        try save(playlist: playlist, entries: [mainA, mainB, mainC, walkOut], into: env)
        let vm = makeViewModel(playlistID: playlist.id, environment: env)

        XCTAssertTrue(vm.moveEntry(id: mainC.id, beforeOrAfter: mainA.id, after: false))
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainC.id, mainA.id, mainB.id, walkOut.id])
        XCTAssertTrue(vm.moveEntry(id: mainA.id, beforeOrAfter: mainB.id, after: true))
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainC.id, mainB.id, mainA.id, walkOut.id])
        XCTAssertTrue(vm.moveEntry(id: mainB.id, beforeOrAfter: walkOut.id, after: true))
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainC.id, mainA.id, walkOut.id, mainB.id])
        XCTAssertEqual(vm.snapshot.entries.map(\.role), [.main, .main, .walkOut, .walkOut])
        XCTAssertFalse(vm.moveEntry(id: mainA.id, beforeOrAfter: mainA.id, after: true))
    }

    func testRemoveEntryDoesNotDeleteTrack() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .main, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, role: .main, position: 1)
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entryA.id,
            startSeconds: 1,
            endSeconds: nil,
            text: "Cue",
            tag: nil
        )
        let edit = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entryA.id,
            kind: .level,
            startSeconds: 0,
            endSeconds: nil,
            gainDB: 2
        )
        let segment = TrackSegment(
            id: UUID(),
            trackID: trackA.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        try save(
            playlist: playlist,
            entries: [entryA, entryB],
            cues: [cue],
            edits: [edit],
            segmentsByTrack: [trackA.id: [segment]],
            into: env
        )

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertTrue(vm.removeEntries(ids: [entryA.id]))

        XCTAssertEqual(vm.snapshot.entries.map(\.id), [entryB.id])
        XCTAssertEqual(vm.snapshot.entries.map(\.position), [0])
        XCTAssertTrue(vm.snapshot.cues.isEmpty)
        XCTAssertTrue(vm.snapshot.edits.isEmpty)

        let loadedTrack = try XCTUnwrap(try env.libraryRepository.loadTrack(id: trackA.id))
        XCTAssertEqual(loadedTrack.status, .present)
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: trackA.id), [segment])
        try assertPersisted(vm.snapshot, environment: env)

        let persistedCues = try env.playlistRepository.loadSnapshot(playlistID: playlist.id).cues
        XCTAssertTrue(persistedCues.isEmpty)
        XCTAssertEqual(try env.libraryRepository.loadTracks().map(\.id).sorted(by: { $0.uuidString < $1.uuidString }),
                       [trackA.id, trackB.id].sorted(by: { $0.uuidString < $1.uuidString }))
    }

    func testAddTracksAppendsToMainDefaultJoin() throws {
        let env = try makeEnvironment()
        let walkInTrack = try importTrack(seconds: 1, frequency: 200, into: env)
        let mainTrack = try importTrack(seconds: 1, frequency: 220, into: env)
        let walkOutTrack = try importTrack(seconds: 1, frequency: 240, into: env)
        let newA = try importTrack(seconds: 1, frequency: 260, into: env)
        let newB = try importTrack(seconds: 1, frequency: 280, into: env)
        let newWalkIn = try importTrack(seconds: 1, frequency: 300, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: walkInTrack.id, role: .walkIn, position: 0)
        let main = makeEntry(playlistID: playlist.id, trackID: mainTrack.id, role: .main, position: 1)
        let walkOut = makeEntry(playlistID: playlist.id, trackID: walkOutTrack.id, role: .walkOut, position: 2)
        try save(playlist: playlist, entries: [walkIn, main, walkOut], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertTrue(vm.addTracks([newA.id, newB.id]))

        XCTAssertEqual(vm.snapshot.entries.map(\.role), [.walkIn, .main, .main, .main, .walkOut])
        XCTAssertEqual(
            vm.snapshot.entries.map(\.trackID),
            [walkInTrack.id, mainTrack.id, newA.id, newB.id, walkOutTrack.id]
        )
        XCTAssertEqual(vm.snapshot.entries.map(\.position), [0, 1, 2, 3, 4])
        XCTAssertEqual(vm.snapshot.entries[2].join, .crossfade1s)
        XCTAssertEqual(vm.snapshot.entries[3].join, .crossfade1s)
        XCTAssertEqual(vm.snapshot.entries[2].titleOverride, nil)
        XCTAssertEqual(vm.snapshot.entries[2].subtitle, "")
        XCTAssertEqual(vm.snapshot.entries[2].brief, "")

        XCTAssertTrue(vm.addTracks([newWalkIn.id], role: .walkIn))
        XCTAssertEqual(
            vm.snapshot.entries.map(\.trackID),
            [walkInTrack.id, newWalkIn.id, mainTrack.id, newA.id, newB.id, walkOutTrack.id]
        )
        XCTAssertEqual(vm.snapshot.entries.map(\.position), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(vm.snapshot.entries[1].join, .crossfade1s)

        try assertPersisted(vm.snapshot, environment: env)
    }

    func testTombstoneRemainsWithCuesEditsUntilExplicitRemove() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 0)
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 0.5,
            endSeconds: nil,
            text: "Hold",
            tag: .steady
        )
        let edit = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 1,
            endSeconds: 2,
            gainDB: 0
        )
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        try save(
            playlist: playlist,
            entries: [entry],
            cues: [cue],
            edits: [edit],
            segmentsByTrack: [track.id: [segment]],
            into: env
        )
        try env.libraryRepository.markTrackDeleted(id: track.id)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(vm.snapshot.entries.map(\.id), [entry.id])
        XCTAssertEqual(vm.track(for: entry.id)?.status, .deleted)
        XCTAssertEqual(vm.cues(for: entry.id), [cue])
        XCTAssertEqual(vm.edits(for: entry.id), [edit])
        XCTAssertEqual(vm.segments(for: entry.id), [segment])

        let preflight = vm.preflight()
        XCTAssertEqual(preflight.unavailableEntryIDs, [entry.id])
        XCTAssertEqual(preflight.playableEntryCount, 0)
        XCTAssertFalse(preflight.canContinueSkippingUnavailable)
        XCTAssertTrue(preflight.blocksLive)
        XCTAssertEqual(vm.mainDuration, 0)
        XCTAssertEqual(vm.catalogSummary.duration, 0)
        XCTAssertTrue(vm.catalogSummary.hasUnavailable)
        XCTAssertTrue(vm.playbackProgram(skipUnavailable: true).entries.isEmpty)
        XCTAssertEqual(vm.playbackProgram(skipUnavailable: false).mainDuration, 0)

        XCTAssertEqual(try env.playlistRepository.loadSnapshot(playlistID: playlist.id).cues, [cue])
        XCTAssertEqual(try env.playlistRepository.loadSnapshot(playlistID: playlist.id).edits, [edit])

        XCTAssertTrue(vm.removeEntries(ids: [entry.id]))
        XCTAssertTrue(vm.snapshot.entries.isEmpty)
        XCTAssertTrue(vm.snapshot.cues.isEmpty)
        XCTAssertTrue(vm.snapshot.edits.isEmpty)
        XCTAssertEqual(try env.libraryRepository.loadTrack(id: track.id)?.status, .deleted)
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])
        try assertPersisted(vm.snapshot, environment: env)
    }

    func testPreflightBlocksAllUnavailableAndAllowsExplicitContinue() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .walkIn, position: 0)
        let main = makeEntry(playlistID: playlist.id, trackID: trackB.id, role: .main, position: 1)
        try save(playlist: playlist, entries: [walkIn, main], into: env)

        let emptyPlaylist = try env.playlistRepository.createPlaylist(name: "Empty")
        let singlePlaylist = try env.playlistRepository.createPlaylist(name: "Single")
        let singleEntry = makeEntry(playlistID: singlePlaylist.id, trackID: trackA.id, position: 0)
        try save(playlist: singlePlaylist, entries: [singleEntry], into: env)

        try env.libraryRepository.markTrackDeleted(id: trackB.id)
        var vm = makeViewModel(playlistID: playlist.id, environment: env)
        var preflight = vm.preflight()
        XCTAssertEqual(preflight.unavailableEntryIDs, [main.id])
        XCTAssertEqual(preflight.playableEntryCount, 1)
        XCTAssertTrue(preflight.canContinueSkippingUnavailable)
        XCTAssertFalse(preflight.blocksLive)

        let emptyVM = makeViewModel(playlistID: emptyPlaylist.id, environment: env)
        let emptyPreflight = emptyVM.preflight()
        XCTAssertEqual(emptyPreflight.unavailableEntryIDs, [])
        XCTAssertEqual(emptyPreflight.playableEntryCount, 0)
        XCTAssertEqual(emptyPreflight.totalEntryCount, 0)
        XCTAssertTrue(emptyPreflight.isEmptyPlaylist)
        XCTAssertFalse(emptyPreflight.canContinueSkippingUnavailable)
        XCTAssertTrue(emptyPreflight.blocksLive)

        let singleVM = makeViewModel(playlistID: singlePlaylist.id, environment: env)
        let singlePreflight = singleVM.preflight()
        XCTAssertEqual(singlePreflight.unavailableEntryIDs, [])
        XCTAssertEqual(singlePreflight.playableEntryCount, 1)
        XCTAssertEqual(singlePreflight.totalEntryCount, 1)
        XCTAssertFalse(singlePreflight.isEmptyPlaylist)
        XCTAssertFalse(singlePreflight.canContinueSkippingUnavailable)
        XCTAssertFalse(singlePreflight.blocksLive)

        try env.libraryRepository.markTrackDeleted(id: trackA.id)
        vm = makeViewModel(playlistID: playlist.id, environment: env)
        preflight = vm.preflight()
        XCTAssertEqual(preflight.unavailableEntryIDs, [walkIn.id, main.id])
        XCTAssertEqual(preflight.playableEntryCount, 0)
        XCTAssertEqual(preflight.totalEntryCount, 2)
        XCTAssertFalse(preflight.isEmptyPlaylist)
        XCTAssertFalse(preflight.canContinueSkippingUnavailable)
        XCTAssertTrue(preflight.blocksLive)
    }

    func testWorkspacePreflightDialogAllUnavailableBlocks() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(
            playlistID: playlist.id,
            trackID: trackA.id,
            role: .walkIn,
            position: 0
        )
        let main = makeEntry(
            playlistID: playlist.id,
            trackID: trackB.id,
            role: .main,
            position: 1
        )
        try save(playlist: playlist, entries: [walkIn, main], into: env)
        try env.libraryRepository.markTrackDeleted(id: trackA.id)
        try env.libraryRepository.markTrackDeleted(id: trackB.id)

        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        vm.requestLiveMode()

        XCTAssertEqual(vm.mode, .edit, "all-unavailable preflight must block Live")
        XCTAssertNil(vm.liveViewModel, "blocked preflight must never build a Live session")
        let dialog = try XCTUnwrap(vm.preflightDialog)
        XCTAssertEqual(dialog.kind, .allUnavailable)
        XCTAssertEqual(dialog.title, "Tracks Are Unavailable")
        XCTAssertEqual(
            dialog.message,
            "Every Track in this Playlist is unavailable. Relink or remove them in Edit Mode before going Live."
        )
        XCTAssertTrue(dialog.blocksLive)
        XCTAssertFalse(dialog.canContinueWithoutUnavailable)
        XCTAssertEqual(dialog.unavailableEntries.map(\.entryID), [walkIn.id, main.id])
        XCTAssertEqual(
            dialog.unavailableEntries.map(\.title),
            [trackA.title, trackB.title]
        )
        XCTAssertTrue(
            dialog.unavailableEntries.allSatisfy { $0.cautionText == "Unavailable" }
        )
        XCTAssertEqual(dialog.backButtonTitle, "Back to Edit")
        XCTAssertNil(dialog.addTracksButtonTitle)
        XCTAssertNil(dialog.continueButtonTitle)
        XCTAssertEqual(engine.playCount, 0)

        vm.continueWithoutUnavailable()
        XCTAssertEqual(vm.mode, .edit, "continue is unavailable when nothing is playable")
        XCTAssertNil(vm.liveViewModel)
        XCTAssertNotNil(vm.preflightDialog)

        vm.dismissPreflightDialog()
        XCTAssertNil(vm.preflightDialog)
        XCTAssertEqual(vm.mode, .edit)
        XCTAssertNil(vm.liveViewModel)
    }

    func testEmptyPlaylistLivePreflightShowsAddTracksState() throws {
        let env = try makeEnvironment()
        let playlist = try env.playlistRepository.createPlaylist(name: "Empty")
        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        XCTAssertFalse(vm.isAddTracksPickerPresented)

        vm.requestLiveMode()

        XCTAssertEqual(vm.mode, .edit, "empty Playlist must not enter Live")
        XCTAssertNil(vm.liveViewModel)
        let dialog = try XCTUnwrap(vm.preflightDialog)
        XCTAssertEqual(dialog.kind, .emptyPlaylist)
        XCTAssertEqual(dialog.title, "Add Tracks to Go Live")
        XCTAssertEqual(dialog.message, "This Playlist is empty. Add Tracks, then go Live.")
        XCTAssertTrue(dialog.unavailableEntries.isEmpty)
        XCTAssertEqual(dialog.backButtonTitle, "Back to Edit")
        XCTAssertEqual(dialog.addTracksButtonTitle, "Add Tracks")
        XCTAssertNil(dialog.continueButtonTitle)
        XCTAssertTrue(dialog.blocksLive)
        XCTAssertFalse(dialog.canContinueWithoutUnavailable)
        XCTAssertTrue(dialog.preflight.isEmptyPlaylist)
        XCTAssertEqual(engine.playCount, 0)

        vm.continueWithoutUnavailable()
        XCTAssertNotNil(vm.preflightDialog, "continue is a no-op for an empty Playlist")
        XCTAssertEqual(vm.mode, .edit)
        XCTAssertNil(vm.liveViewModel)

        vm.presentAddTracksPicker()
        XCTAssertTrue(vm.isAddTracksPickerPresented)

        vm.dismissPreflightDialog()
        XCTAssertNil(vm.preflightDialog)
        XCTAssertTrue(vm.isAddTracksPickerPresented, "picker state stays under explicit control")
        vm.isAddTracksPickerPresented = false
        XCTAssertFalse(vm.isAddTracksPickerPresented)
    }

    func testAddTracksPickerPresentationDefaultsFalse() throws {
        let env = try makeEnvironment()
        let playlist = try env.playlistRepository.createPlaylist(name: "Empty")
        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertFalse(vm.isAddTracksPickerPresented)
    }

    func testContinueWithoutUnavailableBuildsProgramSkippingTombstones() throws {
        let env = try makeEnvironment()
        let walkTrack = try importTrack(seconds: 4, frequency: 220, into: env)
        let missingTrack = try importTrack(seconds: 4, frequency: 330, into: env)
        let mainTrack = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(
            playlistID: playlist.id,
            trackID: walkTrack.id,
            role: .walkIn,
            position: 0
        )
        let missingMain = makeEntry(
            playlistID: playlist.id,
            trackID: missingTrack.id,
            role: .main,
            position: 1
        )
        let playableMain = makeEntry(
            playlistID: playlist.id,
            trackID: mainTrack.id,
            role: .main,
            position: 2
        )
        try save(playlist: playlist, entries: [walkIn, missingMain, playableMain], into: env)
        try env.libraryRepository.markTrackDeleted(id: missingTrack.id)

        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        vm.requestLiveMode()

        XCTAssertEqual(vm.mode, .edit, "partial preflight waits for explicit continue")
        XCTAssertNil(vm.liveViewModel)
        let dialog = try XCTUnwrap(vm.preflightDialog)
        XCTAssertEqual(dialog.kind, .partialUnavailable)
        XCTAssertEqual(dialog.title, "Some Tracks Are Unavailable")
        XCTAssertEqual(
            dialog.message,
            "1 unavailable entry is skipped if you continue. They stay in the Live tracklist marked Unavailable."
        )
        XCTAssertFalse(dialog.blocksLive)
        XCTAssertTrue(dialog.canContinueWithoutUnavailable)
        XCTAssertEqual(dialog.unavailableEntries.map(\.entryID), [missingMain.id])
        XCTAssertEqual(
            dialog.continueButtonTitle,
            "Continue Without Unavailable Tracks"
        )
        XCTAssertEqual(dialog.backButtonTitle, "Back to Edit")
        XCTAssertNil(dialog.addTracksButtonTitle)

        let plan = vm.liveLaunchPlan(skipUnavailable: true)
        XCTAssertEqual(plan.program.entries.map(\.id), [walkIn.id, playableMain.id])
        XCTAssertEqual(
            plan.traversal.entries.map(\.id),
            [walkIn.id, missingMain.id, playableMain.id]
        )
        let skipped = try XCTUnwrap(plan.traversal.entry(forEntryID: missingMain.id))
        XCTAssertTrue(skipped.isTombstone)
        XCTAssertTrue(skipped.isSkipped)
        XCTAssertEqual(plan.skippedUnavailableCount, 1)
        XCTAssertEqual(plan.info.traversal, plan.traversal)

        vm.continueWithoutUnavailable()

        XCTAssertNil(vm.preflightDialog)
        XCTAssertEqual(vm.mode, .live)
        let live = try XCTUnwrap(vm.liveViewModel)
        XCTAssertEqual(engine.playCount, 0, "Continue never autoplays")
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertEqual(live.currentProgramEntryID, walkIn.id)
        XCTAssertEqual(
            live.entries.map(\.id),
            [walkIn.id, missingMain.id, playableMain.id]
        )
        let skippedLive = try XCTUnwrap(live.entries.first { $0.id == missingMain.id })
        XCTAssertTrue(skippedLive.isTombstone)
        XCTAssertTrue(skippedLive.isSkipped)
        XCTAssertEqual(live.cautionUnavailableCount, 1)
    }

    func testEditLiveRoundTripPreservesPosition() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 20, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(
            playlistID: playlist.id,
            trackID: track.id,
            position: 0,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        try save(playlist: playlist, entries: [entry], into: env)

        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        vm.selectEntry(id: entry.id)
        vm.editPreview.seek(effectiveTime: 5)
        XCTAssertEqual(vm.editPreview.effectivePosition, 5, accuracy: 0.01)
        XCTAssertEqual(vm.editPreview.sourcePosition, 5, accuracy: 0.01)

        vm.requestLiveMode()

        XCTAssertEqual(vm.mode, .live)
        let live = try XCTUnwrap(vm.liveViewModel)
        XCTAssertEqual(engine.playCount, 0, "entering Live never autoplays")
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertEqual(live.currentProgramEntryID, entry.id)
        XCTAssertEqual(
            live.currentEffectivePosition,
            0,
            accuracy: 0.01,
            "first Go Live starts at sequence start, not the Edit playhead"
        )
        XCTAssertEqual(live.currentSourceSeconds, 0, accuracy: 0.01)

        live.resume()
        XCTAssertEqual(engine.playCount, 1)
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 12
        live.tick()
        XCTAssertEqual(live.currentEffectivePosition, 12, accuracy: 0.01)
        XCTAssertEqual(live.currentSourceSeconds, 12, accuracy: 0.01)
        XCTAssertEqual(
            live.currentLogicalPosition,
            LivePosition(entryID: entry.id, effectivePosition: 12)
        )

        // Hold-to-edit unlock asks first while playback is active; confirming
        // returns to Edit at the preserved live position.
        live.onUnlock?()
        XCTAssertEqual(vm.pendingLiveExitConfirmation, .returnToEdit)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)
        vm.confirmLiveExitConfirmation()
        XCTAssertNil(vm.pendingLiveExitConfirmation)

        XCTAssertEqual(vm.mode, .edit)
        XCTAssertEqual(vm.selectedEntryID, entry.id)
        XCTAssertFalse(vm.editPreview.isPlaying)
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
        XCTAssertEqual(vm.editPreview.effectivePosition, 12, accuracy: 0.01)
        XCTAssertEqual(vm.editPreview.sourcePosition, 12, accuracy: 0.01)
        XCTAssertEqual(vm.waveformEditor.playheadSourceSeconds, 12, accuracy: 0.01)

        // Re-entering Live resumes the preserved logical/effective position paused.
        vm.requestLiveMode()
        XCTAssertEqual(vm.mode, .live)
        XCTAssertTrue(vm.liveViewModel === live)
        XCTAssertEqual(engine.playCount, 1, "re-entry never autoplays")
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertEqual(live.currentProgramEntryID, entry.id)
        XCTAssertEqual(live.currentEffectivePosition, 12, accuracy: 0.01)
        XCTAssertEqual(live.currentSourceSeconds, 12, accuracy: 0.01)

        // Leave, edit a Hard Cut in Edit, and re-enter: replaceProgram keeps
        // logical Effective 12 paused and shifts Source to 20 (cut 2–10).
        live.onUnlock?()
        XCTAssertEqual(vm.mode, .edit)
        XCTAssertTrue(vm.insertHardCut(entryID: entry.id, startSeconds: 2, endSeconds: 10))
        XCTAssertEqual(vm.editPreview.sourcePosition, 12, accuracy: 0.1)

        vm.requestLiveMode()
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(engine.playCount, 1, "rebuild after edits never autoplays")
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertEqual(live.currentProgramEntryID, entry.id)
        XCTAssertEqual(live.currentEffectivePosition, 12, accuracy: 0.01)
        XCTAssertEqual(live.currentSourceSeconds, 20, accuracy: 0.01)
    }

    func testRequestLiveExitWhilePlayingWaitsForConfirmationAndCancelPreservesPlayback() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        let engine = fixture.engine
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()
        XCTAssertEqual(live.state, .playing)
        XCTAssertEqual(engine.playCount, 1)
        live.noteManualScroll()
        live.toggleScrubUnlock()
        XCTAssertFalse(live.autoFollowActive)
        XCTAssertTrue(live.isScrubUnlocked)
        let pauseCount = engine.pauseCount

        vm.requestLiveExit(.returnToEdit)

        XCTAssertEqual(vm.pendingLiveExitConfirmation, .returnToEdit)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing, "a pending confirmation must not stop playback")
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(engine.pauseCount, pauseCount)
        XCTAssertFalse(live.autoFollowActive)
        XCTAssertTrue(live.isScrubUnlocked)

        vm.cancelLiveExitConfirmation()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing, "cancel leaves playback running")
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(engine.pauseCount, pauseCount)
        XCTAssertFalse(live.autoFollowActive, "cancel must not deactivate the Live session")
        XCTAssertTrue(live.isScrubUnlocked, "cancel must not deactivate the Live session")
    }

    func testCancelLiveExitRestoresIdleUnlockProgressWithoutChangingPlayback() throws {
        let env = try makeEnvironment()
        let engine = WorkspaceFakeEngine()
        let clock = RecoveryFakeClock()
        let journal = PlaybackJournal(store: env.store, assertOnError: false)
        let output = FakeOutputProvider(info: LiveOutputInfo(name: "Test", kind: .wired))
        let factory: LiveSessionFactory = { plan in
            let controller = RecoveryController(
                engine: engine,
                journal: journal,
                clock: clock,
                outputName: { output.currentOutput().name }
            )
            return LiveViewModel(
                controller: controller,
                engine: engine,
                playlistID: plan.playlistID,
                program: plan.program,
                info: plan.info,
                outputProvider: output,
                sleep: SilentSleep(),
                now: { clock.now }
            )
        }
        let fixture = try makeSingleEntryLiveWorkspace(
            in: env,
            engine: engine,
            liveSessionFactory: factory
        )
        let vm = fixture.vm
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()
        XCTAssertEqual(live.state, .playing)
        let pauseCount = engine.pauseCount
        let playCount = engine.playCount

        live.beginUnlockHold()
        clock.now = clock.now.addingTimeInterval(1.3)
        XCTAssertTrue(live.continueUnlockHold())
        XCTAssertEqual(live.unlockProgress, 1)
        XCTAssertEqual(vm.pendingLiveExitConfirmation, .returnToEdit)
        XCTAssertEqual(live.state, .playing)

        vm.cancelLiveExitConfirmation()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(live.unlockProgress, 0)
        XCTAssertFalse(live.isUnlocking)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)
        XCTAssertEqual(engine.pauseCount, pauseCount)
        XCTAssertEqual(engine.playCount, playCount)
    }

    func testConfirmingReturnToEditWhilePlayingReturnsToEdit() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        let engine = fixture.engine
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()
        let pauseBefore = engine.pauseCount

        vm.requestLiveExit(.returnToEdit)
        XCTAssertEqual(vm.pendingLiveExitConfirmation, .returnToEdit)
        vm.confirmLiveExitConfirmation()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(vm.mode, .edit)
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertGreaterThan(engine.pauseCount, pauseBefore)
        XCTAssertEqual(vm.selectedEntryID, fixture.entry.id)
        XCTAssertFalse(vm.editPreview.isPlaying)
    }

    func testConfirmingCloseWorkspaceInvokesInjectedCallback() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        var closeCount = 0
        vm.onRequestCloseWorkspace = { closeCount += 1 }
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()

        vm.requestLiveExit(.closeWorkspace)

        XCTAssertEqual(vm.pendingLiveExitConfirmation, .closeWorkspace)
        XCTAssertEqual(closeCount, 0)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)

        vm.confirmLiveExitConfirmation()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(closeCount, 1)
        XCTAssertEqual(vm.mode, .live, "the close callback owns teardown")
        XCTAssertEqual(live.state, .playing)
    }

    func testReadyPausedSessionExitsWithoutConfirmation() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        XCTAssertEqual(live.viewState.banner.kind, .readyPaused)

        vm.requestLiveExit(.returnToEdit)

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(vm.mode, .edit)
    }

    func testReadyPausedCloseWorkspaceExitsWithoutConfirmation() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        var closeCount = 0
        vm.onRequestCloseWorkspace = { closeCount += 1 }
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        XCTAssertEqual(live.viewState.banner.kind, .readyPaused)
        let pauseCount = fixture.engine.pauseCount
        let playCount = fixture.engine.playCount

        vm.requestLiveExit(.closeWorkspace)

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(closeCount, 1)
        XCTAssertEqual(fixture.engine.pauseCount, pauseCount)
        XCTAssertEqual(fixture.engine.playCount, playCount)
    }

    func testPreflightDismissAndContinueClearPendingLiveExit() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()

        vm.requestLiveExit(.returnToEdit)
        XCTAssertEqual(vm.pendingLiveExitConfirmation, .returnToEdit)

        vm.dismissPreflightDialog()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)

        vm.requestLiveExit(.closeWorkspace)
        XCTAssertEqual(vm.pendingLiveExitConfirmation, .closeWorkspace)

        vm.continueWithoutUnavailable()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)
    }

    func testCompleteSessionExitsWithoutConfirmation() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        let engine = fixture.engine
        var closeCount = 0
        vm.onRequestCloseWorkspace = { closeCount += 1 }
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 20
        live.tick()
        live.tick()
        XCTAssertEqual(live.state, .complete)
        XCTAssertEqual(live.viewState.banner.kind, .complete)

        vm.requestLiveExit(.closeWorkspace)

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(closeCount, 1)
    }

    func testRequestEditModeWhilePlayingWaitsForConfirmation() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()

        vm.requestEditMode()

        XCTAssertEqual(vm.pendingLiveExitConfirmation, .returnToEdit)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)

        vm.confirmLiveExitConfirmation()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(vm.mode, .edit)
    }

    func testRequestLiveExitIsNoOpOutsideLive() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        var closeCount = 0
        vm.onRequestCloseWorkspace = { closeCount += 1 }

        vm.requestLiveExit(.returnToEdit)
        vm.requestLiveExit(.closeWorkspace)

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(closeCount, 0)
        XCTAssertEqual(vm.mode, .edit)
    }

    func testUnlockHoldWhilePlayingRoutesThroughConfirmation() throws {
        let env = try makeEnvironment()
        let fixture = try makeSingleEntryLiveWorkspace(in: env)
        let vm = fixture.vm
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()

        live.onUnlock?()

        XCTAssertEqual(vm.pendingLiveExitConfirmation, .returnToEdit)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)

        vm.cancelLiveExitConfirmation()

        XCTAssertNil(vm.pendingLiveExitConfirmation)
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .playing)
    }

    func testLiveReentryRebuildsPlanWhenSecondTrackBecomesUnavailable() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let trackC = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let hardCut = Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: trackA.id,
            position: 0,
            join: hardCut
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: trackB.id,
            position: 1,
            join: hardCut
        )
        let mainC = makeEntry(
            playlistID: playlist.id,
            trackID: trackC.id,
            position: 2,
            join: hardCut
        )
        try save(playlist: playlist, entries: [mainA, mainB, mainC], into: env)
        try env.libraryRepository.markTrackDeleted(id: trackB.id)

        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        vm.reload()
        vm.requestLiveMode()
        let firstDialog = try XCTUnwrap(vm.preflightDialog)
        XCTAssertEqual(firstDialog.unavailableEntries.map(\.entryID), [mainB.id])
        vm.continueWithoutUnavailable()
        let live = try XCTUnwrap(vm.liveViewModel)
        XCTAssertEqual(live.cautionUnavailableCount, 1)
        XCTAssertEqual(
            live.info.traversal.entry(forEntryID: mainC.id)?.isTombstone,
            false
        )
        XCTAssertEqual(
            live.info.traversal.entry(forEntryID: mainC.id)?.programItemIndices.isEmpty,
            false
        )
        XCTAssertEqual(engine.playCount, 0)

        live.onUnlock?()
        XCTAssertEqual(vm.mode, .edit)

        // A second Track becomes unavailable while the session already had
        // skipUnavailable == true; the next Live entry must rebuild the plan.
        try env.libraryRepository.markTrackDeleted(id: trackC.id)
        vm.reload()
        vm.requestLiveMode()
        let secondDialog = try XCTUnwrap(vm.preflightDialog)
        XCTAssertEqual(
            secondDialog.unavailableEntries.map(\.entryID),
            [mainB.id, mainC.id]
        )
        XCTAssertTrue(secondDialog.canContinueWithoutUnavailable)
        vm.continueWithoutUnavailable()

        XCTAssertEqual(vm.mode, .live)
        XCTAssertTrue(vm.liveViewModel === live)
        XCTAssertEqual(live.cautionUnavailableCount, 2)
        let traversal = live.info.traversal
        XCTAssertEqual(
            traversal.entries.map(\.id),
            [mainA.id, mainB.id, mainC.id],
            "skipped tombstones stay in the Live list"
        )
        XCTAssertEqual(traversal.entry(forEntryID: mainB.id)?.isSkipped, true)
        let skippedC = try XCTUnwrap(traversal.entry(forEntryID: mainC.id))
        XCTAssertTrue(skippedC.isTombstone)
        XCTAssertTrue(skippedC.isSkipped)
        XCTAssertTrue(
            skippedC.programItemIndices.isEmpty,
            "rebuilt plan must stop referencing the newly unavailable Track"
        )
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertEqual(engine.playCount, 0)
    }

    func testLiveReentryRebuildsPlanWhenSkippedTrackBecomesAvailable() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let trackC = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let hardCut = Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: trackA.id,
            position: 0,
            join: hardCut
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: trackB.id,
            position: 1,
            join: hardCut
        )
        let mainC = makeEntry(
            playlistID: playlist.id,
            trackID: trackC.id,
            position: 2,
            join: hardCut
        )
        try save(playlist: playlist, entries: [mainA, mainB, mainC], into: env)
        try env.libraryRepository.markTrackDeleted(id: trackB.id)
        try env.libraryRepository.markTrackDeleted(id: trackC.id)

        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        vm.reload()
        vm.requestLiveMode()
        let firstDialog = try XCTUnwrap(vm.preflightDialog)
        XCTAssertEqual(
            firstDialog.unavailableEntries.map(\.entryID),
            [mainB.id, mainC.id]
        )
        vm.continueWithoutUnavailable()
        let live = try XCTUnwrap(vm.liveViewModel)
        XCTAssertEqual(live.cautionUnavailableCount, 2)
        XCTAssertTrue(live.info.traversal.entry(forEntryID: mainC.id)?.isSkipped == true)

        live.onUnlock?()
        XCTAssertEqual(vm.mode, .edit)

        // Relink skipped Track C while still skipping Track B.
        let sourceC = try XCTUnwrap(vm.track(forTrackID: trackC.id)?.sourcePath)
        try env.libraryRepository.updateTrackAfterLocate(
            id: trackC.id,
            url: sourceC,
            mode: .reference
        )
        vm.reload()
        vm.requestLiveMode()
        let secondDialog = try XCTUnwrap(vm.preflightDialog)
        XCTAssertEqual(secondDialog.unavailableEntries.map(\.entryID), [mainB.id])
        vm.continueWithoutUnavailable()

        XCTAssertEqual(vm.mode, .live)
        XCTAssertTrue(vm.liveViewModel === live)
        XCTAssertEqual(live.cautionUnavailableCount, 1)
        let traversal = live.info.traversal
        XCTAssertEqual(traversal.entries.map(\.id), [mainA.id, mainB.id, mainC.id])
        let relinkedC = try XCTUnwrap(traversal.entry(forEntryID: mainC.id))
        XCTAssertFalse(relinkedC.isTombstone)
        XCTAssertFalse(relinkedC.isSkipped)
        XCTAssertFalse(
            relinkedC.programItemIndices.isEmpty,
            "rebuilt plan must include the Track that became available again"
        )
        XCTAssertEqual(traversal.entry(forEntryID: mainB.id)?.isSkipped, true)
        XCTAssertNotEqual(live.state, .playing)
        XCTAssertEqual(engine.playCount, 0)
    }

    func testCueTimestampLabelsShowInCutAndEffectiveShift() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 8, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertTrue(vm.insertHardCut(
            PlaylistEdit(
                id: UUID(),
                playlistID: playlist.id,
                entryID: entry.id,
                kind: .hardCut,
                startSeconds: 2,
                endSeconds: 4,
                gainDB: 0
            )
        ))
        let rangeCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 1,
            endSeconds: 5,
            text: "Span",
            tag: .build
        )
        let inCutCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 3,
            endSeconds: nil,
            text: "Inside",
            tag: nil
        )
        let shiftedCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 5,
            endSeconds: nil,
            text: "Shifted",
            tag: nil
        )
        XCTAssertTrue(vm.insertCue(rangeCue))
        XCTAssertTrue(vm.insertCue(inCutCue))
        XCTAssertTrue(vm.insertCue(shiftedCue))

        let cues = vm.cues(for: entry.id)
        XCTAssertEqual(cues.map(\.id), [rangeCue.id, inCutCue.id, shiftedCue.id])
        let labels = vm.cueLabels(for: entry.id)
        XCTAssertEqual(labels.count, 3)

        XCTAssertFalse(labels[0].isInCut)
        XCTAssertEqual(labels[0].sourceText, "0:01–0:05")
        XCTAssertEqual(labels[0].effectiveText, "0:01–0:03")
        XCTAssertEqual(labels[0].editText, "0:01–0:05 → effective 0:01–0:03")
        XCTAssertEqual(labels[0].liveText, "0:01–0:03")

        XCTAssertTrue(labels[1].isInCut)
        XCTAssertEqual(labels[1].sourceText, "0:03")
        XCTAssertNil(labels[1].effectiveText)
        XCTAssertEqual(labels[1].editText, "0:03 · Inside a Hard Cut")
        XCTAssertEqual(labels[1].liveText, "Inside a Hard Cut")

        XCTAssertFalse(labels[2].isInCut)
        XCTAssertEqual(labels[2].sourceText, "0:05")
        XCTAssertEqual(labels[2].effectiveText, "0:03")
        XCTAssertEqual(labels[2].editText, "0:05 → effective 0:03")
        XCTAssertEqual(labels[2].liveText, "0:03")
    }

    func testEffectiveMainDurationExcludesWalkAndCrossfadeOverlap() throws {
        let env = try makeEnvironment()
        let walkInTrack = try importTrack(seconds: 2, frequency: 200, into: env)
        let mainATrack = try importTrack(seconds: 3, frequency: 220, into: env)
        let mainBTrack = try importTrack(seconds: 2, frequency: 240, into: env)
        let mainCTrack = try importTrack(seconds: 2, frequency: 260, into: env)
        let mainDTrack = try importTrack(seconds: 2, frequency: 280, into: env)
        let walkOutTrack = try importTrack(seconds: 2, frequency: 300, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: walkInTrack.id, role: .walkIn, position: 0)
        var mainA = makeEntry(playlistID: playlist.id, trackID: mainATrack.id, role: .main, position: 1)
        mainA.join = .crossfade1s
        var mainB = makeEntry(playlistID: playlist.id, trackID: mainBTrack.id, role: .main, position: 2)
        mainB.join = Join(mode: .fadeOutIn, outSeconds: 2, inSeconds: 2, beatSnap: false)
        var mainC = makeEntry(playlistID: playlist.id, trackID: mainCTrack.id, role: .main, position: 3)
        mainC.join = Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        let mainD = makeEntry(playlistID: playlist.id, trackID: mainDTrack.id, role: .main, position: 4)
        let walkOut = makeEntry(playlistID: playlist.id, trackID: walkOutTrack.id, role: .walkOut, position: 5)
        let cutA = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainA.id,
            kind: .hardCut,
            startSeconds: 1,
            endSeconds: 2,
            gainDB: 0
        )
        let cutD = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainD.id,
            kind: .hardCut,
            startSeconds: 0,
            endSeconds: 2,
            gainDB: 0
        )
        try save(
            playlist: playlist,
            entries: [walkIn, mainA, mainB, mainC, mainD, walkOut],
            edits: [cutA, cutD],
            into: env
        )

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(vm.effectiveDuration(for: walkIn.id), 2, accuracy: 1e-6)
        XCTAssertEqual(vm.effectiveDuration(for: mainA.id), 2, accuracy: 1e-6)
        XCTAssertEqual(vm.effectiveDuration(for: mainB.id), 2, accuracy: 1e-6)
        XCTAssertEqual(vm.effectiveDuration(for: mainC.id), 2, accuracy: 1e-6)
        XCTAssertEqual(vm.effectiveDuration(for: mainD.id), 0, accuracy: 1e-6)
        XCTAssertEqual(vm.effectiveDuration(for: walkOut.id), 2, accuracy: 1e-6)

        XCTAssertEqual(vm.mainDuration, 5, accuracy: 1e-6)
        XCTAssertEqual(vm.catalogSummary.duration, 5, accuracy: 1e-6)
        XCTAssertEqual(vm.catalogSummary.entryCount, 6)
        XCTAssertEqual(vm.catalogSummary.coverTrackIDs, [mainA.trackID, mainB.trackID, mainC.trackID, mainD.trackID])
        XCTAssertEqual(vm.playbackProgram(skipUnavailable: true).mainDuration, 5, accuracy: 1e-6)
    }

    func testSegmentEditUpdatesAllPlaylistsUsingTrack() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let firstPlaylist = try env.playlistRepository.createPlaylist(name: "First")
        let secondPlaylist = try env.playlistRepository.createPlaylist(name: "Second")
        let firstEntry = makeEntry(playlistID: firstPlaylist.id, trackID: track.id, position: 0)
        let secondEntryA = makeEntry(playlistID: secondPlaylist.id, trackID: track.id, position: 0)
        let secondEntryB = makeEntry(playlistID: secondPlaylist.id, trackID: track.id, position: 1)
        try save(playlist: firstPlaylist, entries: [firstEntry], into: env)
        try save(playlist: secondPlaylist, entries: [secondEntryA, secondEntryB], into: env)

        let firstVM = makeViewModel(playlistID: firstPlaylist.id, environment: env)
        var callbacks: [([TrackSegment])] = []
        firstVM.onSegmentsChanged = { trackID, segments in
            XCTAssertEqual(trackID, track.id)
            callbacks.append(segments)
        }

        var segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        XCTAssertTrue(firstVM.insertSegment(segment))
        XCTAssertEqual(firstVM.segments(for: firstEntry.id), [segment])
        XCTAssertEqual(callbacks, [[segment]])
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])

        let secondVM = makeViewModel(playlistID: secondPlaylist.id, environment: env)
        XCTAssertEqual(secondVM.snapshot.segmentsByTrack[track.id], [segment])
        XCTAssertEqual(secondVM.segments(for: secondEntryA.id), [segment])
        XCTAssertEqual(secondVM.segments(for: secondEntryB.id), [segment])

        segment.endSeconds = 2
        segment.name = "Sprint"
        segment.tag = .build
        XCTAssertTrue(secondVM.updateSegment(segment))
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])

        firstVM.reload()
        XCTAssertEqual(firstVM.segments(for: firstEntry.id), [segment])
        XCTAssertFalse(firstVM.canUndo)
        XCTAssertFalse(firstVM.canRedo)
        firstVM.undo()
        firstVM.redo()
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])

        secondVM.undo()
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [
            TrackSegment(
                id: segment.id,
                trackID: track.id,
                startSeconds: 0.5,
                endSeconds: 1.5,
                name: "Peak",
                tag: .drop
            )
        ])
        firstVM.reload()
        XCTAssertEqual(firstVM.segments(for: firstEntry.id).first?.name, "Peak")
    }

    func testSessionUndoDoesNotPersistAcrossNewViewModel() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)

        let firstVM = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertTrue(firstVM.setPresentation(entryID: entry.id, title: "Edited", subtitle: "", brief: ""))
        XCTAssertTrue(firstVM.canUndo)

        let secondVM = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(secondVM.snapshot.entries.first?.titleOverride, "Edited")
        XCTAssertFalse(secondVM.canUndo)
        XCTAssertFalse(secondVM.canRedo)
        secondVM.undo()
        secondVM.redo()
        XCTAssertEqual(secondVM.snapshot.entries.first?.titleOverride, "Edited")
        XCTAssertEqual(
            try env.playlistRepository.loadSnapshot(playlistID: playlist.id).entries.first?.titleOverride,
            "Edited"
        )

        firstVM.undo()
        let thirdVM = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(thirdVM.snapshot.entries.first?.titleOverride, nil)
        XCTAssertFalse(thirdVM.canUndo)
        XCTAssertFalse(thirdVM.canRedo)
    }
    func testEntryRemovalAndUndoDoNotEmitFalseSegmentCallbacks() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        try save(
            playlist: playlist,
            entries: [entry],
            segmentsByTrack: [track.id: [segment]],
            into: env
        )

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        var callbacks: [(UUID, [TrackSegment])] = []
        vm.onSegmentsChanged = { trackID, segments in
            callbacks.append((trackID, segments))
        }

        XCTAssertTrue(vm.removeEntries(ids: [entry.id]))
        XCTAssertTrue(callbacks.isEmpty)
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])

        vm.undo()
        XCTAssertTrue(callbacks.isEmpty)
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])

        XCTAssertTrue(vm.addTracks([track.id]))
        XCTAssertTrue(callbacks.isEmpty)
        vm.undo()
        XCTAssertTrue(callbacks.isEmpty)
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])
    }

    func testReloadAfterExternalSegmentEditClearsStaleHistoryAndPreservesSharedSegments() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let firstPlaylist = try env.playlistRepository.createPlaylist(name: "First")
        let secondPlaylist = try env.playlistRepository.createPlaylist(name: "Second")
        let firstEntry = makeEntry(playlistID: firstPlaylist.id, trackID: track.id, position: 0)
        let secondEntry = makeEntry(playlistID: secondPlaylist.id, trackID: track.id, position: 0)
        try save(playlist: firstPlaylist, entries: [firstEntry], into: env)
        try save(playlist: secondPlaylist, entries: [secondEntry], into: env)

        let firstVM = makeViewModel(playlistID: firstPlaylist.id, environment: env)
        let secondVM = makeViewModel(playlistID: secondPlaylist.id, environment: env)
        var segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        XCTAssertTrue(firstVM.insertSegment(segment))
        XCTAssertTrue(firstVM.canUndo)

        segment.endSeconds = 2
        segment.name = "Sprint"
        XCTAssertTrue(secondVM.updateSegment(segment))
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])

        firstVM.reload()
        XCTAssertEqual(firstVM.segments(for: firstEntry.id), [segment])
        XCTAssertFalse(firstVM.canUndo)
        XCTAssertFalse(firstVM.canRedo)

        firstVM.undo()
        firstVM.redo()
        XCTAssertEqual(firstVM.segments(for: firstEntry.id), [segment])
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])
    }

    func testMutationAfterExternalSegmentEditDoesNotOverwriteSharedSegments() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let firstPlaylist = try env.playlistRepository.createPlaylist(name: "First")
        let secondPlaylist = try env.playlistRepository.createPlaylist(name: "Second")
        let firstEntry = makeEntry(playlistID: firstPlaylist.id, trackID: track.id, position: 0)
        let secondEntry = makeEntry(playlistID: secondPlaylist.id, trackID: track.id, position: 0)
        try save(playlist: firstPlaylist, entries: [firstEntry], into: env)
        try save(playlist: secondPlaylist, entries: [secondEntry], into: env)

        let firstVM = makeViewModel(playlistID: firstPlaylist.id, environment: env)
        let secondVM = makeViewModel(playlistID: secondPlaylist.id, environment: env)
        var segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0.5,
            endSeconds: 1.5,
            name: "Peak",
            tag: .drop
        )
        XCTAssertTrue(firstVM.insertSegment(segment))
        segment.endSeconds = 2
        segment.name = "Sprint"
        XCTAssertTrue(secondVM.updateSegment(segment))

        XCTAssertTrue(firstVM.setPresentation(entryID: firstEntry.id, title: "Edited", subtitle: "", brief: ""))
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])
        XCTAssertEqual(firstVM.segments(for: firstEntry.id), [segment])
        XCTAssertEqual(
            try env.playlistRepository.loadSnapshot(playlistID: firstPlaylist.id).entries.first?.titleOverride,
            "Edited"
        )

        firstVM.undo()
        XCTAssertEqual(try env.libraryRepository.loadSegments(trackID: track.id), [segment])
        XCTAssertEqual(firstVM.snapshot.entries.first?.titleOverride, nil)
        XCTAssertEqual(firstVM.segments(for: firstEntry.id), [segment])
    }

    func testUpdateEditPinsEntryAndKind() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: track.id, position: 1)
        try save(playlist: playlist, entries: [entryA, entryB], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entryA.id,
            kind: .hardCut,
            startSeconds: 1,
            endSeconds: 2,
            gainDB: 0
        )
        var level = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entryB.id,
            kind: .level,
            startSeconds: 0,
            endSeconds: nil,
            gainDB: 3
        )
        XCTAssertTrue(vm.insertHardCut(cut))
        XCTAssertTrue(vm.insertLevel(level))

        level.gainDB = 6
        XCTAssertTrue(vm.updateEdit(level))
        XCTAssertEqual(vm.edits(for: entryB.id).first { $0.id == level.id }?.gainDB, 6)

        var moved = level
        moved.entryID = entryA.id
        moved.gainDB = 9
        XCTAssertFalse(vm.updateEdit(moved))
        XCTAssertEqual(vm.edits(for: entryA.id).map(\.id), [cut.id])
        XCTAssertEqual(vm.edits(for: entryB.id).map(\.id), [level.id])
        XCTAssertEqual(vm.edits(for: entryB.id).first?.gainDB, 6)

        var kindChanged = cut
        kindChanged.kind = .level
        kindChanged.gainDB = 2
        XCTAssertFalse(vm.updateEdit(kindChanged))
        XCTAssertEqual(vm.edits(for: entryA.id).map(\.id), [cut.id])
        XCTAssertEqual(vm.edits(for: entryA.id).first?.kind, .hardCut)

        let persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(persisted.edits.count, 2)
        XCTAssertEqual(Set(persisted.edits.map(\.id)), [cut.id, level.id])
        XCTAssertEqual(persisted.edits.first { $0.id == level.id }?.gainDB, 6)
        XCTAssertEqual(persisted.edits.first { $0.id == cut.id }?.kind, .hardCut)
    }

    func testRestoreEditRemovesEditAndRestoresCutAudio() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 8, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 2,
            endSeconds: 4,
            gainDB: 0
        )
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 3,
            endSeconds: nil,
            text: "Inside",
            tag: nil
        )
        XCTAssertTrue(vm.insertHardCut(cut))
        XCTAssertTrue(vm.insertCue(cue))
        XCTAssertEqual(vm.cueLabels(for: entry.id).first?.isInCut, true)

        XCTAssertTrue(vm.restoreEdit(id: cut.id))
        XCTAssertTrue(vm.edits(for: entry.id).isEmpty)
        XCTAssertEqual(vm.cues(for: entry.id).map(\.id), [cue.id])
        XCTAssertEqual(vm.cueLabels(for: entry.id).first?.isInCut, false)
        XCTAssertEqual(vm.cueLabels(for: entry.id).first?.editText, "0:03")
        XCTAssertTrue(try env.playlistRepository.loadSnapshot(playlistID: playlist.id).edits.isEmpty)

        let level = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .level,
            startSeconds: 0,
            endSeconds: nil,
            gainDB: 3
        )
        XCTAssertTrue(vm.insertLevel(level))
        XCTAssertTrue(vm.restoreEdit(id: level.id))
        XCTAssertTrue(vm.edits(for: entry.id).isEmpty)

        let secondCut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 1,
            endSeconds: 2,
            gainDB: 0
        )
        XCTAssertTrue(vm.insertHardCut(secondCut))
        XCTAssertTrue(vm.deleteEdit(id: secondCut.id))
        XCTAssertTrue(vm.edits(for: entry.id).isEmpty)
        XCTAssertTrue(try env.playlistRepository.loadSnapshot(playlistID: playlist.id).edits.isEmpty)
    }


    func testAutoNormalizeAndJoinCopy() {
        XCTAssertEqual(AutoNormalizeCopy.title, "Auto Normalize")
        XCTAssertEqual(
            AutoNormalizeCopy.explanation,
            "Even out volume: matches every Track to about −16 LUFS. Adjust with Volume (Level) if needed."
        )
        XCTAssertEqual(JoinMode.crossfade.pickerTitle, "Crossfade")
        XCTAssertEqual(JoinMode.fadeOutIn.pickerTitle, "Fade out / in")
        XCTAssertEqual(JoinMode.hardCut.pickerTitle, "No transition (instant)")
        XCTAssertEqual(
            JoinMode.crossfade.transitionHint,
            "Crossfade overlap is trimmed if either Track is cut shorter."
        )
        XCTAssertEqual(
            JoinMode.fadeOutIn.transitionHint,
            "Playlist wall clock counts both entries without overlap."
        )
        XCTAssertEqual(
            JoinMode.hardCut.transitionHint,
            "No fade or overlap between the two entries."
        )
    }

    func testJoinPopoverModesPersistAndValidate() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .main, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, role: .main, position: 1)
        try save(playlist: playlist, entries: [entryA, entryB], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(vm.snapshot.entries.first { $0.id == entryA.id }?.join, .crossfade1s)
        XCTAssertEqual(vm.snapshot.entries.first { $0.id == entryB.id }?.join, .crossfade1s)

        let crossfade = Join(mode: .crossfade, outSeconds: 2.5, inSeconds: 0.5, beatSnap: true)
        XCTAssertTrue(vm.setJoin(entryID: entryA.id, join: crossfade))
        let normalizedCrossfade = Join(mode: .crossfade, outSeconds: 2.5, inSeconds: 2.5, beatSnap: true)
        XCTAssertEqual(vm.snapshot.entries.first { $0.id == entryA.id }?.join, normalizedCrossfade)
        XCTAssertEqual(vm.snapshot.entries.first { $0.id == entryB.id }?.join, .crossfade1s)
        XCTAssertEqual(
            try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
                .entries.first { $0.id == entryA.id }?.join,
            normalizedCrossfade
        )

        let fade = Join(mode: .fadeOutIn, outSeconds: 2.25, inSeconds: 0.75, beatSnap: false)
        XCTAssertTrue(vm.setJoin(entryID: entryA.id, join: fade))
        XCTAssertEqual(vm.snapshot.entries.first { $0.id == entryA.id }?.join, fade)

        let hardCut = Join(mode: .hardCut, outSeconds: 3, inSeconds: 2, beatSnap: true)
        XCTAssertTrue(vm.setJoin(entryID: entryA.id, join: hardCut))
        XCTAssertEqual(
            vm.snapshot.entries.first { $0.id == entryA.id }?.join,
            Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: true)
        )

        let negativeCrossfade = Join(mode: .crossfade, outSeconds: -2, inSeconds: 3, beatSnap: false)
        XCTAssertTrue(vm.setJoin(entryID: entryA.id, join: negativeCrossfade))
        XCTAssertEqual(
            vm.snapshot.entries.first { $0.id == entryA.id }?.join,
            Join(mode: .crossfade, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )

        let nonFinite = Join(mode: .fadeOutIn, outSeconds: .infinity, inSeconds: -1.5, beatSnap: true)
        XCTAssertTrue(vm.setJoin(entryID: entryA.id, join: nonFinite))
        XCTAssertEqual(
            vm.snapshot.entries.first { $0.id == entryA.id }?.join,
            Join(mode: .fadeOutIn, outSeconds: 0, inSeconds: 0, beatSnap: true)
        )

        let second = Join(mode: .fadeOutIn, outSeconds: 1.25, inSeconds: 2.5, beatSnap: true)
        XCTAssertTrue(vm.setJoin(entryID: entryB.id, join: second))
        XCTAssertTrue(vm.setJoin(entryID: entryA.id, join: crossfade))
        let reloaded = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(reloaded.snapshot.entries.first { $0.id == entryA.id }?.join, normalizedCrossfade)
        XCTAssertEqual(reloaded.snapshot.entries.first { $0.id == entryB.id }?.join, second)

        let program = reloaded.playbackProgram(skipUnavailable: true)
        XCTAssertEqual(program.items.first?.fadeInSeconds, 0)
        XCTAssertEqual(program.items.last?.fadeOutSeconds, 0)
    }

    func testPresentationFieldsDefaultTitleToTrackTitleAndPersist() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, name: "Warmup.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        let defaultPresentation = try XCTUnwrap(vm.presentation(for: entry.id))
        XCTAssertEqual(defaultPresentation.title, "Warmup")
        XCTAssertNil(defaultPresentation.titleOverride)
        XCTAssertEqual(defaultPresentation.subtitle, "")
        XCTAssertEqual(defaultPresentation.brief, "")
        XCTAssertFalse(defaultPresentation.isTitleOverridden)

        XCTAssertTrue(
            vm.setPresentation(
                entryID: entry.id,
                title: "  Custom Title  ",
                subtitle: "Subtext",
                brief: "Brief"
            )
        )
        let custom = try XCTUnwrap(vm.presentation(for: entry.id))
        XCTAssertEqual(custom.title, "Custom Title")
        XCTAssertEqual(custom.titleOverride, "Custom Title")
        XCTAssertEqual(custom.subtitle, "Subtext")
        XCTAssertEqual(custom.brief, "Brief")
        XCTAssertTrue(custom.isTitleOverridden)
        let persisted = try env.playlistRepository.loadSnapshot(playlistID: playlist.id).entries.first
        XCTAssertEqual(persisted?.titleOverride, "Custom Title")
        XCTAssertEqual(persisted?.subtitle, "Subtext")
        XCTAssertEqual(persisted?.brief, "Brief")

        XCTAssertTrue(
            vm.setPresentation(
                entryID: entry.id,
                title: "   ",
                subtitle: "Changed",
                brief: "Updated brief"
            )
        )
        let cleared = try XCTUnwrap(vm.presentation(for: entry.id))
        XCTAssertEqual(cleared.title, "Warmup")
        XCTAssertNil(cleared.titleOverride)
        XCTAssertEqual(cleared.subtitle, "Changed")
        XCTAssertEqual(cleared.brief, "Updated brief")
        XCTAssertEqual(
            try env.playlistRepository.loadSnapshot(playlistID: playlist.id).entries.first?.titleOverride,
            nil
        )
        XCTAssertNil(vm.presentation(for: UUID()))

        let reloaded = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(reloaded.presentation(for: entry.id)?.title, "Warmup")
        XCTAssertEqual(reloaded.presentation(for: entry.id)?.subtitle, "Changed")
        XCTAssertEqual(reloaded.presentation(for: entry.id)?.brief, "Updated brief")
    }

    func testAnnotationRowsUseSourceAndEffectiveLabels() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 8, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 2,
            endSeconds: 4,
            gainDB: 0
        )
        let wholeLevel = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .level,
            startSeconds: 0,
            endSeconds: nil,
            gainDB: 3
        )
        let rangeLevel = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .level,
            startSeconds: 5,
            endSeconds: 7,
            gainDB: -1.5
        )
        XCTAssertTrue(vm.insertHardCut(cut))
        XCTAssertTrue(vm.insertLevel(wholeLevel))
        XCTAssertTrue(vm.insertLevel(rangeLevel))

        let rangeCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 1,
            endSeconds: 5,
            text: "Span",
            tag: .build
        )
        let inCutCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 3,
            endSeconds: nil,
            text: "Inside",
            tag: nil
        )
        let shiftedCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 5,
            endSeconds: nil,
            text: "Shifted",
            tag: .drop
        )
        XCTAssertTrue(vm.insertCue(rangeCue))
        XCTAssertTrue(vm.insertCue(inCutCue))
        XCTAssertTrue(vm.insertCue(shiftedCue))

        let cueRows = vm.cueRows(for: entry.id)
        XCTAssertEqual(cueRows.map(\.id), [rangeCue.id, inCutCue.id, shiftedCue.id])
        XCTAssertEqual(cueRows[0].text, "Span")
        XCTAssertEqual(cueRows[0].tag, .build)
        XCTAssertEqual(cueRows[0].label.editText, "0:01–0:05 → effective 0:01–0:03")
        XCTAssertEqual(cueRows[0].label.sourceText, "0:01–0:05")
        XCTAssertEqual(cueRows[0].label.effectiveText, "0:01–0:03")
        XCTAssertFalse(cueRows[0].label.isInCut)
        XCTAssertEqual(cueRows[1].text, "Inside")
        XCTAssertNil(cueRows[1].tag)
        XCTAssertEqual(cueRows[1].label.editText, "0:03 · Inside a Hard Cut")
        XCTAssertTrue(cueRows[1].label.isInCut)
        XCTAssertNil(cueRows[1].label.effectiveText)
        XCTAssertEqual(cueRows[2].text, "Shifted")
        XCTAssertEqual(cueRows[2].tag, .drop)
        XCTAssertEqual(cueRows[2].label.editText, "0:05 → effective 0:03")
        XCTAssertEqual(cueRows[2].label.sourceText, "0:05")
        XCTAssertEqual(cueRows[2].label.effectiveText, "0:03")

        let editRows = vm.editRows(for: entry.id)
        XCTAssertEqual(editRows.count, 3)
        let cutRow = try XCTUnwrap(editRows.first { $0.id == cut.id })
        XCTAssertEqual(cutRow.title, "Hard Cut")
        XCTAssertEqual(cutRow.rangeText, "0:02–0:04")
        XCTAssertEqual(cutRow.statusText, "Inside a Hard Cut")
        XCTAssertEqual(cutRow.detailText, "0:02–0:04 · Inside a Hard Cut")
        XCTAssertEqual(cutRow.actionTitle, "Restore")
        let wholeRow = try XCTUnwrap(editRows.first { $0.id == wholeLevel.id })
        XCTAssertEqual(wholeRow.title, "Volume (Level)")
        XCTAssertEqual(wholeRow.rangeText, "Whole entry")
        XCTAssertEqual(wholeRow.gainText, "+3.0 dB")
        XCTAssertEqual(wholeRow.detailText, "Whole entry · +3.0 dB")
        XCTAssertEqual(wholeRow.actionTitle, "Delete")
        let rangeRow = try XCTUnwrap(editRows.first { $0.id == rangeLevel.id })
        XCTAssertEqual(rangeRow.rangeText, "0:05–0:07")
        XCTAssertEqual(rangeRow.gainText, "-1.5 dB")
        XCTAssertEqual(rangeRow.detailText, "0:05–0:07 · -1.5 dB")

        XCTAssertTrue(vm.deleteCue(id: shiftedCue.id))
        XCTAssertEqual(vm.cueRows(for: entry.id).map(\.id), [rangeCue.id, inCutCue.id])
        XCTAssertTrue(vm.restoreEdit(id: cut.id))
        XCTAssertNil(vm.editRows(for: entry.id).first { $0.id == cut.id })
        XCTAssertTrue(vm.deleteEdit(id: rangeLevel.id))
        XCTAssertEqual(vm.editRows(for: entry.id).map(\.id), [wholeLevel.id])
    }

    func testTombstoneRowShowsCautionAndExcludesFromPlayback() throws {
        let env = try makeEnvironment()
        let walkInTrack = try importTrack(seconds: 4, frequency: 200, name: "Walk In.wav", into: env)
        let mainATrack = try importTrack(seconds: 4, frequency: 220, name: "Main A.wav", into: env)
        let mainBTrack = try importTrack(seconds: 4, frequency: 240, name: "Main B.wav", into: env)
        let walkOutTrack = try importTrack(seconds: 6, frequency: 260, name: "Walk Out.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: walkInTrack.id, role: .walkIn, position: 0)
        let mainA = makeEntry(playlistID: playlist.id, trackID: mainATrack.id, role: .main, position: 1)
        let mainB = makeEntry(playlistID: playlist.id, trackID: mainBTrack.id, role: .main, position: 2)
        let walkOut = makeEntry(playlistID: playlist.id, trackID: walkOutTrack.id, role: .walkOut, position: 3)
        try save(playlist: playlist, entries: [walkIn, mainA, mainB, walkOut], into: env)
        try env.libraryRepository.markTrackDeleted(id: mainBTrack.id)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        let sections = vm.tracklistSections
        XCTAssertEqual(sections.map(\.title), ["Walk-in", "Main", "Walk-out"])
        XCTAssertEqual(sections.map(\.role), [.walkIn, .main, .walkOut])
        XCTAssertEqual(sections[0].rows.map(\.id), [walkIn.id])
        XCTAssertEqual(sections[1].rows.map(\.id), [mainA.id, mainB.id])
        XCTAssertEqual(sections[2].rows.map(\.id), [walkOut.id])

        let tombstone = try XCTUnwrap(sections[1].rows.first { $0.id == mainB.id })
        XCTAssertTrue(tombstone.isUnavailable)
        XCTAssertEqual(tombstone.cautionText, "Unavailable")
        XCTAssertEqual(tombstone.title, "Main B")
        XCTAssertEqual(tombstone.effectiveDuration, 4, accuracy: 1e-6)
        let playableRow = try XCTUnwrap(sections[1].rows.first { $0.id == mainA.id })
        XCTAssertFalse(playableRow.isUnavailable)
        XCTAssertNil(playableRow.cautionText)
        XCTAssertEqual(playableRow.title, "Main A")
        XCTAssertEqual(playableRow.effectiveDuration, 4, accuracy: 1e-6)

        let program = vm.playbackProgram(skipUnavailable: true)
        XCTAssertEqual(program.entries.map(\.id), [walkIn.id, mainA.id, walkOut.id])
        XCTAssertFalse(program.items.contains { $0.sourceItemID == mainB.id })
        XCTAssertEqual(vm.mainDuration, 4, accuracy: 1e-6)
        XCTAssertEqual(vm.preflight().unavailableEntryIDs, [mainB.id])
        XCTAssertEqual(vm.classRemaining(for: mainA.id, effectivePosition: 0), 4, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainA.id, effectivePosition: 3), 1, accuracy: 1e-6)
    }

    func testClassRemainingUsesMainEffectiveMinusCrossfade() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 6, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 240, into: env)
        let trackC = try importTrack(seconds: 4, frequency: 260, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let crossfade2 = Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        let crossfade1 = Join(mode: .crossfade, outSeconds: 1, inSeconds: 1, beatSnap: false)
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: trackA.id,
            role: .main,
            position: 0,
            join: crossfade2
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: trackB.id,
            role: .main,
            position: 1,
            join: crossfade1
        )
        let mainC = makeEntry(playlistID: playlist.id, trackID: trackC.id, role: .main, position: 2)
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainA.id,
            kind: .hardCut,
            startSeconds: 2,
            endSeconds: 4,
            gainDB: 0
        )
        try save(playlist: playlist, entries: [mainA, mainB, mainC], edits: [cut], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(vm.effectiveDuration(for: mainA.id), 4, accuracy: 1e-6)
        XCTAssertEqual(vm.mainDuration, 9, accuracy: 1e-6)
        let clock = vm.classClock(for: mainA.id, effectivePosition: 0)
        XCTAssertEqual(clock.mainWallClockDuration, 9, accuracy: 1e-6)
        XCTAssertEqual(clock.remaining, 9, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainA.id, effectivePosition: 1), 8, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainA.id, effectivePosition: 4), 5, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainB.id, effectivePosition: 0), 7, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainB.id, effectivePosition: 2), 5, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainB.id, effectivePosition: 4), 3, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainC.id, effectivePosition: 0), 4, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainC.id, effectivePosition: 4), 0, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainC.id, effectivePosition: 10), 0, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainC.id, effectivePosition: -2), 4, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: nil, effectivePosition: 0), 9, accuracy: 1e-6)
    }

    func testWalkInWalkoutClockSemantics() throws {
        let env = try makeEnvironment()
        let walkInTrack = try importTrack(seconds: 5, frequency: 180, into: env)
        let mainATrack = try importTrack(seconds: 4, frequency: 220, into: env)
        let mainBTrack = try importTrack(seconds: 4, frequency: 240, into: env)
        let walkOutTrack = try importTrack(seconds: 6, frequency: 260, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(
            playlistID: playlist.id,
            trackID: walkInTrack.id,
            role: .walkIn,
            position: 0,
            join: Join(mode: .crossfade, outSeconds: 3, inSeconds: 3, beatSnap: false)
        )
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: mainATrack.id,
            role: .main,
            position: 1,
            join: Join(mode: .crossfade, outSeconds: 1, inSeconds: 1, beatSnap: false)
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: mainBTrack.id,
            role: .main,
            position: 2,
            join: Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        )
        let walkOut = makeEntry(playlistID: playlist.id, trackID: walkOutTrack.id, role: .walkOut, position: 3)
        try save(playlist: playlist, entries: [walkIn, mainA, mainB, walkOut], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(vm.effectiveDuration(for: walkIn.id), 5, accuracy: 1e-6)
        XCTAssertEqual(vm.effectiveDuration(for: walkOut.id), 6, accuracy: 1e-6)
        XCTAssertEqual(vm.mainDuration, 7, accuracy: 1e-6)
        let walkInClock = vm.classClock(for: walkIn.id, effectivePosition: 2.5)
        XCTAssertEqual(walkInClock.mainWallClockDuration, 7, accuracy: 1e-6)
        XCTAssertEqual(walkInClock.remaining, 7, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: walkIn.id, effectivePosition: 0), 7, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainA.id, effectivePosition: 0), 7, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainB.id, effectivePosition: 0), 4, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: mainB.id, effectivePosition: 4), 0, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: walkOut.id, effectivePosition: 0), 0, accuracy: 1e-6)
        XCTAssertEqual(vm.classRemaining(for: walkOut.id, effectivePosition: 3), 0, accuracy: 1e-6)
    }



    // MARK: - Final review fix-wave regressions

    func testFirstGoLiveIgnoresEditSelectionAndStartsAtSequenceStart() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 12, frequency: 220, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(
            playlistID: playlist.id,
            trackID: track.id,
            role: .walkIn,
            position: 0,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        let main = makeEntry(
            playlistID: playlist.id,
            trackID: track.id,
            role: .main,
            position: 1,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        try save(playlist: playlist, entries: [walkIn, main], into: env)

        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        vm.selectEntry(id: main.id)
        vm.editPreview.seek(effectiveTime: 5)

        vm.requestLiveMode()

        XCTAssertEqual(vm.mode, .live)
        let live = try XCTUnwrap(vm.liveViewModel)
        XCTAssertEqual(engine.playCount, 0)
        XCTAssertEqual(live.currentProgramEntryID, walkIn.id)
        XCTAssertEqual(live.currentEffectivePosition, 0, accuracy: 0.001)
    }

    func testFailedUndoSaveRestoresHistoryStacksAndFailedRedoToo() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)
        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertTrue(vm.setPresentation(entryID: entry.id, title: "A", subtitle: "", brief: ""))
        XCTAssertTrue(vm.setPresentation(entryID: entry.id, title: "B", subtitle: "", brief: ""))
        let stateB = vm.snapshot
        XCTAssertTrue(vm.canUndo)
        XCTAssertFalse(vm.canRedo)

        try env.store.dbWriter.write { db in
            try db.execute(
                sql: """
                CREATE TRIGGER fail_playlist_entry_insert
                BEFORE INSERT ON playlist_entry
                BEGIN
                    SELECT RAISE(ABORT, 'simulated save failure');
                END
                """
            )
        }
        vm.undo()
        XCTAssertEqual(vm.snapshot, stateB, "failed undo must not change the snapshot")
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertTrue(vm.canUndo)
        XCTAssertFalse(vm.canRedo, "failed undo must not create a redo entry")

        try env.store.dbWriter.write { db in
            try db.execute(sql: "DROP TRIGGER fail_playlist_entry_insert")
        }
        vm.undo()
        XCTAssertEqual(vm.snapshot.entries.first?.titleOverride, "A")
        XCTAssertTrue(vm.canUndo)
        XCTAssertTrue(vm.canRedo)

        try env.store.dbWriter.write { db in
            try db.execute(
                sql: """
                CREATE TRIGGER fail_playlist_entry_insert
                BEFORE INSERT ON playlist_entry
                BEGIN
                    SELECT RAISE(ABORT, 'simulated save failure');
                END
                """
            )
        }
        vm.redo()
        XCTAssertEqual(vm.snapshot.entries.first?.titleOverride, "A")
        XCTAssertTrue(vm.canUndo)
        XCTAssertTrue(vm.canRedo, "failed redo must preserve the redo entry")

        try env.store.dbWriter.write { db in
            try db.execute(sql: "DROP TRIGGER fail_playlist_entry_insert")
        }
        vm.redo()
        XCTAssertEqual(vm.snapshot, stateB)
        XCTAssertTrue(vm.canUndo)
        XCTAssertFalse(vm.canRedo)
    }

    func testEditAfterCompleteRoundTripKeepsLiveComplete() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 20, frequency: 440, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(
            playlistID: playlist.id,
            trackID: track.id,
            position: 0,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        try save(playlist: playlist, entries: [entry], into: env)

        let engine = WorkspaceFakeEngine()
        let vm = makeViewModel(playlistID: playlist.id, environment: env, engine: engine)
        vm.requestLiveMode()
        let live = try XCTUnwrap(vm.liveViewModel)
        live.resume()
        XCTAssertEqual(engine.playCount, 1)
        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 20
        live.tick()
        live.tick()
        XCTAssertEqual(live.state, .complete)

        live.onUnlock?()
        XCTAssertEqual(vm.mode, .edit)
        XCTAssertTrue(vm.insertHardCut(entryID: entry.id, startSeconds: 2, endSeconds: 4))

        vm.requestLiveMode()
        XCTAssertEqual(vm.mode, .live)
        XCTAssertEqual(live.state, .complete, "completion stays terminal after edit and re-entry")
        XCTAssertEqual(engine.playCount, 1, "re-entry never autoplays")
    }

    func testClassClockAndMainDurationUseChunkClampedJoinOverlap() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let crossfade2 = Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: trackA.id,
            position: 0,
            join: crossfade2
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: trackB.id,
            position: 1,
            join: crossfade2
        )
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainA.id,
            kind: .hardCut,
            startSeconds: 2,
            endSeconds: 3.5,
            gainDB: 0
        )
        try save(playlist: playlist, entries: [mainA, mainB], edits: [cut], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        // A is 2.5s effective (0-2, 3.5-4) with a 0.5s last chunk; the 2s
        // crossfade clamps to 0.5: 2.5 + 4 - 0.5 = 6.0.
        XCTAssertEqual(vm.mainDuration, 6.0, accuracy: 0.0001)
        let clock = vm.classClock(for: mainA.id, effectivePosition: 0)
        XCTAssertEqual(clock.mainWallClockDuration, 6.0, accuracy: 0.0001)
        XCTAssertEqual(clock.remaining, 6.0, accuracy: 0.0001)
        XCTAssertEqual(vm.classRemaining(for: mainB.id, effectivePosition: 0), 4, accuracy: 0.0001)

        let plan = vm.liveLaunchPlan(skipUnavailable: true)
        XCTAssertEqual(plan.program.mainDuration, 6.0, accuracy: 0.0001)
        XCTAssertEqual(
            plan.traversal.classRemaining(entryID: mainA.id, effectivePosition: 0),
            6.0,
            accuracy: 0.0001
        )
    }

    func testAnalysisCompletionRefreshUpdatesGainAndProgramWithoutWipingState() async throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        try save(playlist: playlist, entries: [entry], into: env)

        let queue = AnalysisQueue(
            store: env.store,
            libraryRoot: env.libraryRoot,
            analyzerVersion: "test",
            bpmDetectorFactory: { fatalError("not used") },
            loudnessMeasurerFactory: { fatalError("not used") }
        )
        let monitor = AnalysisMonitor(queue: queue)
        let vm = makeViewModel(
            playlistID: playlist.id,
            environment: env,
            analysisMonitor: monitor
        )
        vm.selectEntry(id: entry.id)
        XCTAssertTrue(vm.setPresentation(entryID: entry.id, title: "Warm", subtitle: "", brief: ""))
        let popover = WorkspaceWaveformPopover.cueForm(
            range: TimeRange(start: 1, end: 2),
            cueID: nil
        )
        vm.waveformPopover = popover
        XCTAssertTrue(vm.canUndo)
        XCTAssertNil(vm.tracklistSections[1].rows.first?.autoGainDB)

        try await env.store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (
                    content_sha256, analyzer_version, bpm_state, applied_gain_db, analyzed_at
                ) VALUES (?, 'test', 'measured_high', 3.5, 1)
                """,
                arguments: [trackA.contentSHA256]
            )
        }
        monitor.objectWillChange.send()
        for _ in 0..<30 where vm.tracklistSections[1].rows.first?.autoGainDB == nil {
            await Task.yield()
        }

        let row = try XCTUnwrap(vm.tracklistSections[1].rows.first)
        XCTAssertEqual(row.autoGainDB ?? 0, 3.5, accuracy: 0.0001)
        XCTAssertEqual(vm.playbackProgram().entries.first?.autoGainDB ?? 0, 3.5, accuracy: 0.0001)
        XCTAssertEqual(
            vm.liveLaunchPlan(skipUnavailable: true).program.entries.first?.autoGainDB ?? 0,
            3.5,
            accuracy: 0.0001
        )
        XCTAssertEqual(vm.selectedEntryID, entry.id)
        XCTAssertEqual(vm.waveformPopover, popover)
        XCTAssertTrue(vm.canUndo, "library refresh must not wipe session history")

        // Imports while the workspace is open refresh the Add Tracks catalog
        // without disturbing selection, popover, or history.
        let trackB = try importTrack(seconds: 4, frequency: 330, into: env)
        vm.refreshTrackCatalog()
        XCTAssertNotNil(vm.tracksByID[trackB.id])
        XCTAssertEqual(vm.selectedEntryID, entry.id)
        XCTAssertEqual(vm.waveformPopover, popover)
        XCTAssertTrue(vm.canUndo)
    }

    func testBeatSnapQuantizesStoredBeatGridAndFallsBackWithoutGrid() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 20, frequency: 220, into: env)
        let trackB = try importTrack(seconds: 20, frequency: 330, into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let join = Join(mode: .crossfade, outSeconds: 4, inSeconds: 4, beatSnap: true)
        let mainA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0, join: join)
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: trackB.id,
            position: 1,
            join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        )
        try save(playlist: playlist, entries: [mainA, mainB], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertEqual(vm.mainDuration, 36, accuracy: 0.0001, "no grid falls back to 4s")

        try env.store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO beat (content_sha256, analyzer_version, time_seconds, is_downbeat)
                VALUES (?, 'test', 0, 1), (?, 'test', 0.46875, 0)
                """,
                arguments: [trackA.contentSHA256, trackA.contentSHA256]
            )
        }
        vm.refreshTrackCatalog()
        // 4.0s at 128 BPM quantizes to 9 beats = 4.21875s.
        XCTAssertEqual(vm.mainDuration, 40 - 4.21875, accuracy: 0.0001)
        XCTAssertEqual(
            vm.classClock(for: mainA.id, effectivePosition: 0).mainWallClockDuration,
            40 - 4.21875,
            accuracy: 0.0001
        )
    }

    func testPlaylistEntryRoleClassTimeExplanations() {
        XCTAssertEqual(
            PlaylistEntryRole.walkIn.classTimeExplanation,
            "Walk-in plays before class and is not counted in class time."
        )
        XCTAssertEqual(
            PlaylistEntryRole.main.classTimeExplanation,
            "Main plays during class and counts toward class time."
        )
        XCTAssertEqual(
            PlaylistEntryRole.walkOut.classTimeExplanation,
            "Walk-out plays after class and is not counted in class time."
        )
    }

    func testRequestAddTracksRolePathsAddToChosenSection() throws {
        let env = try makeEnvironment()
        let walkInTrack = try importTrack(seconds: 4, frequency: 220, name: "walkin.wav", into: env)
        let mainTrack = try importTrack(seconds: 4, frequency: 330, name: "main.wav", into: env)
        let walkOutTrack = try importTrack(seconds: 4, frequency: 440, name: "walkout.wav", into: env)
        let defaultTrack = try importTrack(seconds: 4, frequency: 550, name: "default.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let vm = makeViewModel(playlistID: playlist.id, environment: env)

        vm.requestAddTracks([walkInTrack.id], role: .walkIn)
        vm.requestAddTracks([mainTrack.id], role: .main)
        vm.requestAddTracks([walkOutTrack.id], role: .walkOut)
        vm.requestAddTracks([defaultTrack.id])

        XCTAssertEqual(vm.snapshot.entries.map(\.role), [.walkIn, .main, .main, .walkOut])
        XCTAssertEqual(
            vm.snapshot.entries.filter { $0.role == .walkIn }.map(\.trackID),
            [walkInTrack.id]
        )
        XCTAssertEqual(
            vm.snapshot.entries.filter { $0.role == .main }.map(\.trackID),
            [mainTrack.id, defaultTrack.id]
        )
        XCTAssertEqual(
            vm.snapshot.entries.filter { $0.role == .walkOut }.map(\.trackID),
            [walkOutTrack.id]
        )
    }

    func testCatalogSummaryHasPlayableMainEntryFollowsPresentMainEntries() throws {
        let env = try makeEnvironment()
        let walkInTrack = try importTrack(seconds: 4, frequency: 220, name: "walkin.wav", into: env)
        let mainTrack = try importTrack(seconds: 4, frequency: 330, name: "main.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: walkInTrack.id, role: .walkIn, position: 0)
        try save(playlist: playlist, entries: [walkIn], into: env)

        let vm = makeViewModel(playlistID: playlist.id, environment: env)
        XCTAssertFalse(vm.catalogSummary.hasPlayableMainEntry)

        let main = makeEntry(playlistID: playlist.id, trackID: mainTrack.id, role: .main, position: 1)
        try save(playlist: playlist, entries: [walkIn, main], into: env)
        vm.reload()
        XCTAssertTrue(vm.catalogSummary.hasPlayableMainEntry)

        try env.libraryRepository.markTrackDeleted(id: mainTrack.id)
        vm.reload()
        XCTAssertTrue(vm.catalogSummary.hasUnavailable)
        XCTAssertFalse(vm.catalogSummary.hasPlayableMainEntry)
    }
}
