import Foundation
import GRDB

enum LibraryStoreError: Error {
    case integrityCheckFailed(quickCheck: [String], integrityCheck: [String])
}

final class LibraryStore {
    static let schemaVersion = 4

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

    private static func migrate(_ writer: any DatabaseWriter) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_initial") { db in
            for statement in schemaStatements {
                try db.execute(sql: statement)
            }
        }
        migrator.registerMigration("v2_beats") { db in
            try db.execute(sql: beatTableStatement)
        }
        migrator.registerMigration("v3_bpm_lock_and_tag") { db in
            try db.execute(
                sql: "ALTER TABLE audio_analysis ADD COLUMN bpm_locked INTEGER NOT NULL DEFAULT 0"
            )
            try db.execute(sql: "ALTER TABLE track ADD COLUMN bpm_tag REAL")
        }
        migrator.registerMigration("v4_song_cue_sheets") { db in
            for statement in songCueSchemaStatements {
                try db.execute(sql: statement)
            }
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

    /// v2: persisted beat/downbeat grid, keyed by content hash + analyzer
    /// version so a model bump writes a new grid while the old one can remain
    /// (readers pick the latest analyzer version present).
    private static let beatTableStatement = """
        CREATE TABLE beat (
            content_sha256 TEXT NOT NULL,
            analyzer_version TEXT NOT NULL,
            time_seconds REAL NOT NULL,
            is_downbeat INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (content_sha256, analyzer_version, time_seconds)
        )
        """

    /// v4: per-song detail and cue sections, owned by the playlist item so
    /// removing an item (or its playlist) cascades the sheet.
    private static let songCueSchemaStatements: [String] = [
        """
        CREATE TABLE song_detail (
            playlist_item_id TEXT PRIMARY KEY NOT NULL REFERENCES playlist_item(id) ON DELETE CASCADE,
            playlist_id TEXT NOT NULL REFERENCES playlist(id) ON DELETE CASCADE,
            title_override TEXT,
            subtitle TEXT NOT NULL DEFAULT '',
            brief TEXT NOT NULL DEFAULT '',
            updated_at INTEGER NOT NULL
        )
        """,
        """
        CREATE TABLE song_section (
            id TEXT PRIMARY KEY NOT NULL,
            playlist_item_id TEXT NOT NULL REFERENCES playlist_item(id) ON DELETE CASCADE,
            playlist_id TEXT NOT NULL REFERENCES playlist(id) ON DELETE CASCADE,
            start_seconds REAL NOT NULL CHECK (start_seconds >= 0),
            end_seconds REAL CHECK (end_seconds IS NULL OR end_seconds > start_seconds),
            tag TEXT NOT NULL DEFAULT 'none',
            note TEXT NOT NULL DEFAULT '',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        )
        """,
        """
        CREATE INDEX idx_song_section_playlist_item_start
            ON song_section (playlist_item_id, start_seconds)
        """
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
            imported_at INTEGER NOT NULL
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
        """
    ]
}
