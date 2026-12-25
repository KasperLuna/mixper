import Foundation
import GRDB

enum LibraryRepositoryError: Error, Equatable {
    case trackNotFound(UUID)
    case libraryRootUnavailable
}

struct LibraryRepository {
    private let store: LibraryStore
    private let libraryRoot: URL?

    init(store: LibraryStore, libraryRoot: URL? = nil) {
        self.store = store
        if let libraryRoot {
            self.libraryRoot = libraryRoot
        } else {
            let path = store.dbWriter.path
            self.libraryRoot = path.hasPrefix("/")
                ? URL(fileURLWithPath: path).deletingLastPathComponent()
                : nil
        }
    }

    func loadTracks(includeUnavailable: Bool = false) throws -> [Track] {
        let sql = includeUnavailable
            ? "SELECT * FROM track ORDER BY imported_at, id"
            : "SELECT * FROM track WHERE status = 'present' ORDER BY imported_at, id"
        return try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: sql).compactMap {
                Self.track(from: $0, libraryRoot: libraryRoot)
            }
        }
    }

    func loadTrack(id: UUID) throws -> Track? {
        try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM track WHERE id = ?",
                arguments: [id.uuidString]
            ) else { return nil }
            return Self.track(from: row, libraryRoot: libraryRoot)
        }
    }

    /// Returns the beat grid for the Track's content from the latest
    /// analyzer version that has beat rows (an analysis row with the newest
    /// analyzed_at wins, then analyzer_version as a stable tiebreaker).
    func loadBeats(contentSHA256: String) throws -> [Beat] {
        try store.dbWriter.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT b.analyzer_version, b.time_seconds, b.is_downbeat
                FROM beat b
                LEFT JOIN audio_analysis a
                  ON a.content_sha256 = b.content_sha256
                 AND a.analyzer_version = b.analyzer_version
                WHERE b.content_sha256 = ?
                ORDER BY COALESCE(a.analyzed_at, -1) DESC,
                         b.analyzer_version DESC,
                         b.time_seconds ASC
                """,
                arguments: [contentSHA256]
            )
            guard let version: String = rows.first?["analyzer_version"] else { return [] }
            return rows.compactMap { row in
                let rowVersion: String = row["analyzer_version"]
                guard rowVersion == version else { return nil }
                let time: Double = row["time_seconds"]
                let downbeat: Int64 = row["is_downbeat"]
                return Beat(timeSeconds: time, isDownbeat: downbeat != 0)
            }
        }
    }

    func updateTrackMetadata(id: UUID, title: String, artist: String, genre: String?) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE track SET title = ?, artist = ?, genre = ? WHERE id = ?",
                arguments: [title, artist, genre, id.uuidString]
            )
        }
    }

    func markTrackDeleted(id: UUID) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE track
                SET status = ?, deleted_at = ?, missing_since = NULL
                WHERE id = ?
                """,
                arguments: [
                    Track.Status.deleted.rawValue,
                    Int64(Date().timeIntervalSince1970),
                    id.uuidString
                ]
            )
        }
    }

    func updateTrackAfterLocate(id: UUID, url: URL, mode: StorageModeChoice) throws {
        let standardized = url.standardizedFileURL
        guard let existing = try loadTrack(id: id) else {
            throw LibraryRepositoryError.trackNotFound(id)
        }
        var identity = FileIdentity()
        let hash = try identity.sha256(of: standardized)
        guard hash == existing.contentSHA256 else {
            throw RelinkError.contentHashMismatch(
                trackID: id,
                expected: existing.contentSHA256,
                actual: hash
            )
        }
        let modeRaw: String
        let relPath: String?
        switch mode {
        case .reference:
            modeRaw = "reference"
            relPath = nil
        case .copyDefault:
            guard let libraryRoot else { throw LibraryRepositoryError.libraryRootUnavailable }
            let copied = try Importer(store: store, libraryRoot: libraryRoot).copyIntoLibrary(
                sourceURL: standardized,
                hash: hash,
                fileExtension: standardized.pathExtension.lowercased()
            )
            modeRaw = "copy"
            relPath = copied.relPath
        }
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE track
                SET storage_mode = ?,
                    source_path = ?,
                    file_rel_path = ?,
                    status = ?,
                    missing_since = NULL,
                    deleted_at = NULL
                WHERE id = ?
                """,
                arguments: [
                    modeRaw,
                    standardized.path,
                    relPath,
                    Track.Status.present.rawValue,
                    id.uuidString
                ]
            )
        }
    }

    func loadSegments(trackID: UUID) throws -> [TrackSegment] {
        try store.dbWriter.read { db in
            try Self.segments(in: db, trackID: trackID)
        }
    }

    func saveSegments(trackID: UUID, segments: [TrackSegment]) throws {
        try store.dbWriter.write { db in
            let trackDuration = try Self.trackDuration(in: db, trackID: trackID)
            try Self.replaceSegments(
                in: db,
                trackID: trackID,
                segments: segments,
                trackDuration: trackDuration
            )
        }
    }

    // MARK: - Source folders

    func loadSourceFolders() throws -> [SourceFolder] {
        try store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM source_folder ORDER BY added_at, id"
            ).compactMap { Self.sourceFolder(from: $0) }
        }
    }

    func loadSourceFolder(id: UUID) throws -> SourceFolder? {
        try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM source_folder WHERE id = ?",
                arguments: [id.uuidString]
            ) else { return nil }
            return Self.sourceFolder(from: row)
        }
    }

    func addSourceFolder(url: URL, mode: StorageModeChoice) throws -> SourceFolder {
        let folder = SourceFolder(
            id: UUID(),
            path: url.standardizedFileURL,
            mode: mode,
            addedAt: Date(),
            lastScanAt: nil
        )
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO source_folder (id, path, mode, added_at, last_scan_at)
                VALUES (?, ?, ?, ?, ?)
                """,
                arguments: [
                    folder.id.uuidString,
                    folder.path.path,
                    Self.encoded(folder.mode),
                    Int64(folder.addedAt.timeIntervalSince1970),
                    folder.lastScanAt.map { Int64($0.timeIntervalSince1970) }
                ]
            )
        }
        return folder
    }

    func removeSourceFolder(id: UUID) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "DELETE FROM source_folder WHERE id = ?",
                arguments: [id.uuidString]
            )
        }
    }

    func updateSourceFolderScan(id: UUID, lastScanAt: Date?) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE source_folder SET last_scan_at = ? WHERE id = ?",
                arguments: [
                    lastScanAt.map { Int64($0.timeIntervalSince1970) },
                    id.uuidString
                ]
            )
        }
    }

    private static func encoded(_ mode: StorageModeChoice) -> String {
        switch mode {
        case .copyDefault: return "copy"
        case .reference: return "reference"
        }
    }

    private static func sourceFolder(from row: Row) -> SourceFolder? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        let path: String = row["path"]
        let modeRaw: String = row["mode"]
        let addedAtRaw: Int64 = row["added_at"]
        let lastScanRaw: Int64? = row["last_scan_at"]
        return SourceFolder(
            id: id,
            path: URL(fileURLWithPath: path),
            mode: modeRaw == "reference" ? .reference : .copyDefault,
            addedAt: Date(timeIntervalSince1970: TimeInterval(addedAtRaw)),
            lastScanAt: lastScanRaw.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    // MARK: - Internal persistence helpers

    static func segments(in db: Database, trackID: UUID) throws -> [TrackSegment] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT * FROM track_segment
            WHERE track_id = ?
            ORDER BY start_seconds, id
            """,
            arguments: [trackID.uuidString]
        ).compactMap { row in
            guard let id = UUID(uuidString: row["id"]),
                  let segmentTrackID = UUID(uuidString: row["track_id"]) else { return nil }
            let tagRaw: String = row["tag"]
            return TrackSegment(
                id: id,
                trackID: segmentTrackID,
                startSeconds: row["start_seconds"],
                endSeconds: row["end_seconds"],
                name: row["name"],
                tag: AnnotationTag(rawValue: tagRaw) ?? .other
            )
        }
    }

    static func trackDuration(in db: Database, trackID: UUID) throws -> Double {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT duration_frames, sample_rate FROM track WHERE id = ?",
            arguments: [trackID.uuidString]
        ) else {
            throw LibraryRepositoryError.trackNotFound(trackID)
        }
        let frames: Int64 = row["duration_frames"]
        let sampleRate: Double = row["sample_rate"]
        return Double(frames) / sampleRate
    }

    /// Replaces all segments for a track after normalizing/clamping them and
    /// splitting overlaps through `AnnotationRules.insertingSegment`.
    static func replaceSegments(
        in db: Database,
        trackID: UUID,
        segments: [TrackSegment],
        trackDuration: Double
    ) throws {
        let ordered = segments.sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds {
                return lhs.startSeconds < rhs.startSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        var resolved: [TrackSegment] = []
        for var segment in ordered {
            segment.trackID = trackID
            resolved = try AnnotationRules.insertingSegment(
                segment,
                into: resolved,
                trackDuration: trackDuration
            )
        }
        try db.execute(
            sql: "DELETE FROM track_segment WHERE track_id = ?",
            arguments: [trackID.uuidString]
        )
        for segment in resolved {
            try db.execute(
                sql: """
                INSERT INTO track_segment
                    (id, track_id, start_seconds, end_seconds, name, tag)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    segment.id.uuidString,
                    trackID.uuidString,
                    segment.startSeconds,
                    segment.endSeconds,
                    segment.name,
                    segment.tag.rawValue
                ]
            )
        }
    }

    // MARK: - Row decoding

    static func track(from row: Row, libraryRoot: URL?) -> Track? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        let sourcePath: String = row["source_path"]
        let modeRaw: String = row["storage_mode"]
        let relPath: String? = row["file_rel_path"]

        let storageMode: StorageMode
        if modeRaw == "copy" {
            let absolute: URL
            if let relPath, relPath.hasPrefix("/") {
                absolute = URL(fileURLWithPath: relPath)
            } else if let relPath, let libraryRoot {
                absolute = libraryRoot.appendingPathComponent(relPath)
            } else {
                absolute = URL(fileURLWithPath: sourcePath)
            }
            storageMode = .managedCopy(absolute)
        } else {
            storageMode = .reference(URL(fileURLWithPath: sourcePath))
        }

        let statusRaw: String = row["status"]
        let importedAtRaw: Int64 = row["imported_at"]
        let missingSinceRaw: Int64? = row["missing_since"]
        let deletedAtRaw: Int64? = row["deleted_at"]

        return Track(
            id: id,
            contentSHA256: row["content_sha256"],
            title: row["title"],
            artist: row["artist"],
            album: row["album"],
            year: row["year"],
            genre: row["genre"],
            durationFrames: row["duration_frames"],
            sampleRate: row["sample_rate"],
            channelCount: row["channel_count"],
            storageMode: storageMode,
            sourcePath: URL(fileURLWithPath: sourcePath),
            status: Track.Status(rawValue: statusRaw) ?? .present,
            missingSince: missingSinceRaw.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            importedAt: Date(timeIntervalSince1970: TimeInterval(importedAtRaw)),
            bpmTag: row["bpm_tag"],
            deletedAt: deletedAtRaw.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            comment: (row["comment"] as String?) ?? "",
            playCount: (row["play_count"] as Int64?).map { Int($0) } ?? 0,
            folderID: (row["folder_id"] as String?).flatMap { UUID(uuidString: $0) }
        )
    }

    // MARK: - Curation

    func loadFolders() throws -> [LibraryFolder] {
        try store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM library_folder ORDER BY name COLLATE NOCASE, id"
            ).compactMap { row in
                guard let id = UUID(uuidString: row["id"]) else { return nil }
                let createdAtRaw: Int64 = row["created_at"]
                return LibraryFolder(
                    id: id,
                    name: row["name"],
                    createdAt: Date(timeIntervalSince1970: TimeInterval(createdAtRaw))
                )
            }
        }
    }

    func createFolder(name: String) throws -> LibraryFolder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = LibraryFolder(id: UUID(), name: trimmed, createdAt: Date())
        try store.dbWriter.write { db in
            try db.execute(
                sql: "INSERT INTO library_folder (id, name, created_at) VALUES (?, ?, ?)",
                arguments: [
                    folder.id.uuidString,
                    folder.name,
                    Int64(folder.createdAt.timeIntervalSince1970)
                ]
            )
        }
        return folder
    }

    func renameFolder(id: UUID, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE library_folder SET name = ? WHERE id = ?",
                arguments: [trimmed, id.uuidString]
            )
        }
    }

    func deleteFolder(id: UUID) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "DELETE FROM library_folder WHERE id = ?",
                arguments: [id.uuidString]
            )
        }
    }

    func assignFolder(trackIDs: [UUID], folderID: UUID?) throws {
        guard !trackIDs.isEmpty else { return }
        try store.dbWriter.write { db in
            let resolvedFolderID: String?
            if let folderID {
                let exists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM library_folder WHERE id = ?)",
                    arguments: [folderID.uuidString]
                ) ?? false
                resolvedFolderID = exists ? folderID.uuidString : nil
            } else {
                resolvedFolderID = nil
            }
            for trackID in trackIDs {
                try db.execute(
                    sql: "UPDATE track SET folder_id = ? WHERE id = ?",
                    arguments: [resolvedFolderID, trackID.uuidString]
                )
            }
        }
    }

    func updateComment(trackID: UUID, comment: String) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE track SET comment = ? WHERE id = ?",
                arguments: [comment, trackID.uuidString]
            )
        }
    }

    func setPlayCount(trackID: UUID, count: Int) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE track SET play_count = ? WHERE id = ?",
                arguments: [max(count, 0), trackID.uuidString]
            )
        }
    }

    func incrementPlayCount(trackID: UUID) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE track SET play_count = play_count + 1 WHERE id = ?",
                arguments: [trackID.uuidString]
            )
        }
    }

}
