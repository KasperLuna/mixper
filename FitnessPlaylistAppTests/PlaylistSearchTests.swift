import XCTest
@testable import FitnessPlaylistApp

@MainActor
final class PlaylistSearchTests: XCTestCase {
    private final class FakeEngine: PlaybackControlling {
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

    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let library: LibraryRepository
        let playlists: PlaylistRepository
        let root: URL
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistSearch-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            library: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlists: PlaylistRepository(store: store),
            root: root
        )
    }

    private func importTrack(
        _ fixture: String,
        title: String,
        env: Environment
    ) throws -> Track {
        let directory = env.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fixture)
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(fixture),
            to: url
        )
        let track = try env.importer.importFile(at: url, mode: .reference)
        try env.library.updateTrackMetadata(id: track.id, title: title, artist: "Coach", genre: nil)
        return track
    }

    func testCatalogSearchMatchesPlaylistNameAndTrackTitles() throws {
        let env = try makeEnvironment()
        let sunrise = try importTrack("tone.wav", title: "Sunrise Run", env: env)
        let thunder = try importTrack("tone.aiff", title: "Thunder", env: env)
        let spin = try env.playlists.createPlaylist(name: "Spin")
        let hiit = try env.playlists.createPlaylist(name: "HIIT")
        try env.playlists.appendMainTracks(trackIDs: [sunrise.id], playlistID: spin.id)
        try env.playlists.appendMainTracks(trackIDs: [thunder.id], playlistID: hiit.id)

        let vm = PlaylistCatalogViewModel(
            store: env.store,
            repository: env.library,
            playlistRepository: env.playlists
        )
        XCTAssertEqual(vm.filteredCards.count, 2)

        vm.searchText = "thunder"
        XCTAssertEqual(vm.filteredCards.map(\.id), [hiit.id])
        vm.searchText = "spin"
        XCTAssertEqual(vm.filteredCards.map(\.id), [spin.id])
        vm.searchText = "  "
        XCTAssertEqual(vm.filteredCards.count, 2)
    }

    func testWorkspaceSearchMatchesTitleSubtitleBriefAndCueText() throws {
        let env = try makeEnvironment()
        let sunrise = try importTrack("tone.wav", title: "Sunrise Run", env: env)
        let thunder = try importTrack("tone.aiff", title: "Thunder", env: env)
        let playlist = try env.playlists.createPlaylist(name: "Spin")
        let first = PlaylistEntry(
            id: UUID(), playlistID: playlist.id, trackID: sunrise.id, role: .main,
            position: 0, titleOverride: nil, subtitle: "easy warmup",
            brief: "settle in", join: .crossfade1s
        )
        let second = PlaylistEntry(
            id: UUID(), playlistID: playlist.id, trackID: thunder.id, role: .main,
            position: 1, titleOverride: nil, subtitle: "all out sprint",
            brief: "push hard", join: .crossfade1s
        )
        let cue = PlaylistCue(
            id: UUID(), playlistID: playlist.id, entryID: second.id,
            startSeconds: 0.5, endSeconds: nil, text: "gear up", tag: nil
        )
        try env.playlists.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [first, second],
                cues: [cue],
                edits: [],
                segmentsByTrack: [:]
            )
        )
        let vm = PlaylistWorkspaceViewModel(
            playlistID: playlist.id,
            store: env.store,
            repository: env.library,
            playlistRepository: env.playlists,
            playbackEngine: FakeEngine()
        )
        let allRows = vm.tracklistSections.flatMap(\.rows)
        XCTAssertEqual(allRows.count, 2)

        vm.searchText = "thunder"
        XCTAssertEqual(vm.tracklistSections.flatMap(\.rows).map(\.entry.id), [second.id])
        vm.searchText = "settle in"
        XCTAssertEqual(vm.tracklistSections.flatMap(\.rows).map(\.entry.id), [first.id])
        vm.searchText = "gear up"
        XCTAssertEqual(vm.tracklistSections.flatMap(\.rows).map(\.entry.id), [second.id])
        vm.searchText = "all out"
        XCTAssertEqual(vm.tracklistSections.flatMap(\.rows).map(\.entry.id), [second.id])
        vm.searchText = ""
        XCTAssertEqual(vm.tracklistSections.flatMap(\.rows).count, 2)
    }

    func testAddTrackSearchMatchesMetadataAndKeepsCanonicalOrder() throws {
        let env = try makeEnvironment()
        let sunrise = try importTrack("tone.wav", title: "Sunrise Run", env: env)
        let thunder = try importTrack("tone.aiff", title: "Thunder", env: env)
        try env.library.updateComment(trackID: thunder.id, comment: "Finisher only")
        let playlist = try env.playlists.createPlaylist(name: "Spin")
        let vm = PlaylistWorkspaceViewModel(
            playlistID: playlist.id,
            store: env.store,
            repository: env.library,
            playlistRepository: env.playlists,
            playbackEngine: FakeEngine()
        )

        XCTAssertEqual(vm.addableTracks(matching: "").map(\.id), [sunrise.id, thunder.id])
        XCTAssertEqual(vm.addableTracks(matching: "sunrise").map(\.id), [sunrise.id])
        XCTAssertEqual(vm.addableTracks(matching: "coach").map(\.id), [sunrise.id, thunder.id])
        XCTAssertEqual(vm.addableTracks(matching: "finisher").map(\.id), [thunder.id])
        XCTAssertTrue(vm.addableTracks(matching: "no-match").isEmpty)
    }
}
