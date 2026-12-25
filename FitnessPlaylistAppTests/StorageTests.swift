import XCTest
import GRDB
@testable import FitnessPlaylistApp

final class StorageTests: XCTestCase {
    func testMigrationsAndIntegrity() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        XCTAssertNoThrow(try store.runIntegrityChecks())
        XCTAssertEqual(LibraryStore.schemaVersion, 6)

        let version: String? = try store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM library_setting WHERE key = 'schema_version'"
            )
        }
        XCTAssertEqual(version, "6")

        let tables = try tableNames(in: store)
        for expected in [
            "track", "track_segment", "playlist", "playlist_entry",
            "playlist_cue", "playlist_edit", "source_folder",
            "audio_analysis", "waveform_peaks", "beat", "library_setting",
            "playback_state", "library_folder"
        ] {
            XCTAssertTrue(tables.contains(expected), "missing v6 table \(expected)")
        }
        for legacy in ["cut", "playlist_item", "edit_event", "import_source", "song_detail", "song_section"] {
            XCTAssertFalse(tables.contains(legacy), "legacy table \(legacy) must be gone")
        }
    }

    func testNewTableColumns() throws {
        let store = try LibraryStore.makeInMemoryForTesting()

        let expected: [String: [String]] = [
            "playlist": ["id", "name", "auto_normalize", "created_at", "updated_at"],
            "playlist_entry": [
                "id", "playlist_id", "track_id", "role", "position",
                "title_override", "subtitle", "brief", "join_mode",
                "join_out_seconds", "join_in_seconds", "join_beat_snap"
            ],
            "playlist_cue": [
                "id", "playlist_id", "entry_id", "start_seconds", "end_seconds",
                "text", "tag"
            ],
            "playlist_edit": [
                "id", "playlist_id", "entry_id", "kind", "start_seconds",
                "end_seconds", "gain_db"
            ],
            "track_segment": [
                "id", "track_id", "start_seconds", "end_seconds", "name", "tag"
            ],
            "source_folder": ["id", "path", "mode", "added_at", "last_scan_at"],
            "playback_state": [
                "id", "playlist_id", "item_index", "position_seconds",
                "in_crossfade", "saved_at", "entry_id",
                "effective_position_seconds", "source_position_seconds"
            ]
        ]
        for (table, columns) in expected {
            XCTAssertEqual(try columnNames(in: store, table: table), columns, "columns for \(table)")
        }

        let trackColumns = try columnNames(in: store, table: "track")
        XCTAssertTrue(trackColumns.contains("deleted_at"))
        XCTAssertTrue(trackColumns.contains("bpm_tag"))
        XCTAssertTrue(trackColumns.contains("missing_since"))
    }

    func testForeignKeyActions() throws {
        let store = try LibraryStore.makeInMemoryForTesting()

        XCTAssertEqual(
            try foreignKeys(in: store, table: "playlist_entry"),
            [
                FK(from: "playlist_id", table: "playlist", onDelete: "CASCADE"),
                FK(from: "track_id", table: "track", onDelete: "RESTRICT")
            ]
        )
        XCTAssertEqual(
            try foreignKeys(in: store, table: "playlist_cue"),
            [
                FK(from: "entry_id", table: "playlist_entry", onDelete: "CASCADE"),
                FK(from: "playlist_id", table: "playlist", onDelete: "CASCADE")
            ]
        )
        XCTAssertEqual(
            try foreignKeys(in: store, table: "playlist_edit"),
            [
                FK(from: "entry_id", table: "playlist_entry", onDelete: "CASCADE"),
                FK(from: "playlist_id", table: "playlist", onDelete: "CASCADE")
            ]
        )
        let segmentFKs = try foreignKeys(in: store, table: "track_segment")
        XCTAssertEqual(segmentFKs, [FK(from: "track_id", table: "track", onDelete: "CASCADE")])
    }

    func testDeletingPlaylistCascadesChildrenAndDeletingReferencedTrackIsRestricted() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let trackID = UUID()
        let playlistID = UUID()
        let entryID = UUID()

        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO track (
                    id, content_sha256, title, artist, duration_frames,
                    sample_rate, channel_count, storage_mode, source_path, imported_at
                ) VALUES (?, 'hash', 'T', 'A', 100, 1000, 2, 'copy', '/tmp/t.wav', 1)
                """,
                arguments: [trackID.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO playlist (id, name, auto_normalize, created_at, updated_at)
                VALUES (?, 'Class', 1, 1, 1)
                """,
                arguments: [playlistID.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO playlist_entry (
                    id, playlist_id, track_id, role, position,
                    join_mode, join_out_seconds, join_in_seconds, join_beat_snap
                ) VALUES (?, ?, ?, 'main', 0, 'crossfade', 1, 1, 0)
                """,
                arguments: [entryID.uuidString, playlistID.uuidString, trackID.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO playlist_cue (id, playlist_id, entry_id, start_seconds, end_seconds, text, tag)
                VALUES (?, ?, ?, 1, 2, 'cue', 'build')
                """,
                arguments: [UUID().uuidString, playlistID.uuidString, entryID.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO playlist_edit (id, playlist_id, entry_id, kind, start_seconds, end_seconds, gain_db)
                VALUES (?, ?, ?, 'hardCut', 1, 2, 0)
                """,
                arguments: [UUID().uuidString, playlistID.uuidString, entryID.uuidString]
            )
        }

        XCTAssertThrowsError(try store.dbWriter.write { db in
            try db.execute(sql: "DELETE FROM track WHERE id = ?", arguments: [trackID.uuidString])
        }, "entry -> track FK must be RESTRICT")

        try store.dbWriter.write { db in
            try db.execute(sql: "DELETE FROM playlist WHERE id = ?", arguments: [playlistID.uuidString])
        }
        let counts: (entries: Int, cues: Int, edits: Int, tracks: Int) = try store.dbWriter.read { db in
            (
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist_entry") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist_cue") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist_edit") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? -1
            )
        }
        XCTAssertEqual(counts.entries, 0)
        XCTAssertEqual(counts.cues, 0)
        XCTAssertEqual(counts.edits, 0)
        XCTAssertEqual(counts.tracks, 1)
    }

    func testCueAndEditRangeChecks() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let trackID = UUID()
        let playlistID = UUID()
        let entryID = UUID()
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO track (
                    id, content_sha256, title, artist, duration_frames,
                    sample_rate, channel_count, storage_mode, source_path, imported_at
                ) VALUES (?, 'hash', 'T', 'A', 100, 1000, 2, 'copy', '/tmp/t.wav', 1)
                """,
                arguments: [trackID.uuidString]
            )
            try db.execute(
                sql: "INSERT INTO playlist (id, name, auto_normalize, created_at, updated_at) VALUES (?, 'C', 1, 1, 1)",
                arguments: [playlistID.uuidString]
            )
            try db.execute(
                sql: "INSERT INTO playlist_entry (id, playlist_id, track_id, role, position, join_mode, join_out_seconds, join_in_seconds, join_beat_snap) VALUES (?, ?, ?, 'main', 0, 'crossfade', 1, 1, 0)",
                arguments: [entryID.uuidString, playlistID.uuidString, trackID.uuidString]
            )
        }
        func insertCue(start: Double, end: Double?) throws {
            try store.dbWriter.write { db in
                try db.execute(
                    sql: "INSERT INTO playlist_cue (id, playlist_id, entry_id, start_seconds, end_seconds, text, tag) VALUES (?, ?, ?, ?, ?, '', NULL)",
                    arguments: [UUID().uuidString, playlistID.uuidString, entryID.uuidString, start, end]
                )
            }
        }
        XCTAssertThrowsError(try insertCue(start: -1, end: nil))
        XCTAssertThrowsError(try insertCue(start: 10, end: 10))
        XCTAssertThrowsError(try insertCue(start: 20, end: 10))
        XCTAssertNoThrow(try insertCue(start: 10, end: nil))
    }

    func testCorruptDatabaseFileFailsToOpen() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistCorrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Library.sqlite")
        try Data((0..<4096).map { _ in UInt8.random(in: 0...255) }).write(to: url)

        XCTAssertThrowsError(try LibraryStore(path: url))
    }

    func testJournalRoundTrip() throws {
        let j = PlaybackJournal(store: try LibraryStore.makeInMemoryForTesting())
        let entryID = UUID()
        let s = PlaybackSnapshot(
            playlistID: UUID(),
            itemIndex: 3,
            positionSeconds: 61.25,
            inCrossfade: false,
            savedAt: Date(),
            entryID: entryID,
            effectivePositionSeconds: 72.5,
            sourcePositionSeconds: 80.125
        )
        j.save(s)
        XCTAssertEqual(j.load(), s)
    }

    func testBackupProducesValidDatabase() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let snapshot = PlaybackSnapshot(
            playlistID: UUID(),
            itemIndex: 1,
            positionSeconds: 12.5,
            inCrossfade: true,
            savedAt: Date()
        )
        PlaybackJournal(store: store).save(snapshot)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let backupURL = directory.appendingPathComponent("backup.sqlite")

        try store.backup(to: backupURL)

        let restored = try LibraryStore(path: backupURL)
        XCTAssertNoThrow(try restored.runIntegrityChecks())
        XCTAssertEqual(PlaybackJournal(store: restored).load(), snapshot)
    }

    // MARK: - Schema introspection helpers

    private struct FK: Equatable {
        let from: String
        let table: String
        let onDelete: String
    }

    private func tableNames(in store: LibraryStore) throws -> [String] {
        try store.dbWriter.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name"
            )
        }
    }

    private func columnNames(in store: LibraryStore, table: String) throws -> [String] {
        try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").map { row in
                let name: String = row["name"]
                return name
            }
        }
    }

    private func foreignKeys(in store: LibraryStore, table: String) throws -> [FK] {
        let keys = try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(\(table))").map { row -> FK in
                let from: String = row["from"]
                let ref: String = row["table"]
                let onDelete: String = row["on_delete"]
                return FK(from: from, table: ref, onDelete: onDelete)
            }
        }
        return keys.sorted { $0.from < $1.from }
    }
}
