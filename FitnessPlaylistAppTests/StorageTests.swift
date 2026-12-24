import XCTest
import GRDB
@testable import FitnessPlaylistApp

final class StorageTests: XCTestCase {
    func testMigrationsAndIntegrity() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        XCTAssertNoThrow(try store.runIntegrityChecks())
        XCTAssertEqual(LibraryStore.schemaVersion, 4)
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
        let s = PlaybackSnapshot(playlistID: UUID(), itemIndex: 3, positionSeconds: 61.25, inCrossfade: false, savedAt: Date())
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

    func testV3DatabaseMigratesToV4WithData() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistMigrate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Library.sqlite")

        let playlistID = UUID()
        let itemID = UUID()
        try makeV3Database(
            at: url,
            seedStatements: [
                """
                INSERT INTO playlist (id, kind, name, notes, version, created_at, updated_at)
                VALUES ('\(playlistID.uuidString)', 'class', 'Legacy Class', 'kept', 1, 10, 20)
                """,
                """
                INSERT INTO playlist_item (id, playlist_id, position, kind, created_at)
                VALUES ('\(itemID.uuidString)', '\(playlistID.uuidString)', 0, 'track', 10)
                """
            ]
        )

        let store = try LibraryStore(path: url)
        XCTAssertNoThrow(try store.runIntegrityChecks())

