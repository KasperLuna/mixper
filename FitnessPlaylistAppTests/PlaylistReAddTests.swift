import XCTest
@testable import FitnessPlaylistApp

final class PlaylistReAddTests: XCTestCase {
    private final class NoopEngine: PlaybackControlling {
        var onInterruption: ((Interruption) -> Void)?
        var currentPositionSeconds: Double = 0
        var currentItemIndex: Int = 0
        var programDurationSeconds: Double = 0
        func load(program: [ResolvedItem], startAt index: Int) { currentItemIndex = index }
        func play() {}
        func pause() {}
        func duck(_ on: Bool) {}
        func jumpToItem(_ index: Int) { currentItemIndex = index }
        func restartCurrentItem() {}
        func startAt(itemIndex: Int, positionSeconds: Double) {
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
        }
    }

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private func makeEnvironment() throws -> (
        repository: PlaylistRepository,
        library: LibraryRepository,
        importer: Importer,
        store: LibraryStore,
        root: URL
    ) {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistReAdd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let importer = Importer(store: store, libraryRoot: root)
        let library = LibraryRepository(store: store, libraryRoot: root)
        let repository = PlaylistRepository(store: store)
        return (repository, library, importer, store, root)
    }

    private func importTrack(env: (
        repository: PlaylistRepository,
        library: LibraryRepository,
        importer: Importer,
        store: LibraryStore,
        root: URL
    )) throws -> Track {
        let directory = env.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("tone.wav")
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent("tone.wav"),
            to: destination
        )
        return try env.importer.importFile(at: destination, mode: .reference)
    }

    private func seedSourceEntry(
        repository: PlaylistRepository,
        playlist: Playlist,
        track: Track
    ) throws -> PlaylistEntry {
        let entry = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: track.id,
            role: .main,
            position: 0,
            titleOverride: "Override",
            subtitle: "Pump it",
            brief: "Build to sprint",
            join: Join(mode: .hardCut, outSeconds: 2, inSeconds: 3, beatSnap: true)
        )
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 1.25,
            endSeconds: 2.5,
            text: "Hold steady",
            tag: .build
        )
        let edit = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .level,
            startSeconds: 0,
            endSeconds: nil,
            gainDB: -3
        )
        try repository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [entry],
                cues: [cue],
                edits: [edit],
                segmentsByTrack: [:]
            )
        )
        return entry
    }

    func testPreviousOccurrencesExcludeTargetPlaylistAndCarryCues() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)
        let source = try env.repository.createPlaylist(name: "Spin")
        let target = try env.repository.createPlaylist(name: "HIIT")
        let entry = try seedSourceEntry(repository: env.repository, playlist: source, track: track)

        let occurrences = try env.repository.previousOccurrences(
            forTrackID: track.id,
            excludingPlaylistID: target.id
        )
        XCTAssertEqual(occurrences.map(\.id), [entry.id])
        XCTAssertEqual(occurrences.first?.playlistName, "Spin")
        XCTAssertEqual(occurrences.first?.subtitle, "Pump it")
        XCTAssertEqual(occurrences.first?.brief, "Build to sprint")
        XCTAssertEqual(occurrences.first?.cues.map(\.text), ["Hold steady"])

        XCTAssertTrue(try env.repository.previousOccurrences(
            forTrackID: track.id,
            excludingPlaylistID: source.id
        ).isEmpty)
        XCTAssertTrue(try env.repository.entryExists(trackID: track.id, inPlaylistID: source.id))
        XCTAssertFalse(try env.repository.entryExists(trackID: track.id, inPlaylistID: target.id))
    }

    func testAppendMainTracksCopiesSubtitleBriefAndCuesOnly() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)
        let source = try env.repository.createPlaylist(name: "Spin")
        let target = try env.repository.createPlaylist(name: "HIIT")
        let sourceEntry = try seedSourceEntry(repository: env.repository, playlist: source, track: track)

        try env.repository.appendMainTracks(
            trackIDs: [track.id],
            playlistID: target.id,
            copies: [track.id: sourceEntry.id]
        )

        let snapshot = try env.repository.loadSnapshot(playlistID: target.id)
        let added = try XCTUnwrap(snapshot.entries.first)
        XCTAssertEqual(added.subtitle, "Pump it")
        XCTAssertEqual(added.brief, "Build to sprint")
        XCTAssertEqual(added.join, .crossfade1s)
        XCTAssertNil(added.titleOverride)
        XCTAssertEqual(added.role, .main)

        let copiedCues = snapshot.cues.filter { $0.entryID == added.id }
        XCTAssertEqual(copiedCues.count, 1)
        let cue = try XCTUnwrap(copiedCues.first)
        XCTAssertEqual(cue.text, "Hold steady")
        XCTAssertEqual(cue.startSeconds, 1.25)
        XCTAssertEqual(cue.endSeconds, 2.5)
        XCTAssertEqual(cue.tag, .build)
        XCTAssertNotEqual(cue.id, sourceEntry.id)
        XCTAssertTrue(snapshot.edits.filter { $0.entryID == added.id }.isEmpty)
    }

    func testPlannerBuildsPromptOnlyForOtherPlaylistOccurrences() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)
        let source = try env.repository.createPlaylist(name: "Spin")
        let target = try env.repository.createPlaylist(name: "HIIT")
        _ = try seedSourceEntry(repository: env.repository, playlist: source, track: track)

        let assessment = try ReAddCopyPlanner.assess(
            trackIDs: [track.id],
            playlistID: target.id,
            trackTitles: [track.id: "Tone"],
            repository: env.repository
        )
        XCTAssertTrue(assessment.needsPrompt)
        XCTAssertEqual(assessment.candidates.first?.trackTitle, "Tone")
        XCTAssertEqual(assessment.candidates.first?.occurrences.first?.playlistName, "Spin")
        XCTAssertTrue(assessment.alreadyInPlaylistTitles.isEmpty)

        let request = try XCTUnwrap(
            ReAddCopyPlanner.pendingRequest(
                from: assessment,
                playlistID: target.id,
                playlistName: target.name,
                trackIDs: [track.id],
                role: .main
            )
        )
        XCTAssertEqual(request.candidates.count, 1)
        XCTAssertFalse(request.alreadyInPlaylistTitles.contains("Tone"))
    }

    @MainActor
    func testLibraryViewModelReAddPromptCopiesChosenOccurrenceAndWarnsDuplicate() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)
        let source = try env.repository.createPlaylist(name: "Spin")
        let target = try env.repository.createPlaylist(name: "HIIT")
        let sourceEntry = try seedSourceEntry(repository: env.repository, playlist: source, track: track)
        let vm = LibraryViewModel(
            store: env.store,
            repository: env.library,
            playlistRepository: env.repository,
            importer: env.importer
        )

        vm.addToPlaylist(trackIDs: [track.id], playlistID: target.id)
        XCTAssertNotNil(vm.pendingReAdd)
        XCTAssertTrue(try env.repository.loadSnapshot(playlistID: target.id).entries.isEmpty)

        vm.confirmReAdd(selections: [track.id: sourceEntry.id])
        XCTAssertNil(vm.pendingReAdd)
        let addedSnapshot = try env.repository.loadSnapshot(playlistID: target.id)
        let added = try XCTUnwrap(addedSnapshot.entries.first)
        XCTAssertEqual(added.subtitle, "Pump it")
        XCTAssertEqual(added.brief, "Build to sprint")
        XCTAssertEqual(addedSnapshot.cues.filter { $0.entryID == added.id }.map(\.text), ["Hold steady"])

        vm.addToPlaylist(trackIDs: [track.id], playlistID: target.id)
        XCTAssertNil(vm.pendingReAdd)
        XCTAssertEqual(try env.repository.loadSnapshot(playlistID: target.id).entries.count, 2)
        XCTAssertNotNil(vm.addNotice)
    }

    @MainActor
    func testWorkspaceReAddPromptCopiesAndWarnsDuplicate() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)
        let source = try env.repository.createPlaylist(name: "Spin")
        let target = try env.repository.createPlaylist(name: "HIIT")
        let sourceEntry = try seedSourceEntry(repository: env.repository, playlist: source, track: track)
        let vm = PlaylistWorkspaceViewModel(
            playlistID: target.id,
            store: env.store,
            repository: env.library,
            playlistRepository: env.repository,
            playbackEngine: NoopEngine()
        )

        vm.requestAddTracks([track.id])
        XCTAssertNotNil(vm.pendingReAdd)
        XCTAssertTrue(vm.snapshot.entries.isEmpty)

        vm.confirmReAdd(selections: [track.id: sourceEntry.id])
        XCTAssertNil(vm.pendingReAdd)
        let added = try XCTUnwrap(vm.snapshot.entries.first)
        XCTAssertEqual(added.subtitle, "Pump it")
        XCTAssertEqual(added.brief, "Build to sprint")
        XCTAssertEqual(
            vm.snapshot.cues.filter { $0.entryID == added.id }.map(\.text),
            ["Hold steady"]
        )

        vm.requestAddTracks([track.id])
        XCTAssertNil(vm.pendingReAdd)
        XCTAssertEqual(vm.snapshot.entries.count, 2)
        XCTAssertNotNil(vm.addNotice)
    }

    @MainActor
    func testCatalogViewModelReAddPromptCopiesSelection() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)
        let source = try env.repository.createPlaylist(name: "Spin")
        let target = try env.repository.createPlaylist(name: "HIIT")
        let sourceEntry = try seedSourceEntry(repository: env.repository, playlist: source, track: track)
        let vm = PlaylistCatalogViewModel(
            store: env.store,
            repository: env.library,
            playlistRepository: env.repository
        )

        vm.addTracks(trackIDs: [track.id], to: target.id)
        XCTAssertNotNil(vm.pendingReAdd)
        XCTAssertTrue(try env.repository.loadSnapshot(playlistID: target.id).entries.isEmpty)

        vm.confirmReAdd(selections: [track.id: sourceEntry.id])
        XCTAssertNil(vm.pendingReAdd)
        let added = try XCTUnwrap(try env.repository.loadSnapshot(playlistID: target.id).entries.first)
        XCTAssertEqual(added.subtitle, "Pump it")
        XCTAssertEqual(added.brief, "Build to sprint")
    }
}
