import Foundation
import GRDB

enum LibraryStoreError: Error {
    case integrityCheckFailed(quickCheck: [String], integrityCheck: [String])
}

final class LibraryStore {
    static let schemaVersion = 6

    let dbWriter: any DatabaseWriter

    convenience init(path: URL) throws {
        let configuration = Self.makeConfiguration()
        try FileManager.default.createDirectory(
            at: path.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try self.init(writer: DatabasePool(path: path.path, configuration: configuration))
    }

    static func makeInMemoryForTesting() throws -> LibraryStore {
        try LibraryStore(writer: DatabaseQueue(named: nil, configuration: makeConfiguration()))
    }

    private init(writer: any DatabaseWriter) throws {
        self.dbWriter = writer
        try Self.migrate(writer)
        try Self.recordSchemaVersion(writer)
        // Fail closed on launch when the library file is corrupt; the app
        // surfaces the thrown init error instead of running on a bad database.
        try runIntegrityChecks()
    }

    func runIntegrityChecks() throws {
        try dbWriter.read { db in
            let quickCheck = try String.fetchAll(db, sql: "PRAGMA quick_check")
            let integrityCheck = try String.fetchAll(db, sql: "PRAGMA integrity_check")
            guard quickCheck == ["ok"], integrityCheck == ["ok"] else {
                throw LibraryStoreError.integrityCheckFailed(
                    quickCheck: quickCheck,
                    integrityCheck: integrityCheck
                )
            }
        }
    }

    func backup(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try dbWriter.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM INTO ?", arguments: [url.path])
        }
    }

