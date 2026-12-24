import XCTest
@testable import FitnessPlaylistApp

final class PlaylistRepositoryTests: XCTestCase {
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
            .appendingPathComponent("FitnessPlaylistPlaylistRepository-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let importer = Importer(store: store, libraryRoot: root)
        let library = LibraryRepository(store: store, libraryRoot: root)
        let repository = PlaylistRepository(store: store)
        return (repository, library, importer, store, root)
    }

    private func copyFixture(_ name: String, into directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = fixturesDirectory.appendingPathComponent(name)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func importReferenceTrack(
        _ name: String = "tone.wav",
        env: (
            repository: PlaylistRepository,
            library: LibraryRepository,
            importer: Importer,
            store: LibraryStore,
            root: URL
        )
    ) throws -> Track {
        let source = try copyFixture(
            name,
            into: env.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        )
        return try env.importer.importFile(at: source, mode: .reference)
    }

    private func rowCount(_ table: String, in store: LibraryStore) throws -> Int {
        try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
        }
    }

    func testCreatePlaylistDefaultsAutoNormalizeOn() throws {
        let env = try makeEnvironment()
        let playlist = try env.repository.createPlaylist(name: "Spin")

        XCTAssertTrue(playlist.autoNormalize)
        XCTAssertEqual(playlist.name, "Spin")
        let loaded = try XCTUnwrap(try env.repository.loadPlaylist(id: playlist.id))
        XCTAssertEqual(loaded.id, playlist.id)
        XCTAssertEqual(loaded.name, "Spin")
        XCTAssertTrue(loaded.autoNormalize)
        XCTAssertEqual(loaded.createdAt.timeIntervalSince1970, playlist.createdAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(try env.repository.loadPlaylists().map(\.id), [playlist.id])
    }

    func testSaveSnapshotRoundTripsEntryRolePresentationJoinCueEditAndSegments() throws {
        let env = try makeEnvironment()
        let track = try importReferenceTrack(env: env)
        let total = Double(track.durationFrames) / track.sampleRate
        let playlist = try env.repository.createPlaylist(name: "Class")

        let walkInID = UUID()
        let mainID = UUID()
        let walkOutID = UUID()
        let fadeJoin = Join(mode: .fadeOutIn, outSeconds: 2.5, inSeconds: 1.25, beatSnap: true)
        let entries = [
            PlaylistEntry(
                id: walkInID,
                playlistID: playlist.id,
                trackID: track.id,
                role: .walkIn,
                position: 0,
                titleOverride: "Warm Up",
                subtitle: "walking in",
                brief: "arrive",
                join: Join.crossfade1s
            ),
            PlaylistEntry(
                id: mainID,
                playlistID: playlist.id,
                trackID: track.id,
                role: .main,
                position: 1,
                titleOverride: nil,
                subtitle: "Main sub",
                brief: "Main brief",
                join: fadeJoin
            ),
            PlaylistEntry(
                id: walkOutID,
                playlistID: playlist.id,
                trackID: track.id,
                role: .walkOut,
                position: 2,
                titleOverride: "Cool Down",
                subtitle: "walking out",
                brief: "leave",
                join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
            )
        ]
        let pointCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainID,
            startSeconds: 0.5,
            endSeconds: nil,
            text: "Breathe",
            tag: nil
        )
        let rangeCue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainID,
            startSeconds: 0.1,
            endSeconds: 0.4,
            text: "Push",
            tag: .build
        )
        let hardCut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: mainID,
            kind: .hardCut,
            startSeconds: 0.2,
            endSeconds: 0.5,
            gainDB: 0
        )
        let level = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: walkOutID,
            kind: .level,
            startSeconds: 0.1,
            endSeconds: nil,
            gainDB: 4.5
        )
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: total * 0.2,
            endSeconds: total * 0.8,
            name: "Peak",
            tag: .drop
        )
        var snapshot = PlaylistSnapshot(
            playlist: playlist,
            entries: entries,
            cues: [pointCue, rangeCue],
            edits: [hardCut, level],
            segmentsByTrack: [track.id: [segment]]
        )
        snapshot.playlist.updatedAt = Date(timeIntervalSince1970: 1)

        try env.repository.saveSnapshot(snapshot)

        let loaded = try env.repository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(loaded.playlist.id, playlist.id)
        XCTAssertEqual(loaded.playlist.name, "Class")
        XCTAssertEqual(loaded.playlist.autoNormalize, true)
        XCTAssertEqual(
            loaded.playlist.createdAt.timeIntervalSince1970,
            playlist.createdAt.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertGreaterThan(loaded.playlist.updatedAt.timeIntervalSince1970, 1)

        XCTAssertEqual(loaded.entries.map(\.id).sorted(by: { $0.uuidString < $1.uuidString }),
                       entries.map(\.id).sorted(by: { $0.uuidString < $1.uuidString }))
        for expected in entries {
            let actual = try XCTUnwrap(loaded.entries.first { $0.id == expected.id })
            XCTAssertEqual(actual, expected)
        }
        XCTAssertEqual(loaded.entries.map(\.id), [walkInID, mainID, walkOutID])

        XCTAssertEqual(loaded.cues.count, 2)
        XCTAssertEqual(try XCTUnwrap(loaded.cues.first { $0.id == pointCue.id }), pointCue)
        XCTAssertEqual(try XCTUnwrap(loaded.cues.first { $0.id == rangeCue.id }), rangeCue)

        XCTAssertEqual(loaded.edits.count, 2)
        XCTAssertEqual(try XCTUnwrap(loaded.edits.first { $0.id == hardCut.id }), hardCut)
        XCTAssertEqual(try XCTUnwrap(loaded.edits.first { $0.id == level.id }), level)

        XCTAssertEqual(loaded.segmentsByTrack, [track.id: [segment]])
        XCTAssertEqual(try env.library.loadSegments(trackID: track.id), [segment])
    }

    func testDeletingLibraryTrackLeavesEntryAndAnnotationsIntact() throws {
        let env = try makeEnvironment()
        let track = try importReferenceTrack(env: env)
        let playlist = try env.repository.createPlaylist(name: "Class")
        let entry = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: track.id,
            role: .main,
            position: 0,
            titleOverride: "Snapshot Title",
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 0,
            endSeconds: 1,
            text: "Go",
            tag: .steady
        )
        let edit = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 0.2,
            endSeconds: 0.3,
            gainDB: 0
        )
        let total = Double(track.durationFrames) / track.sampleRate
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0,
            endSeconds: total / 2,
            name: "Intro",
            tag: .low
        )
        let snapshot = PlaylistSnapshot(
            playlist: playlist,
            entries: [entry],
            cues: [cue],
            edits: [edit],
            segmentsByTrack: [track.id: [segment]]
        )
        try env.repository.saveSnapshot(snapshot)

        try env.library.markTrackDeleted(id: track.id)

        let loaded = try env.repository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(loaded.entries, [entry])
        XCTAssertEqual(loaded.cues, [cue])
        XCTAssertEqual(loaded.edits, [edit])
        XCTAssertEqual(loaded.segmentsByTrack, [track.id: [segment]])
        XCTAssertEqual(try env.library.loadTrack(id: track.id)?.status, .deleted)
        XCTAssertEqual(try env.repository.loadPlaylist(id: playlist.id)?.id, playlist.id)
    }

    func testDeletePlaylistCascadesEntriesCuesEditsButNotTracks() throws {
        let env = try makeEnvironment()
        let track = try importReferenceTrack(env: env)
        let playlist = try env.repository.createPlaylist(name: "Class")
        let entry = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: track.id,
            role: .main,
            position: 0,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        let snapshot = PlaylistSnapshot(
            playlist: playlist,
            entries: [entry],
            cues: [
                PlaylistCue(
                    id: UUID(),
                    playlistID: playlist.id,
                    entryID: entry.id,
                    startSeconds: 0,
                    endSeconds: nil,
                    text: "Cue",
                    tag: nil
                )
            ],
            edits: [
                PlaylistEdit(
                    id: UUID(),
                    playlistID: playlist.id,
                    entryID: entry.id,
                    kind: .level,
                    startSeconds: 0,
                    endSeconds: nil,
                    gainDB: 2
                )
            ],
            segmentsByTrack: [
                track.id: [
                    TrackSegment(
                        id: UUID(),
                        trackID: track.id,
                        startSeconds: 0,
                        endSeconds: Double(track.durationFrames) / track.sampleRate / 2,
                        name: "Intro",
                        tag: .low
                    )
                ]
            ]
        )
        try env.repository.saveSnapshot(snapshot)

        try env.repository.deletePlaylist(id: playlist.id)

        XCTAssertNil(try env.repository.loadPlaylist(id: playlist.id))
        XCTAssertThrowsError(try env.repository.loadSnapshot(playlistID: playlist.id))
        XCTAssertEqual(try rowCount("playlist", in: env.store), 0)
        XCTAssertEqual(try rowCount("playlist_entry", in: env.store), 0)
        XCTAssertEqual(try rowCount("playlist_cue", in: env.store), 0)
        XCTAssertEqual(try rowCount("playlist_edit", in: env.store), 0)
        XCTAssertEqual(try rowCount("track", in: env.store), 1)
        XCTAssertEqual(try env.library.loadTrack(id: track.id)?.status, .present)
        XCTAssertEqual(try env.library.loadSegments(trackID: track.id).count, 1)
    }

    func testSaveSnapshotPreservesEntryIdentityAfterReorder() throws {
        let env = try makeEnvironment()
        let firstTrack = try importReferenceTrack("tone.wav", env: env)
        let secondTrack = try importReferenceTrack("tone.aiff", env: env)
        let playlist = try env.repository.createPlaylist(name: "Class")

        let firstID = UUID()
        let secondID = UUID()
        let thirdID = UUID()
        let first = PlaylistEntry(
            id: firstID,
            playlistID: playlist.id,
            trackID: firstTrack.id,
            role: .main,
            position: 0,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        let second = PlaylistEntry(
            id: secondID,
            playlistID: playlist.id,
            trackID: secondTrack.id,
            role: .main,
            position: 1,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        let third = PlaylistEntry(
            id: thirdID,
            playlistID: playlist.id,
            trackID: firstTrack.id,
            role: .main,
            position: 2,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: secondID,
            startSeconds: 0,
            endSeconds: nil,
            text: "Keep me",
            tag: nil
        )
        try env.repository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [first, second, third],
                cues: [cue],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        var reordered = try env.repository.loadSnapshot(playlistID: playlist.id)
        var thirdMoved = reordered.entries.first { $0.id == thirdID }!
        thirdMoved.position = 0
        var firstMoved = reordered.entries.first { $0.id == firstID }!
        firstMoved.position = 1
        var secondMoved = reordered.entries.first { $0.id == secondID }!
        secondMoved.position = 2
        reordered.entries = [thirdMoved, firstMoved, secondMoved]
        try env.repository.saveSnapshot(reordered)

        let reloaded = try env.repository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(reloaded.entries.map(\.id), [thirdID, firstID, secondID])
        XCTAssertEqual(reloaded.entries.map(\.position), [0, 1, 2])
        XCTAssertEqual(reloaded.cues, [cue])
    }
}
