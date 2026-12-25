import Foundation
import GRDB

enum PlaylistRepositoryError: Error, Equatable {
    case playlistNotFound(UUID)
}

struct PreviousEntryOccurrence: Identifiable, Equatable {
    let id: UUID
    let playlistID: UUID
    let playlistName: String
    let entryTitle: String
    let subtitle: String
    let brief: String
    let cues: [PlaylistCue]
}

struct PlaylistSnapshot: Equatable {
    var playlist: Playlist
    var entries: [PlaylistEntry]
    var cues: [PlaylistCue]
    var edits: [PlaylistEdit]
    var segmentsByTrack: [UUID: [TrackSegment]]
}

struct PlaylistRepository {
    private let store: LibraryStore

    init(store: LibraryStore) {
        self.store = store
    }

    // MARK: - Playlists

    func loadPlaylists() throws -> [Playlist] {
        try store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM playlist ORDER BY created_at, id"
            ).compactMap(Self.playlist(from:))
        }
    }

    func loadPlaylist(id: UUID) throws -> Playlist? {
        try store.dbWriter.read { db in
            try Self.playlistRow(in: db, id: id).flatMap(Self.playlist(from:))
        }
    }

    func createPlaylist(name: String) throws -> Playlist {
        let now = Date()
        let playlist = Playlist(
            id: UUID(),
            name: name,
            autoNormalize: true,
            createdAt: now,
            updatedAt: now
        )
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO playlist (id, name, auto_normalize, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?)
                """,
                arguments: [
                    playlist.id.uuidString,
                    playlist.name,
                    playlist.autoNormalize,
                    playlist.createdAt.timeIntervalSince1970,
                    playlist.updatedAt.timeIntervalSince1970
                ]
            )
        }
        return playlist
    }

    func renamePlaylist(id: UUID, name: String) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE playlist SET name = ?, updated_at = ? WHERE id = ?",
                arguments: [name, Date().timeIntervalSince1970, id.uuidString]
            )
        }
    }

    func setAutoNormalize(playlistID: UUID, enabled: Bool) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE playlist SET auto_normalize = ?, updated_at = ? WHERE id = ?",
                arguments: [enabled, Date().timeIntervalSince1970, playlistID.uuidString]
            )
        }
    }

    func duplicatePlaylist(id: UUID) throws -> Playlist {
        let original = try loadSnapshot(playlistID: id)
        let now = Date()
        let newPlaylist = Playlist(
            id: UUID(),
            name: "\(original.playlist.name) Copy",
            autoNormalize: original.playlist.autoNormalize,
            createdAt: now,
            updatedAt: now
        )
        var entryIDMap: [UUID: UUID] = [:]
        let newEntries = original.entries.map { entry -> PlaylistEntry in
            let newID = UUID()
            entryIDMap[entry.id] = newID
            return PlaylistEntry(
                id: newID,
                playlistID: newPlaylist.id,
                trackID: entry.trackID,
                role: entry.role,
                position: entry.position,
                titleOverride: entry.titleOverride,
                subtitle: entry.subtitle,
                brief: entry.brief,
                join: entry.join
            )
        }
        let newCues = original.cues.compactMap { cue -> PlaylistCue? in
            guard let entryID = entryIDMap[cue.entryID] else { return nil }
            return PlaylistCue(
                id: UUID(),
                playlistID: newPlaylist.id,
                entryID: entryID,
                startSeconds: cue.startSeconds,
                endSeconds: cue.endSeconds,
                text: cue.text,
                tag: cue.tag
            )
        }
        let newEdits = original.edits.compactMap { edit -> PlaylistEdit? in
            guard let entryID = entryIDMap[edit.entryID] else { return nil }
            return PlaylistEdit(
                id: UUID(),
                playlistID: newPlaylist.id,
                entryID: entryID,
                kind: edit.kind,
                startSeconds: edit.startSeconds,
                endSeconds: edit.endSeconds,
                gainDB: edit.gainDB
            )
        }
        try saveSnapshot(
            PlaylistSnapshot(
                playlist: newPlaylist,
                entries: newEntries,
                cues: newCues,
                edits: newEdits,
                segmentsByTrack: [:]
            )
        )
        return try loadPlaylist(id: newPlaylist.id) ?? newPlaylist
    }

    func deletePlaylist(id: UUID) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "DELETE FROM playlist WHERE id = ?",
                arguments: [id.uuidString]
            )
        }
    }

    /// Appends Tracks to the end of Main in order with the default crossfade,
    /// keeping any existing Walk-out entries after the new Main entries.
    /// `copies` maps a Track ID to a prior Playlist Entry whose subtitle,
    /// brief, and Cues are copied onto the new entry (never Joins/Edits).
    func appendMainTracks(
        trackIDs: [UUID],
        playlistID: UUID,
        copies: [UUID: UUID] = [:]
    ) throws {
        guard !trackIDs.isEmpty else { return }
        var snapshot = try loadSnapshot(playlistID: playlistID)
        var entries = snapshot.entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let insertionIndex: Int
        if let lastMain = entries.lastIndex(where: { $0.role == .main }) {
            insertionIndex = lastMain + 1
        } else if let firstWalkOut = entries.firstIndex(where: { $0.role == .walkOut }) {
            insertionIndex = firstWalkOut
        } else {
            insertionIndex = entries.count
        }
        var copyData: [UUID: (subtitle: String, brief: String, cues: [PlaylistCue])] = [:]
        for (trackID, sourceEntryID) in copies {
            copyData[trackID] = try presentationCopy(entryID: sourceEntryID)
        }
        var copiedCues: [PlaylistCue] = []
        let newEntries = trackIDs.map { trackID in
            let entryID = UUID()
            guard let source = copyData[trackID] else {
                return PlaylistEntry(
                    id: entryID,
                    playlistID: playlistID,
                    trackID: trackID,
                    role: .main,
                    position: 0,
                    titleOverride: nil,
                    subtitle: "",
                    brief: "",
                    join: .crossfade1s
                )
            }
            for cue in source.cues {
                copiedCues.append(
                    PlaylistCue(
                        id: UUID(),
                        playlistID: playlistID,
                        entryID: entryID,
                        startSeconds: cue.startSeconds,
                        endSeconds: cue.endSeconds,
                        text: cue.text,
                        tag: cue.tag
                    )
                )
            }
            return PlaylistEntry(
                id: entryID,
                playlistID: playlistID,
                trackID: trackID,
                role: .main,
                position: 0,
                titleOverride: nil,
                subtitle: source.subtitle,
                brief: source.brief,
                join: .crossfade1s
            )
        }
        entries.insert(contentsOf: newEntries, at: insertionIndex)
        for index in entries.indices {
            entries[index].position = index
        }
        snapshot.entries = entries
        snapshot.cues.append(contentsOf: copiedCues)
        try saveSnapshot(snapshot)
    }

    func entryExists(trackID: UUID, inPlaylistID playlistID: UUID) throws -> Bool {
        try store.dbWriter.read { db in
            try Bool.fetchOne(
                db,
                sql: """
                SELECT EXISTS(
                    SELECT 1 FROM playlist_entry
                    WHERE track_id = ? AND playlist_id = ?
                )
                """,
                arguments: [trackID.uuidString, playlistID.uuidString]
            ) ?? false
        }
    }

    func previousOccurrences(
        forTrackID trackID: UUID,
        excludingPlaylistID: UUID
    ) throws -> [PreviousEntryOccurrence] {
        try store.dbWriter.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT e.id AS entry_id, e.playlist_id, e.subtitle, e.brief,
                       e.title_override, t.title AS track_title, p.name AS playlist_name
                FROM playlist_entry e
                JOIN playlist p ON p.id = e.playlist_id
                JOIN track t ON t.id = e.track_id
                WHERE e.track_id = ? AND e.playlist_id != ?
                ORDER BY p.created_at DESC, p.id, e.position, e.id
                """,
                arguments: [trackID.uuidString, excludingPlaylistID.uuidString]
            )
            return try rows.compactMap { row in
                guard let entryID = UUID(uuidString: row["entry_id"]),
                      let playlistID = UUID(uuidString: row["playlist_id"]) else { return nil }
                let titleOverride: String? = row["title_override"]
                let trackTitle: String = row["track_title"]
                let cues = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM playlist_cue
                    WHERE entry_id = ?
                    ORDER BY start_seconds, id
                    """,
                    arguments: [entryID.uuidString]
                ).compactMap(Self.cue(from:))
                return PreviousEntryOccurrence(
                    id: entryID,
                    playlistID: playlistID,
                    playlistName: row["playlist_name"],
                    entryTitle: titleOverride ?? trackTitle,
                    subtitle: row["subtitle"],
                    brief: row["brief"],
                    cues: cues
                )
            }
        }
    }

    func presentationCopy(entryID: UUID) throws -> (subtitle: String, brief: String, cues: [PlaylistCue]) {
        try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT subtitle, brief FROM playlist_entry WHERE id = ?",
                arguments: [entryID.uuidString]
            ) else { return ("", "", []) }
            let cues = try Row.fetchAll(
                db,
                sql: """
                SELECT * FROM playlist_cue
                WHERE entry_id = ?
                ORDER BY start_seconds, id
                """,
                arguments: [entryID.uuidString]
            ).compactMap(Self.cue(from:))
            let subtitle: String = row["subtitle"]
            let brief: String = row["brief"]
            return (subtitle, brief, cues)
        }
    }

    // MARK: - Snapshots

    func loadSnapshot(playlistID: UUID) throws -> PlaylistSnapshot {
        try store.dbWriter.read { db in
            guard let playlistRow = try Self.playlistRow(in: db, id: playlistID),
                  let playlist = Self.playlist(from: playlistRow) else {
                throw PlaylistRepositoryError.playlistNotFound(playlistID)
            }
            let entries = try Row.fetchAll(
                db,
                sql: """
                SELECT * FROM playlist_entry
                WHERE playlist_id = ?
                ORDER BY position, id
                """,
                arguments: [playlistID.uuidString]
            ).compactMap(Self.entry(from:))
            let cues = try Row.fetchAll(
                db,
                sql: """
                SELECT * FROM playlist_cue
                WHERE playlist_id = ?
                ORDER BY start_seconds, id
                """,
                arguments: [playlistID.uuidString]
            ).compactMap(Self.cue(from:))
            let edits = try Row.fetchAll(
                db,
                sql: """
                SELECT * FROM playlist_edit
                WHERE playlist_id = ?
                ORDER BY start_seconds, id
                """,
                arguments: [playlistID.uuidString]
            ).compactMap(Self.edit(from:))

            var seenTracks = Set<UUID>()
            var segmentsByTrack: [UUID: [TrackSegment]] = [:]
            for entry in entries where seenTracks.insert(entry.trackID).inserted {
                segmentsByTrack[entry.trackID] = try LibraryRepository.segments(
                    in: db,
                    trackID: entry.trackID
                )
            }
            return PlaylistSnapshot(
                playlist: playlist,
                entries: entries,
                cues: cues,
                edits: edits,
                segmentsByTrack: segmentsByTrack
            )
        }
    }

    func loadAllSnapshots() throws -> [PlaylistSnapshot] {
        let playlists = try loadPlaylists()
        return try playlists.map { try loadSnapshot(playlistID: $0.id) }
    }

    func saveSnapshot(_ snapshot: PlaylistSnapshot) throws {
        let now = Date()
        try store.dbWriter.write { db in
            let playlist = snapshot.playlist
            try db.execute(
                sql: """
                INSERT INTO playlist (id, name, auto_normalize, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    auto_normalize = excluded.auto_normalize,
                    updated_at = excluded.updated_at
                """,
                arguments: [
                    playlist.id.uuidString,
                    playlist.name,
                    playlist.autoNormalize,
                    playlist.createdAt.timeIntervalSince1970,
                    now.timeIntervalSince1970
                ]
            )

            try db.execute(
                sql: "DELETE FROM playlist_cue WHERE playlist_id = ?",
                arguments: [playlist.id.uuidString]
            )
            try db.execute(
                sql: "DELETE FROM playlist_edit WHERE playlist_id = ?",
                arguments: [playlist.id.uuidString]
            )
            try db.execute(
                sql: "DELETE FROM playlist_entry WHERE playlist_id = ?",
                arguments: [playlist.id.uuidString]
            )

            for entry in snapshot.entries {
                try db.execute(
                    sql: """
                    INSERT INTO playlist_entry (
                        id, playlist_id, track_id, role, position,
                        title_override, subtitle, brief,
                        join_mode, join_out_seconds, join_in_seconds, join_beat_snap
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        entry.id.uuidString,
                        playlist.id.uuidString,
                        entry.trackID.uuidString,
                        entry.role.rawValue,
                        entry.position,
                        entry.titleOverride,
                        entry.subtitle,
                        entry.brief,
                        entry.join.mode.rawValue,
                        entry.join.outSeconds,
                        entry.join.inSeconds,
                        entry.join.beatSnap
                    ]
                )
            }

            for cue in snapshot.cues {
                try db.execute(
                    sql: """
                    INSERT INTO playlist_cue (
                        id, playlist_id, entry_id, start_seconds, end_seconds, text, tag
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        cue.id.uuidString,
                        playlist.id.uuidString,
                        cue.entryID.uuidString,
                        cue.startSeconds,
                        cue.endSeconds,
                        cue.text,
                        cue.tag?.rawValue
                    ]
                )
            }

            for edit in snapshot.edits {
                try db.execute(
                    sql: """
                    INSERT INTO playlist_edit (
                        id, playlist_id, entry_id, kind, start_seconds, end_seconds, gain_db
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        edit.id.uuidString,
                        playlist.id.uuidString,
                        edit.entryID.uuidString,
                        edit.kind.rawValue,
                        edit.startSeconds,
                        edit.endSeconds,
                        edit.gainDB
                    ]
                )
            }

            for (trackID, segments) in snapshot.segmentsByTrack {
                let trackDuration = try LibraryRepository.trackDuration(in: db, trackID: trackID)
                try LibraryRepository.replaceSegments(
                    in: db,
                    trackID: trackID,
                    segments: segments,
                    trackDuration: trackDuration
                )
            }
        }
    }

    // MARK: - Row decoding

    private static func playlistRow(in db: Database, id: UUID) throws -> Row? {
        try Row.fetchOne(
            db,
            sql: "SELECT * FROM playlist WHERE id = ?",
            arguments: [id.uuidString]
        )
    }

    private static func playlist(from row: Row) -> Playlist? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        let createdAt: Double = row["created_at"]
        let updatedAt: Double = row["updated_at"]
        return Playlist(
            id: id,
            name: row["name"],
            autoNormalize: row["auto_normalize"],
            createdAt: Date(timeIntervalSince1970: createdAt),
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    private static func entry(from row: Row) -> PlaylistEntry? {
        guard let id = UUID(uuidString: row["id"]),
              let playlistID = UUID(uuidString: row["playlist_id"]),
              let trackID = UUID(uuidString: row["track_id"]),
              let roleRaw: String = row["role"],
              let role = PlaylistEntryRole(rawValue: roleRaw),
              let joinModeRaw: String = row["join_mode"],
              let joinMode = JoinMode(rawValue: joinModeRaw) else { return nil }
        let titleOverride: String? = row["title_override"]
        return PlaylistEntry(
            id: id,
            playlistID: playlistID,
            trackID: trackID,
            role: role,
            position: row["position"],
            titleOverride: titleOverride,
            subtitle: row["subtitle"],
            brief: row["brief"],
            join: Join(
                mode: joinMode,
                outSeconds: row["join_out_seconds"],
                inSeconds: row["join_in_seconds"],
                beatSnap: row["join_beat_snap"]
            )
        )
    }

    private static func cue(from row: Row) -> PlaylistCue? {
        guard let id = UUID(uuidString: row["id"]),
              let playlistID = UUID(uuidString: row["playlist_id"]),
              let entryID = UUID(uuidString: row["entry_id"]) else { return nil }
        let endSeconds: Double? = row["end_seconds"]
        let tagRaw: String? = row["tag"]
        return PlaylistCue(
            id: id,
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: row["start_seconds"],
            endSeconds: endSeconds,
            text: row["text"],
            tag: tagRaw.flatMap { AnnotationTag(rawValue: $0) }
        )
    }

    private static func edit(from row: Row) -> PlaylistEdit? {
        guard let id = UUID(uuidString: row["id"]),
              let playlistID = UUID(uuidString: row["playlist_id"]),
              let entryID = UUID(uuidString: row["entry_id"]),
              let kindRaw: String = row["kind"],
              let kind = PlaylistEditKind(rawValue: kindRaw) else { return nil }
        let endSeconds: Double? = row["end_seconds"]
        return PlaylistEdit(
            id: id,
            playlistID: playlistID,
            entryID: entryID,
            kind: kind,
            startSeconds: row["start_seconds"],
            endSeconds: endSeconds,
            gainDB: row["gain_db"]
        )
    }
}
