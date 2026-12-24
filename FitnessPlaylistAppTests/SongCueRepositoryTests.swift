import XCTest
import GRDB
@testable import FitnessPlaylistApp

final class SongCueRepositoryTests: XCTestCase {
    private let rate = 1_000.0

    private func makeTrack(durationSeconds: Double = 100) -> Track {
        let url = URL(fileURLWithPath: "/tmp/cue-fixture-\(UUID().uuidString).wav")
        return Track(
            id: UUID(),
            contentSHA256: UUID().uuidString,
            title: "Track",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * rate).rounded()),
            sampleRate: rate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: .present,
            missingSince: nil,
            importedAt: Date(),
            bpmTag: nil
        )
    }

    private func makePlaylist() -> Playlist {
        Playlist(
            id: UUID(),
            kind: .class,
            name: "Class",
            notes: "",
            templateID: nil,
            version: 1,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    private func makeRepository() throws -> (LibraryStore, BuildRepository) {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistCue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (store, BuildRepository(store: store, libraryRoot: root))
    }

    private func seededTrack(
        durationSeconds: Double = 100,
        in repository: BuildRepository
    ) throws -> (track: Track, playlist: Playlist, itemID: UUID) {
        let track = makeTrack(durationSeconds: durationSeconds)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        let itemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )
        return (track, playlist, itemID)
    }

    func testLoadDefaultsAndUpdateDetail() throws {
        let (_, repository) = try makeRepository()
        let (_, playlist, itemID) = try seededTrack(in: repository)

        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id), [:])

        try repository.updateSongDetail(
            playlistID: playlist.id,
            itemID: itemID,
            titleOverride: "  My Song ",
            subtitle: "Warm-up",
            brief: "Light and steady"
        )
        let first = SongDetail(
            playlistItemID: itemID,
            titleOverride: "My Song",
            subtitle: "Warm-up",
            brief: "Light and steady"
        )
        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id), [itemID: first])

        try repository.updateSongDetail(
            playlistID: playlist.id,
            itemID: itemID,
            titleOverride: "   \n",
            subtitle: "Second",
            brief: "Build"
        )
        let second = SongDetail(
            playlistItemID: itemID,
            titleOverride: nil,
            subtitle: "Second",
            brief: "Build"
        )
        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id), [itemID: second])

        try repository.updateSongDetail(
            playlistID: playlist.id,
            itemID: itemID,
            titleOverride: "Final",
            subtitle: "Third",
            brief: "Drop"
        )
        let third = SongDetail(
            playlistItemID: itemID,
            titleOverride: "Final",
            subtitle: "Third",
            brief: "Drop"
        )
        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id), [itemID: third])

        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id), [itemID: second])
        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id), [itemID: first])
        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id), [:])
    }

    func testAddUpdateDeleteSectionsPersistAndUndo() throws {
        let (_, repository) = try makeRepository()
        let (_, playlist, itemID) = try seededTrack(in: repository)

        let rangeA = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 10, endSeconds: 30, tag: .build, note: "build"
        )
        XCTAssertEqual(rangeA.playlistItemID, itemID)
        XCTAssertEqual(rangeA.startSeconds, 10)
        XCTAssertEqual(rangeA.endSeconds, 30)
        XCTAssertEqual(rangeA.tag, .build)
        XCTAssertEqual(rangeA.note, "build")

        let rangeB = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 50, endSeconds: 90, tag: .drop, note: "drop"
        )
        let point = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 40, endSeconds: nil, tag: .low, note: "point"
        )

        let afterAdds = try XCTUnwrap(
            try repository.loadSongSections(playlistID: playlist.id)[itemID]
        )
        XCTAssertEqual(afterAdds.map(\.id), [rangeA.id, point.id, rangeB.id])

        try repository.updateSongSection(
            playlistID: playlist.id, itemID: itemID, sectionID: rangeA.id,
            startSeconds: 60, endSeconds: 70, tag: .steady, note: "moved"
        )
        let afterUpdate = try XCTUnwrap(
            try repository.loadSongSections(playlistID: playlist.id)[itemID]
        )
        XCTAssertEqual(afterUpdate.map(\.startSeconds), [40, 50, 60, 70])
        XCTAssertEqual(afterUpdate[0].id, point.id)

        let updatedA = try XCTUnwrap(afterUpdate.first { $0.id == rangeA.id })
        XCTAssertEqual(updatedA.startSeconds, 60)
        XCTAssertEqual(updatedA.endSeconds, 70)
        XCTAssertEqual(updatedA.tag, .steady)
        XCTAssertEqual(updatedA.note, "moved")

        let leftB = try XCTUnwrap(afterUpdate.first { $0.id == rangeB.id })
        XCTAssertEqual(leftB.startSeconds, 50)
        XCTAssertEqual(leftB.endSeconds, 60)
        XCTAssertEqual(leftB.tag, .drop)
        XCTAssertEqual(leftB.note, "drop")

        let rightB = try XCTUnwrap(afterUpdate.first { $0.startSeconds == 70 })
        XCTAssertNotEqual(rightB.id, rangeB.id)
        XCTAssertNotEqual(rightB.id, rangeA.id)
        XCTAssertEqual(rightB.endSeconds, 90)
        XCTAssertEqual(rightB.playlistItemID, itemID)
        XCTAssertEqual(rightB.tag, .drop)
        XCTAssertEqual(rightB.note, "drop")

        try repository.deleteSongSection(
            playlistID: playlist.id, itemID: itemID, sectionID: rangeA.id
        )
        let afterDelete = try XCTUnwrap(
            try repository.loadSongSections(playlistID: playlist.id)[itemID]
        )
        XCTAssertNil(afterDelete.first { $0.id == rangeA.id })
        XCTAssertEqual(afterDelete.count, 3)

        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(
            try repository.loadSongSections(playlistID: playlist.id)[itemID],
            afterUpdate
        )
        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(
            try repository.loadSongSections(playlistID: playlist.id)[itemID],
            afterAdds
        )
    }

    func testPlaylistMutationsPreserveCueSheets() throws {
        let (store, repository) = try makeRepository()
        let (_, playlist, itemID) = try seededTrack(in: repository)

        try repository.addSegment(
            playlistID: playlist.id, name: "Block", durationSeconds: 30, at: nil
        )
        let items = try repository.loadItems(playlistID: playlist.id)
        let segmentID = try XCTUnwrap(items.compactMap { item -> UUID? in
            if case let .segment(id, _, _, _) = item.kind { return id }
            return nil
        }.first)

        try repository.updateSongDetail(
            playlistID: playlist.id, itemID: itemID,
            titleOverride: "  Song ", subtitle: "Sub", brief: "Brief"
        )
        let section = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 10, endSeconds: 30, tag: .build, note: "build"
        )
        let point = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 50, endSeconds: nil, tag: .low, note: "point"
        )
        let expectedDetail = try XCTUnwrap(
            try repository.loadSongDetails(playlistID: playlist.id)[itemID]
        )
        let expectedSections = try XCTUnwrap(
            try repository.loadSongSections(playlistID: playlist.id)[itemID]
        )
        XCTAssertEqual(expectedSections.map(\.id), [section.id, point.id])

        try repository.moveItem(playlistID: playlist.id, itemID: itemID, to: 1)
        XCTAssertEqual(try repository.loadItems(playlistID: playlist.id).map(\.id), [segmentID, itemID])
        try repository.moveItem(playlistID: playlist.id, itemID: itemID, to: 0)
        XCTAssertEqual(try repository.loadItems(playlistID: playlist.id).map(\.id), [itemID, segmentID])
        try repository.resizeSegment(
            playlistID: playlist.id, segmentID: segmentID, durationSeconds: 45
        )

        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id)[itemID], expectedDetail)
        XCTAssertEqual(try repository.loadSongSections(playlistID: playlist.id)[itemID], expectedSections)
        try store.dbWriter.read { db in
            let detailCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM song_detail WHERE playlist_item_id = ?",
                arguments: [itemID.uuidString]
            )
            XCTAssertEqual(detailCount, 1)
            let sectionIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM song_section WHERE playlist_item_id = ? ORDER BY start_seconds",
                arguments: [itemID.uuidString]
            )
            XCTAssertEqual(sectionIDs, [section.id.uuidString, point.id.uuidString])
        }
    }

    func testRemovingItemCascadesSheetAndUndoRestores() throws {
        let (store, repository) = try makeRepository()
        let (_, playlist, itemID) = try seededTrack(in: repository)

        try repository.updateSongDetail(
            playlistID: playlist.id, itemID: itemID,
            titleOverride: "Song", subtitle: "Sub", brief: "Brief"
        )
        _ = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 10, endSeconds: 30, tag: .build, note: "build"
        )
        _ = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 50, endSeconds: nil, tag: .low, note: "point"
        )
        let detailBefore = try XCTUnwrap(
            try repository.loadSongDetails(playlistID: playlist.id)[itemID]
        )
        let sectionsBefore = try XCTUnwrap(
            try repository.loadSongSections(playlistID: playlist.id)[itemID]
        )

        try repository.removeItem(playlistID: playlist.id, itemID: itemID)

        try store.dbWriter.read { db in
            let detailCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM song_detail WHERE playlist_item_id = ?",
                arguments: [itemID.uuidString]
            )
            XCTAssertEqual(detailCount, 0)
            let sectionCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM song_section WHERE playlist_item_id = ?",
                arguments: [itemID.uuidString]
            )
            XCTAssertEqual(sectionCount, 0)
        }

        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(try repository.loadItems(playlistID: playlist.id).map(\.id), [itemID])
        XCTAssertEqual(try repository.loadSongDetails(playlistID: playlist.id)[itemID], detailBefore)
        XCTAssertEqual(try repository.loadSongSections(playlistID: playlist.id)[itemID], sectionsBefore)
    }

    func testStoredInvalidSectionsAreSanitizedOnRead() throws {
        let (store, repository) = try makeRepository()
        let (_, playlist, itemID) = try seededTrack(in: repository)

        let negativePointID = UUID()
        let outOfRangeRangeID = UUID()
        let reversedRangeID = UUID()
        try store.dbWriter.write { db in
            try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
            defer { try? db.execute(sql: "PRAGMA ignore_check_constraints = OFF") }
            for (id, start, end) in [
                (negativePointID, -5.0, Double?.none),
                (outOfRangeRangeID, 90.0, Double?.some(130.0)),
                (reversedRangeID, 60.0, Double?.some(40.0))
            ] {
                try db.execute(
                    sql: """
                    INSERT INTO song_section (
                        id, playlist_item_id, playlist_id, start_seconds, end_seconds,
                        tag, note, created_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, 'none', '', 1, 1)
                    """,
                    arguments: [
                        id.uuidString, itemID.uuidString, playlist.id.uuidString,
                        start, end
                    ]
                )
            }
        }

        let loaded = try XCTUnwrap(
            try repository.loadSongSections(playlistID: playlist.id)[itemID]
        )
        XCTAssertEqual(loaded.map(\.id), [negativePointID, outOfRangeRangeID])
        XCTAssertEqual(loaded[0].startSeconds, 0)
        XCTAssertNil(loaded[0].endSeconds)
        XCTAssertEqual(loaded[1].startSeconds, 90)
        XCTAssertEqual(loaded[1].endSeconds, 100)
    }

    func testInvalidSectionMutationThrowsAndChangesNothing() throws {
        let (store, repository) = try makeRepository()
        let (_, playlist, itemID) = try seededTrack(in: repository)

        _ = try repository.addSongSection(
            playlistID: playlist.id, itemID: itemID,
            startSeconds: 10, endSeconds: 20, tag: .steady, note: "ok"
        )
        let sectionsBefore = try XCTUnwrap(
            try repository.loadSongSections(playlistID: playlist.id)[itemID]
        )
        let eventsBefore = try store.dbWriter.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM edit_event WHERE entity_id = ?",
                arguments: [playlist.id.uuidString]
            ) ?? -1
        }

        XCTAssertThrowsError(
            try repository.addSongSection(
                playlistID: playlist.id, itemID: itemID,
                startSeconds: 50, endSeconds: 50, tag: .none, note: "bad"
            )
        ) { error in
            XCTAssertEqual(error as? SongCueError, .invalidRange)
        }
        XCTAssertThrowsError(
            try repository.addSongSection(
                playlistID: playlist.id, itemID: itemID,
                startSeconds: 60, endSeconds: 40, tag: .none, note: "bad"
            )
        ) { error in
            XCTAssertEqual(error as? SongCueError, .invalidRange)
        }

        XCTAssertEqual(
            try repository.loadSongSections(playlistID: playlist.id)[itemID],
            sectionsBefore
        )
        let eventsAfter = try store.dbWriter.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM edit_event WHERE entity_id = ?",
                arguments: [playlist.id.uuidString]
            ) ?? -1
        }
        XCTAssertEqual(eventsAfter, eventsBefore)

        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertTrue(
            try (repository.loadSongSections(playlistID: playlist.id)[itemID] ?? []).isEmpty
        )
    }

    func testUpdateMissingSectionThrows() throws {
        let (_, repository) = try makeRepository()
        let (_, playlist, itemID) = try seededTrack(in: repository)
        let missing = UUID()

        XCTAssertThrowsError(
            try repository.updateSongSection(
                playlistID: playlist.id, itemID: itemID, sectionID: missing,
                startSeconds: 10, endSeconds: 20, tag: .none, note: ""
            )
        ) { error in
            XCTAssertEqual(error as? BuildRepositoryError, .playlistItemNotFound(missing))
        }
    }
}