        let version: String? = try store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value FROM library_setting WHERE key = 'schema_version'"
            )
        }
        XCTAssertEqual(version, "4")

        let playlistName: String? = try store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT name FROM playlist WHERE id = ?",
                arguments: [playlistID.uuidString]
            )
        }
        XCTAssertEqual(playlistName, "Legacy Class")

        let itemCount: Int = try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playlist_item") ?? -1
        }
        XCTAssertEqual(itemCount, 1)

        let sectionColumns: [String] = try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(song_section)").map { row in
                let name: String = row["name"]
                return name
            }
        }
        XCTAssertEqual(
            sectionColumns,
            [
                "id", "playlist_item_id", "playlist_id", "start_seconds", "end_seconds",
                "tag", "note", "created_at", "updated_at"
            ]
        )

        let detailColumns: [String] = try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(song_detail)").map { row in
                let name: String = row["name"]
                return name
            }
        }
        XCTAssertEqual(
            detailColumns,
            ["playlist_item_id", "playlist_id", "title_override", "subtitle", "brief", "updated_at"]
        )

        let indexedColumns: [[String]] = try store.dbWriter.read { db in
            let indexNames = try String.fetchAll(
                db,
                sql: "SELECT name FROM pragma_index_list('song_section')"
            )
            return try indexNames.map { name in
                try Row.fetchAll(
                    db,
                    sql: "SELECT name FROM pragma_index_info(?)",
                    arguments: [name]
                ).compactMap { row in
                    let column: String? = row["name"]
                    return column
                }
            }
        }
        XCTAssertTrue(
            indexedColumns.contains(["playlist_item_id", "start_seconds"]),
            "expected song_section(playlist_item_id, start_seconds) index, got \(indexedColumns)"
        )
    }

    func testSongCueSchemaConstraintsAndCascade() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let playlistID = UUID()
        let itemID = UUID()
        let sectionID = UUID()

        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO playlist (id, kind, name, notes, version, created_at, updated_at)
                VALUES (?, 'class', 'Class', '', 1, 1, 1)
                """,
                arguments: [playlistID.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO playlist_item (id, playlist_id, position, kind, created_at)
                VALUES (?, ?, 0, 'track', 1)
                """,
                arguments: [itemID.uuidString, playlistID.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO song_detail (playlist_item_id, playlist_id, title_override, subtitle, brief, updated_at)
                VALUES (?, ?, NULL, 'Warm-up', 'Light', 1)
                """,
                arguments: [itemID.uuidString, playlistID.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO song_section (id, playlist_item_id, playlist_id, start_seconds, end_seconds, tag, note, created_at, updated_at)
                VALUES (?, ?, ?, 10, 30, 'build', 'note', 1, 1)
                """,
                arguments: [sectionID.uuidString, itemID.uuidString, playlistID.uuidString]
            )
        }

        func insertSection(start: Double, end: Double?) throws {
            try store.dbWriter.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO song_section (id, playlist_item_id, playlist_id, start_seconds, end_seconds, tag, note, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, 'none', '', 1, 1)
                    """,
                    arguments: [UUID().uuidString, itemID.uuidString, playlistID.uuidString, start, end]
                )
            }
        }

        XCTAssertThrowsError(try insertSection(start: -1, end: nil))
        XCTAssertThrowsError(try insertSection(start: 30, end: 30))
        XCTAssertThrowsError(try insertSection(start: 40, end: 30))
        XCTAssertNoThrow(try insertSection(start: 50, end: nil))

        try store.dbWriter.write { db in
            try db.execute(
                sql: "DELETE FROM playlist_item WHERE id = ?",
                arguments: [itemID.uuidString]
            )
        }

        let counts: (detail: Int, section: Int) = try store.dbWriter.read { db in
            let details = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM song_detail") ?? -1
            let sections = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM song_section") ?? -1
            return (details, sections)
        }
        XCTAssertEqual(counts.detail, 0)
        XCTAssertEqual(counts.section, 0)
    }

    // MARK: - Frozen v3 schema fixture

    /// Builds a database file at `url` exactly as a v3 library would look:
    /// the v1–v3 migrations recorded in `grdb_migrations`, v3 table shapes,
    /// and the seeded rows. Migration v4 must open this file without data loss.
    private func makeV3Database(at url: URL, seedStatements: [String]) throws {
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in
            try db.execute(
                sql: "CREATE TABLE grdb_migrations (identifier TEXT PRIMARY KEY NOT NULL)"
            )
            for identifier in ["v1_initial", "v2_beats", "v3_bpm_lock_and_tag"] {
                try db.execute(
                    sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)",
                    arguments: [identifier]
                )
            }
            let schemaStatements = [
                """
                CREATE TABLE library_setting (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                )
                """,
                """
                CREATE TABLE track (
                    id TEXT PRIMARY KEY NOT NULL,
                    content_sha256 TEXT NOT NULL UNIQUE,
                    title TEXT NOT NULL DEFAULT '',
                    artist TEXT NOT NULL DEFAULT '',
                    album TEXT,
                    year INTEGER,
                    genre TEXT,
                    duration_frames INTEGER NOT NULL,
                    sample_rate REAL NOT NULL,
                    channel_count INTEGER NOT NULL,
                    storage_mode TEXT NOT NULL,
                    source_path TEXT NOT NULL,
                    file_rel_path TEXT,
                    status TEXT NOT NULL DEFAULT 'present',
                    missing_since INTEGER,
                    imported_at INTEGER NOT NULL,
                    bpm_tag REAL
                )
                """,
                """
                CREATE TABLE audio_analysis (
                    content_sha256 TEXT NOT NULL,
                    analyzer_version TEXT NOT NULL,
                    bpm_tag REAL,
                    bpm_detected REAL,
                    bpm_effective REAL,
                    bpm_state TEXT NOT NULL,
                    octave_ambiguous INTEGER NOT NULL DEFAULT 0,
                    integrated_lufs REAL,
                    true_peak_dbtp REAL,
                    applied_gain_db REAL,
                    peak_limited INTEGER NOT NULL DEFAULT 0,
                    loudness_shortfall_lu REAL,
                    analyzed_at INTEGER,
                    bpm_locked INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (content_sha256, analyzer_version)
                )
                """,
                """
                CREATE TABLE waveform_peaks (
                    content_sha256 TEXT NOT NULL,
                    resolved_peaks_per_second INTEGER NOT NULL,
                    channels INTEGER NOT NULL,
                    encoding TEXT NOT NULL,
                    data BLOB NOT NULL,
                    generated_from_sha256 TEXT NOT NULL,
                    PRIMARY KEY (content_sha256, resolved_peaks_per_second)
                )
                """,
                """
                CREATE TABLE playlist (
                    id TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    name TEXT NOT NULL,
                    notes TEXT NOT NULL DEFAULT '',
                    template_id TEXT REFERENCES playlist(id),
                    version INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                )
                """,
                """
                CREATE TABLE cut (
                    id TEXT PRIMARY KEY NOT NULL,
                    track_id TEXT NOT NULL REFERENCES track(id) ON DELETE CASCADE,
                    in_frame INTEGER NOT NULL,
                    out_frame INTEGER NOT NULL,
                    fade_in_seconds REAL NOT NULL DEFAULT 2.0,
                    fade_out_seconds REAL NOT NULL DEFAULT 2.0,
                    derived_from_cut_id TEXT REFERENCES cut(id),
                    version INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    CHECK (in_frame >= 0 AND in_frame < out_frame)
                )
                """,
                """
                CREATE TABLE playlist_item (
                    id TEXT PRIMARY KEY NOT NULL,
                    playlist_id TEXT NOT NULL REFERENCES playlist(id) ON DELETE CASCADE,
                    position INTEGER NOT NULL,
                    kind TEXT NOT NULL,
                    track_id TEXT REFERENCES track(id),
                    cut_id TEXT REFERENCES cut(id),
                    transition_out_seconds REAL,
                    segment_name TEXT,
                    segment_duration_seconds REAL,
                    segment_child_ids TEXT,
                    created_at INTEGER NOT NULL,
                    UNIQUE (playlist_id, position)
                )
                """,
                """
                CREATE TABLE edit_event (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    op TEXT NOT NULL,
                    before_json TEXT,
                    after_json TEXT,
                    at INTEGER NOT NULL
                )
                """,
                """
                CREATE TABLE import_source (
                    id TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    "ref" TEXT NOT NULL,
                    imported_at INTEGER NOT NULL
                )
                """,
                """
                CREATE TABLE playback_state (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    playlist_id TEXT NOT NULL,
                    item_index INTEGER NOT NULL,
                    position_seconds REAL NOT NULL,
                    in_crossfade INTEGER NOT NULL,
                    saved_at REAL NOT NULL
                )
                """,
                """
                CREATE TABLE beat (
                    content_sha256 TEXT NOT NULL,
                    analyzer_version TEXT NOT NULL,
                    time_seconds REAL NOT NULL,
                    is_downbeat INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (content_sha256, analyzer_version, time_seconds)
                )
                """
            ]
            for statement in schemaStatements {
                try db.execute(sql: statement)
            }
            try db.execute(
                sql: "INSERT INTO library_setting (key, value) VALUES ('schema_version', '3')"
            )
            for statement in seedStatements {
                try db.execute(sql: statement)
            }
        }
    }
}