    private static func makeConfiguration() -> Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            if !db.configuration.readonly {
                try db.execute(sql: "PRAGMA journal_mode = WAL")
                try db.execute(sql: "PRAGMA synchronous = FULL")
            }
        }
        return configuration
    }

    /// Local data is disposable: v5 is a destructive cutover. Any pre-v5
    /// database has its legacy tables dropped (child-first so FK cascades
    /// cannot block the drop) and is rebuilt with the fresh workspace schema.
    private static func migrate(_ writer: any DatabaseWriter) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v5_fresh_workspace") { db in
            for table in legacyTablesToDrop {
                try db.execute(sql: "DROP TABLE IF EXISTS \(table)")
            }
            for statement in schemaStatements {
                try db.execute(sql: statement)
            }
        }
        migrator.registerMigration("v6_library_curation") { db in
            try db.execute(
                sql: """
                CREATE TABLE IF NOT EXISTS library_folder (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    created_at INTEGER NOT NULL
                )
                """
            )
            try db.execute(
                sql: "ALTER TABLE track ADD COLUMN comment TEXT NOT NULL DEFAULT ''"
            )
            try db.execute(
                sql: "ALTER TABLE track ADD COLUMN play_count INTEGER NOT NULL DEFAULT 0"
            )
            try db.execute(
                sql: "ALTER TABLE track ADD COLUMN folder_id TEXT REFERENCES library_folder(id) ON DELETE SET NULL"
            )
        }
        try migrator.migrate(writer)
    }

    private static func recordSchemaVersion(_ writer: any DatabaseWriter) throws {
        try writer.write { db in
            try db.execute(
                sql: """
                INSERT INTO library_setting (key, value) VALUES ('schema_version', ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """,
                arguments: [String(schemaVersion)]
            )
        }
    }

    private static let legacyTablesToDrop: [String] = [
        "playlist_cue",
        "playlist_edit",
        "song_section",
        "song_detail",
        "playlist_item",
        "playlist_entry",
        "track_segment",
        "cut",
        "edit_event",
        "import_source",
        "playlist",
        "track",
        "audio_analysis",
        "waveform_peaks",
        "beat",
        "playback_state",
        "source_folder",
        "library_setting"
    ]

    private static let schemaStatements: [String] = [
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
            bpm_tag REAL,
            deleted_at INTEGER
        )
        """,
        """
        CREATE TABLE track_segment (
            id TEXT PRIMARY KEY NOT NULL,
            track_id TEXT NOT NULL REFERENCES track(id) ON DELETE CASCADE,
            start_seconds REAL NOT NULL CHECK (start_seconds >= 0),
            end_seconds REAL NOT NULL CHECK (end_seconds > start_seconds),
            name TEXT NOT NULL,
            tag TEXT NOT NULL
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
            bpm_locked INTEGER NOT NULL DEFAULT 0,
            octave_ambiguous INTEGER NOT NULL DEFAULT 0,
            integrated_lufs REAL,
            true_peak_dbtp REAL,
            applied_gain_db REAL,
            peak_limited INTEGER NOT NULL DEFAULT 0,
            loudness_shortfall_lu REAL,
            analyzed_at INTEGER,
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
        CREATE TABLE beat (
            content_sha256 TEXT NOT NULL,
            analyzer_version TEXT NOT NULL,
            time_seconds REAL NOT NULL,
            is_downbeat INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (content_sha256, analyzer_version, time_seconds)
        )
        """,
        """
        CREATE TABLE playlist (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            auto_normalize INTEGER NOT NULL DEFAULT 1,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        )
        """,
        """
        CREATE TABLE playlist_entry (
            id TEXT PRIMARY KEY NOT NULL,
            playlist_id TEXT NOT NULL REFERENCES playlist(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL REFERENCES track(id) ON DELETE RESTRICT,
            role TEXT NOT NULL,
            position INTEGER NOT NULL,
            title_override TEXT,
            subtitle TEXT NOT NULL DEFAULT '',
            brief TEXT NOT NULL DEFAULT '',
            join_mode TEXT NOT NULL DEFAULT 'crossfade',
            join_out_seconds REAL NOT NULL DEFAULT 1,
            join_in_seconds REAL NOT NULL DEFAULT 1,
            join_beat_snap INTEGER NOT NULL DEFAULT 0
        )
        """,
        """
        CREATE TABLE playlist_cue (
            id TEXT PRIMARY KEY NOT NULL,
            playlist_id TEXT NOT NULL REFERENCES playlist(id) ON DELETE CASCADE,
            entry_id TEXT NOT NULL REFERENCES playlist_entry(id) ON DELETE CASCADE,
            start_seconds REAL NOT NULL CHECK (start_seconds >= 0),
            end_seconds REAL CHECK (end_seconds IS NULL OR end_seconds > start_seconds),
            text TEXT NOT NULL DEFAULT '',
            tag TEXT
        )
        """,
        """
        CREATE TABLE playlist_edit (
            id TEXT PRIMARY KEY NOT NULL,
            playlist_id TEXT NOT NULL REFERENCES playlist(id) ON DELETE CASCADE,
            entry_id TEXT NOT NULL REFERENCES playlist_entry(id) ON DELETE CASCADE,
            kind TEXT NOT NULL,
            start_seconds REAL NOT NULL CHECK (start_seconds >= 0),
            end_seconds REAL CHECK (end_seconds IS NULL OR end_seconds > start_seconds),
            gain_db REAL NOT NULL DEFAULT 0
        )
        """,
        """
        CREATE TABLE source_folder (
            id TEXT PRIMARY KEY NOT NULL,
            path TEXT NOT NULL,
            mode TEXT NOT NULL,
            added_at INTEGER NOT NULL,
            last_scan_at INTEGER
        )
        """,
        """
        CREATE TABLE playback_state (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            playlist_id TEXT NOT NULL,
            item_index INTEGER NOT NULL,
            position_seconds REAL NOT NULL,
            in_crossfade INTEGER NOT NULL,
            saved_at REAL NOT NULL,
            entry_id TEXT,
            effective_position_seconds REAL,
            source_position_seconds REAL
        )
        """,
        """
        CREATE INDEX idx_track_segment_track_start
            ON track_segment (track_id, start_seconds)
        """,
        """
        CREATE INDEX idx_playlist_entry_playlist_position
            ON playlist_entry (playlist_id, position)
        """,
        """
        CREATE INDEX idx_playlist_cue_entry_start
            ON playlist_cue (entry_id, start_seconds)
        """,
        """
        CREATE INDEX idx_playlist_edit_entry_start
            ON playlist_edit (entry_id, start_seconds)
        """
    ]
}
