import Foundation
import GRDB

enum BuildRepositoryError: Error, Equatable {
    case playlistNotFound(UUID)
    case playlistItemNotFound(UUID)
    case trackNotFound(UUID)
    case undoSnapshotUnreadable(Int64)
}

/// Build-mode persistence: playlist/cut mutations plus durable undo.
///
/// Every mutation runs in one transaction that (1) snapshots the playlist's
/// items, notes and referenced cuts **before**, (2) applies the change, (3)
/// snapshots **after**, and (4) appends an `edit_event` row carrying both
/// snapshots. `edit_event` stays append-only; undo appends an `undo` marker that
/// names the event it consumed, so ⌘Z walks the history backwards without
/// ever deleting rows.
///
/// Snapshots use the raw column shape (`PlaylistItemRecord`, `CutRecord`) so a
/// restore is a literal row rewrite, not a lossy re-derivation of domain
/// values. Cuts are snapshot only when a playlist item references them; an
/// undo drops a fork that the restore left unreferenced.
struct BuildRepository {
    let store: LibraryStore
    let libraryRoot: URL

    // MARK: - Read: library

    func loadTracks() throws -> [Track] {
        try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM track ORDER BY artist, title")
                .compactMap { track(from: $0) }
        }
    }

    func loadTrack(id: UUID) throws -> Track? {
        try store.dbWriter.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM track WHERE id = ?", arguments: [id.uuidString])
                .flatMap { track(from: $0) }
        }
    }

    /// Latest analysis row per content hash (highest `analyzed_at`), keyed the
    /// same way the scheduler keys `analyses`.
    func loadLatestAnalyses() throws -> [String: AudioAnalysis] {
        try store.dbWriter.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM audio_analysis ORDER BY analyzed_at DESC"
            )
            var result: [String: AudioAnalysis] = [:]
            for row in rows {
                let hash: String = row["content_sha256"]
                if result[hash] == nil { result[hash] = analysis(from: row) }
            }
            return result
        }
    }

    // MARK: - Read: playlists

    func loadPlaylists() throws -> [Playlist] {
        try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM playlist ORDER BY updated_at DESC")
                .compactMap { playlist(from: $0) }
        }
    }

    func loadPlaylist(id: UUID) throws -> Playlist? {
        try store.dbWriter.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM playlist WHERE id = ?", arguments: [id.uuidString])
                .flatMap { playlist(from: $0) }
        }
    }

    func loadItems(playlistID: UUID) throws -> [PlaylistItem] {
        try store.dbWriter.read { db in
            try itemRows(db, playlistID: playlistID).compactMap { item(from: $0) }
        }
    }

    func loadEntries(playlistID: UUID) throws -> [PlaylistEntry] {
        let items = try loadItems(playlistID: playlistID)
        let trackIDs = Set(items.compactMap { item -> UUID? in
            if case let .track(trackID, _, _) = item.kind { return trackID }
            return nil
        })
        var tracks: [UUID: Track] = [:]
        for id in trackIDs {
            if let track = try loadTrack(id: id) { tracks[id] = track }
        }
        return items.map { item -> PlaylistEntry in
            if case let .track(trackID, _, _) = item.kind {
                return PlaylistEntry(item: item, track: tracks[trackID])
            }
            return PlaylistEntry(item: item, track: nil)
        }
    }

    func loadCut(id: UUID) throws -> Cut? {
        try store.dbWriter.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM cut WHERE id = ?", arguments: [id.uuidString])
                .flatMap { cut(from: $0) }
        }
    }

    // MARK: - Read: song cue sheets

    func loadSongDetails(playlistID: UUID) throws -> [UUID: SongDetail] {
        try store.dbWriter.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM song_detail WHERE playlist_id = ?",
                arguments: [playlistID.uuidString]
            )
            var result: [UUID: SongDetail] = [:]
            for row in rows {
                let idString: String = row["playlist_item_id"]
                guard let itemID = UUID(uuidString: idString) else { continue }
                let titleOverride: String? = row["title_override"]
                let subtitle: String = row["subtitle"]
                let brief: String = row["brief"]
                result[itemID] = SongDetail(
                    playlistItemID: itemID,
                    titleOverride: titleOverride,
                    subtitle: subtitle,
                    brief: brief
                )
            }
            return result
        }
    }

    func loadSongSections(playlistID: UUID) throws -> [UUID: [SongSection]] {
        try store.dbWriter.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT s.*, t.duration_frames AS track_duration_frames,
                       t.sample_rate AS track_sample_rate
                FROM song_section s
                JOIN playlist_item pi ON pi.id = s.playlist_item_id
                JOIN track t ON t.id = pi.track_id
                WHERE s.playlist_id = ?
                """,
                arguments: [playlistID.uuidString]
            )
            var grouped: [UUID: [SongSection]] = [:]
            var durations: [UUID: Double] = [:]
            for row in rows {
                let itemIDString: String = row["playlist_item_id"]
                let sectionIDString: String = row["id"]
                guard let itemID = UUID(uuidString: itemIDString),
                      let sectionID = UUID(uuidString: sectionIDString) else { continue }
                let start: Double = row["start_seconds"]
                let end: Double? = row["end_seconds"]
                let tagRaw: String = row["tag"]
                let note: String = row["note"]
                grouped[itemID, default: []].append(
                    SongSection(
                        id: sectionID,
                        playlistItemID: itemID,
                        startSeconds: start,
                        endSeconds: end,
                        tag: CueTag(rawValue: tagRaw) ?? .none,
                        note: note
                    )
                )
                if durations[itemID] == nil {
                    let frames: Int64 = row["track_duration_frames"]
                    let sampleRate: Double = row["track_sample_rate"]
                    durations[itemID] = sampleRate > 0 ? Double(frames) / sampleRate : 0
                }
            }
            var result: [UUID: [SongSection]] = [:]
            for (itemID, rawSections) in grouped {
                let duration = durations[itemID] ?? 0
                guard duration > 0 else { continue }
                let normalized = SongCueSheet.normalized(rawSections, trackDuration: duration)
                if !normalized.isEmpty { result[itemID] = normalized }
            }
            return result
        }
    }

    /// Beat grid for the latest analyzer version that produced beats for this
    /// content hash. `audio_analysis.analyzed_at` (then insert order) picks the
    /// version, so a reanalysis under a new analyzer version wins while the old
    /// version's rows may remain in the table untouched.
    func loadLatestBeats(contentSHA256: String) throws -> [Beat] {
        try store.dbWriter.read { db in
            let version: String? = try String.fetchOne(
                db,
                sql: """
                SELECT b.analyzer_version
                FROM beat b
                LEFT JOIN audio_analysis a
                  ON a.content_sha256 = b.content_sha256
                 AND a.analyzer_version = b.analyzer_version
                WHERE b.content_sha256 = ?
                GROUP BY b.analyzer_version
                ORDER BY COALESCE(a.analyzed_at, -1) DESC, MAX(b.rowid) DESC
                LIMIT 1
                """,
                arguments: [contentSHA256]
            )
            guard let version else { return [] }
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT time_seconds, is_downbeat FROM beat
                WHERE content_sha256 = ? AND analyzer_version = ?
                ORDER BY time_seconds
                """,
                arguments: [contentSHA256, version]
            )
            return rows.map { row in
                let time: Double = row["time_seconds"]
                let downbeat: Int64 = row["is_downbeat"]
                return Beat(timeSeconds: time, isDownbeat: downbeat != 0)
            }
        }
    }

    // MARK: - Write: seeds (import owns tracks; these seed tests / new playlists)

    func insertTrack(_ track: Track) throws {
        try store.dbWriter.write { db in
            let relPath: String?
            let modeRaw: String
            let sourcePath: String
            switch track.storageMode {
            case let .managedCopy(url):
                modeRaw = "copy"
                relPath = relativePath(for: url)
                sourcePath = track.sourcePath.path
            case let .reference(url):
                modeRaw = "reference"
                relPath = nil
                sourcePath = url.path
            }
            try db.execute(
                sql: """
                INSERT INTO track (
                    id, content_sha256, title, artist, album, year, genre,
                    duration_frames, sample_rate, channel_count, storage_mode,
                    source_path, file_rel_path, status, missing_since, imported_at,
                    bpm_tag
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    track.id.uuidString, track.contentSHA256, track.title, track.artist,
                    track.album, track.year, track.genre, track.durationFrames,
                    track.sampleRate, track.channelCount, modeRaw, sourcePath,
                    relPath, track.status.rawValue,
                    track.missingSince.map { Int64($0.timeIntervalSince1970) },
                    Int64(track.importedAt.timeIntervalSince1970),
                    track.bpmTag
                ]
            )
        }
    }

    func insertPlaylist(_ playlist: Playlist) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO playlist (id, kind, name, notes, template_id, version, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    playlist.id.uuidString, playlist.kind.rawValue, playlist.name,
                    playlist.notes, playlist.templateID?.uuidString, playlist.version,
                    Int64(playlist.createdAt.timeIntervalSince1970),
                    Int64(playlist.updatedAt.timeIntervalSince1970)
                ]
            )
        }
    }

    func insertCut(_ cut: Cut, trackID: UUID) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try store.dbWriter.write { db in
            try insertCutRecord(
                CutRecord(
                    id: cut.id.uuidString,
                    trackID: trackID.uuidString,
                    inFrame: cut.inFrame,
                    outFrame: cut.outFrame,
                    fadeInSeconds: cut.fadeInSeconds,
                    fadeOutSeconds: cut.fadeOutSeconds,
                    derivedFromCutID: nil,
                    version: 1,
                    createdAt: now,
                    updatedAt: now
                ),
                db: db,
                orIgnore: false
            )
        }
    }

    // MARK: - Write: mutations (each persists + appends an undo event)

    func addTrack(
        playlistID: UUID,
        trackID: UUID,
        cutID: UUID? = nil,
        transitionOutSeconds: Double? = nil,
        at index: Int?
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try mutate(playlistID: playlistID, op: "add_track") { db in
            var records = try itemRecords(db, playlistID: playlistID)
            let record = PlaylistItemRecord(
                id: UUID().uuidString,
                playlistID: playlistID.uuidString,
                position: records.count,
                kind: "track",
                trackID: trackID.uuidString,
                cutID: cutID?.uuidString,
                transitionOutSeconds: transitionOutSeconds,
                segmentName: nil,
                segmentDurationSeconds: nil,
                segmentChildIDs: nil,
                createdAt: now
            )
            if let index {
                records.insert(record, at: min(max(index, 0), records.count))
            } else {
                records.append(record)
            }
            try writeItems(db: db, playlistID: playlistID, records: records)
        }
    }

    func addSegment(
        playlistID: UUID,
        name: String,
        durationSeconds: Double,
        at index: Int?
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try mutate(playlistID: playlistID, op: "add_segment") { db in
            var records = try itemRecords(db, playlistID: playlistID)
            let record = PlaylistItemRecord(
                id: UUID().uuidString,
                playlistID: playlistID.uuidString,
                position: records.count,
                kind: "segment",
                trackID: nil,
                cutID: nil,
                transitionOutSeconds: nil,
                segmentName: name,
                segmentDurationSeconds: max(durationSeconds, 0),
                segmentChildIDs: encodeChildIDs([]),
                createdAt: now
            )
            if let index {
                records.insert(record, at: min(max(index, 0), records.count))
            } else {
                records.append(record)
            }
            try writeItems(db: db, playlistID: playlistID, records: records)
        }
    }

    func addTrackToSegment(
        playlistID: UUID,
        segmentID: UUID,
        trackID: UUID
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try mutate(playlistID: playlistID, op: "add_track_to_segment") { db in
            var records = try itemRecords(db, playlistID: playlistID)
            guard let segmentIndex = records.firstIndex(where: {
                $0.id == segmentID.uuidString && $0.kind == "segment"
            }) else {
                throw BuildRepositoryError.playlistItemNotFound(segmentID)
            }
            let child = PlaylistItemRecord(
                id: UUID().uuidString,
                playlistID: playlistID.uuidString,
                position: records.count,
                kind: "track",
                trackID: trackID.uuidString,
                cutID: nil,
                transitionOutSeconds: nil,
                segmentName: nil,
                segmentDurationSeconds: nil,
                segmentChildIDs: nil,
                createdAt: now
            )
            records.append(child)
            var children = decodeChildIDs(records[segmentIndex].segmentChildIDs)
            children.append(UUID(uuidString: child.id) ?? UUID())
            records[segmentIndex].segmentChildIDs = encodeChildIDs(children)
            try writeItems(db: db, playlistID: playlistID, records: records)
        }
    }

    func resizeSegment(playlistID: UUID, segmentID: UUID, durationSeconds: Double) throws {
        try mutate(playlistID: playlistID, op: "resize_segment") { db in
            var records = try itemRecords(db, playlistID: playlistID)
            guard let index = records.firstIndex(where: {
                $0.id == segmentID.uuidString && $0.kind == "segment"
            }) else {
                throw BuildRepositoryError.playlistItemNotFound(segmentID)
            }
            records[index].segmentDurationSeconds = max(durationSeconds, 0)
            try writeItems(db: db, playlistID: playlistID, records: records)
        }
    }

    func removeItem(playlistID: UUID, itemID: UUID) throws {
        try mutate(playlistID: playlistID, op: "remove_item") { db in
            var records = try itemRecords(db, playlistID: playlistID)
            guard let index = records.firstIndex(where: { $0.id == itemID.uuidString }) else {
                throw BuildRepositoryError.playlistItemNotFound(itemID)
            }
            var removing = Set([itemID.uuidString])
            // Removing a segment removes the children it contained.
            if records[index].kind == "segment" {
                removing.formUnion(decodeChildIDs(records[index].segmentChildIDs).map(\.uuidString))
            }
            records.removeAll { removing.contains($0.id) }
            try writeItems(db: db, playlistID: playlistID, records: records)
        }
    }

    func moveItem(playlistID: UUID, itemID: UUID, to index: Int) throws {
        try mutate(playlistID: playlistID, op: "move_item") { db in
            var records = try itemRecords(db, playlistID: playlistID)
            guard let current = records.firstIndex(where: { $0.id == itemID.uuidString }) else {
                throw BuildRepositoryError.playlistItemNotFound(itemID)
            }
            let record = records.remove(at: current)
            records.insert(record, at: min(max(index, 0), records.count))
            try writeItems(db: db, playlistID: playlistID, records: records)
        }
    }

    func updateNotes(playlistID: UUID, notes: String) throws {
        try mutate(playlistID: playlistID, op: "update_notes") { db in
            try db.execute(
                sql: "UPDATE playlist SET notes = ? WHERE id = ?",
                arguments: [notes, playlistID.uuidString]
            )
        }
    }

    func updateSongDetail(
        playlistID: UUID,
        itemID: UUID,
        titleOverride: String?,
        subtitle: String,
        brief: String
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        let trimmedTitle = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalTitle = trimmedTitle.flatMap { $0.isEmpty ? nil : $0 }
        try mutate(playlistID: playlistID, op: "update_song_detail") { db in
            _ = try trackItemDuration(db, playlistID: playlistID, itemID: itemID)
            try db.execute(
                sql: """
                INSERT INTO song_detail (
                    playlist_item_id, playlist_id, title_override, subtitle,
                    brief, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(playlist_item_id) DO UPDATE SET
                    playlist_id = excluded.playlist_id,
                    title_override = excluded.title_override,
                    subtitle = excluded.subtitle,
                    brief = excluded.brief,
                    updated_at = excluded.updated_at
                """,
                arguments: [
                    itemID.uuidString, playlistID.uuidString, canonicalTitle,
                    subtitle, brief, now
                ]
            )
        }
    }

    @discardableResult
    func addSongSection(
        playlistID: UUID,
        itemID: UUID,
        startSeconds: Double,
        endSeconds: Double?,
        tag: CueTag,
        note: String
    ) throws -> SongSection {
        var created: SongSection?
        try mutate(playlistID: playlistID, op: "add_song_section") { db in
            let duration = try trackItemDuration(db, playlistID: playlistID, itemID: itemID)
            let existingRecords = try songSectionRecords(
                db, playlistID: playlistID, itemID: itemID
            )
            let existing = existingRecords.compactMap { songSection(from: $0) }
            let candidate = SongSection(
                id: UUID(),
                playlistItemID: itemID,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                tag: tag,
                note: note
            )
            let normalized = try SongCueSheet.inserting(
                candidate, into: existing, trackDuration: duration
            )
            guard let newSection = normalized.first(where: { $0.id == candidate.id }) else {
                throw SongCueError.invalidRange
            }
            try replaceSongSections(
                db, playlistID: playlistID, itemID: itemID,
                sections: normalized, existingRecords: existingRecords
            )
            created = newSection
        }
        guard let created else { throw SongCueError.invalidRange }
        return created
    }

    func updateSongSection(
        playlistID: UUID,
        itemID: UUID,
        sectionID: UUID,
        startSeconds: Double,
        endSeconds: Double?,
        tag: CueTag,
        note: String
    ) throws {
        try mutate(playlistID: playlistID, op: "update_song_section") { db in
            let duration = try trackItemDuration(db, playlistID: playlistID, itemID: itemID)
            let existingRecords = try songSectionRecords(
                db, playlistID: playlistID, itemID: itemID
            )
            let existing = existingRecords.compactMap { songSection(from: $0) }
            guard existing.contains(where: { $0.id == sectionID }) else {
                throw BuildRepositoryError.playlistItemNotFound(sectionID)
            }
            let remaining = existing.filter { $0.id != sectionID }
            let candidate = SongSection(
                id: sectionID,
                playlistItemID: itemID,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                tag: tag,
                note: note
            )
            let normalized = try SongCueSheet.inserting(
                candidate, into: remaining, trackDuration: duration
            )
            try replaceSongSections(
                db, playlistID: playlistID, itemID: itemID,
                sections: normalized, existingRecords: existingRecords
            )
        }
    }

    func deleteSongSection(
        playlistID: UUID,
        itemID: UUID,
        sectionID: UUID
    ) throws {
        try mutate(playlistID: playlistID, op: "delete_song_section") { db in
            let duration = try trackItemDuration(db, playlistID: playlistID, itemID: itemID)
            let existingRecords = try songSectionRecords(
                db, playlistID: playlistID, itemID: itemID
            )
            let existing = existingRecords.compactMap { songSection(from: $0) }
            let remaining = existing.filter { $0.id != sectionID }
            let normalized = SongCueSheet.normalized(remaining, trackDuration: duration)
            try replaceSongSections(
                db, playlistID: playlistID, itemID: itemID,
                sections: normalized, existingRecords: existingRecords
            )
        }
    }

    /// Fork-on-edit: `edited` is a geometry payload (its identity is ignored);
    /// a fresh cut row is written with `derived_from_cut_id = original.id` and
    /// only this playlist item is repointed. Other playlists sharing `original`
    /// are untouched.
    @discardableResult
    func editCut(
        playlistID: UUID,
        itemID: UUID,
        original: Cut,
        edited: Cut,
        transitionOutSeconds: Double?
    ) throws -> Cut {
        let fork = CutGeometry.forkCutForEdit(edited)
        let now = Int64(Date().timeIntervalSince1970)
        try mutate(playlistID: playlistID, op: "edit_cut") { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT track_id FROM playlist_item WHERE id = ? AND playlist_id = ?",
                arguments: [itemID.uuidString, playlistID.uuidString]
            ) else {
                throw BuildRepositoryError.playlistItemNotFound(itemID)
            }
            guard let trackIDString: String = row["track_id"],
                  let trackID = UUID(uuidString: trackIDString) else {
                throw BuildRepositoryError.trackNotFound(itemID)
            }
            let originalExists = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM cut WHERE id = ?)",
                arguments: [original.id.uuidString]
            ) ?? false
            try insertCutRecord(
                CutRecord(
                    id: fork.id.uuidString,
                    trackID: trackID.uuidString,
                    inFrame: fork.inFrame,
                    outFrame: fork.outFrame,
                    fadeInSeconds: fork.fadeInSeconds,
                    fadeOutSeconds: fork.fadeOutSeconds,
                    derivedFromCutID: originalExists ? original.id.uuidString : nil,
                    version: 1,
                    createdAt: now,
                    updatedAt: now
                ),
                db: db,
                orIgnore: false
            )
            try db.execute(
                sql: "UPDATE playlist_item SET cut_id = ?, transition_out_seconds = ? WHERE id = ? AND playlist_id = ?",
                arguments: [fork.id.uuidString, transitionOutSeconds, itemID.uuidString, playlistID.uuidString]
            )
        }
        return fork
    }

    // MARK: - Undo (append-only history)

    func undo(playlistID: UUID) throws -> Bool {
        try store.dbWriter.write { db -> Bool in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT seq, entity_type, before_json, after_json
                FROM edit_event WHERE entity_id = ? ORDER BY seq DESC
                """,
                arguments: [playlistID.uuidString]
            )
            var undone = Set<Int64>()
            for row in rows {
                let entityType: String = row["entity_type"]
                if entityType == "undo" {
                    if let json: String = row["before_json"],
                       let data = json.data(using: .utf8),
                       let marker = try? JSONDecoder().decode(UndoMarker.self, from: data) {
                        undone.insert(marker.undoneSeq)
                    }
                    continue
                }
                let seq: Int64 = row["seq"]
                if undone.contains(seq) { continue }

                guard let beforeJSON: String = row["before_json"],
                      let beforeData = beforeJSON.data(using: .utf8),
                      let target = try? JSONDecoder().decode(PlaylistStateSnapshot.self, from: beforeData),
                      let afterJSON: String = row["after_json"],
                      let afterData = afterJSON.data(using: .utf8),
                      let current = try? JSONDecoder().decode(PlaylistStateSnapshot.self, from: afterData) else {
                    throw BuildRepositoryError.undoSnapshotUnreadable(seq)
                }

                try restore(target: target, current: current, playlistID: playlistID, db: db)

                let marker = UndoMarker(undoneSeq: seq)
                let markerJSON = String(data: try JSONEncoder().encode(marker), encoding: .utf8)
                try db.execute(
                    sql: """
                    INSERT INTO edit_event (entity_type, entity_id, op, before_json, after_json, at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        "undo", playlistID.uuidString, "undo", markerJSON, nil,
                        Int64(Date().timeIntervalSince1970)
                    ]
                )
                try db.execute(
                    sql: "UPDATE playlist SET updated_at = ? WHERE id = ?",
                    arguments: [Int64(Date().timeIntervalSince1970), playlistID.uuidString]
                )
                return true
            }
            return false
        }
    }

    /// Whether the next undo for `playlistID` restores a snapshot without
    /// `itemID` (i.e. undoing would remove that item from the playlist).
    func undoWouldRemoveItem(playlistID: UUID, itemID: UUID) throws -> Bool {
        try store.dbWriter.read { db -> Bool in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT seq, entity_type, before_json
                FROM edit_event WHERE entity_id = ? ORDER BY seq DESC
                """,
                arguments: [playlistID.uuidString]
            )
            var undone = Set<Int64>()
            for row in rows {
                let entityType: String = row["entity_type"]
                if entityType == "undo" {
                    if let json: String = row["before_json"],
                       let data = json.data(using: .utf8),
                       let marker = try? JSONDecoder().decode(UndoMarker.self, from: data) {
                        undone.insert(marker.undoneSeq)
                    }
                    continue
                }
                let seq: Int64 = row["seq"]
                if undone.contains(seq) { continue }
                guard let beforeJSON: String = row["before_json"],
                      let beforeData = beforeJSON.data(using: .utf8),
                      let target = try? JSONDecoder().decode(PlaylistStateSnapshot.self, from: beforeData) else {
                    throw BuildRepositoryError.undoSnapshotUnreadable(seq)
                }
                return !target.items.contains { $0.id == itemID.uuidString }
            }
            return false
        }
    }

    // MARK: - Mutation plumbing

    private func mutate(
        playlistID: UUID,
        op: String,
        _ body: (Database) throws -> Void
    ) throws {
        try store.dbWriter.write { db in
            let before = try snapshot(db, playlistID: playlistID)
            try body(db)
            let after = try snapshot(db, playlistID: playlistID)

            let beforeJSON = String(data: try JSONEncoder().encode(before), encoding: .utf8)
            let afterJSON = String(data: try JSONEncoder().encode(after), encoding: .utf8)
            try db.execute(
                sql: """
                INSERT INTO edit_event (entity_type, entity_id, op, before_json, after_json, at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    op, playlistID.uuidString, op, beforeJSON, afterJSON,
                    Int64(Date().timeIntervalSince1970)
                ]
            )
            try db.execute(
                sql: "UPDATE playlist SET updated_at = ? WHERE id = ?",
                arguments: [Int64(Date().timeIntervalSince1970), playlistID.uuidString]
            )
        }
    }

    private func snapshot(_ db: Database, playlistID: UUID) throws -> PlaylistStateSnapshot {
        guard let playlistRow = try Row.fetchOne(
            db,
            sql: "SELECT notes FROM playlist WHERE id = ?",
            arguments: [playlistID.uuidString]
        ) else {
            throw BuildRepositoryError.playlistNotFound(playlistID)
        }
        let notes: String = playlistRow["notes"]
        let records = try itemRecords(db, playlistID: playlistID)
        let cutIDs = Set(records.compactMap(\.cutID))
        var cuts: [CutRecord] = []
        for cutID in cutIDs {
            if let row = try Row.fetchOne(db, sql: "SELECT * FROM cut WHERE id = ?", arguments: [cutID]) {
                cuts.append(cutRecord(from: row))
            }
        }
        return PlaylistStateSnapshot(
            notes: notes,
            items: records,
            cuts: cuts,
            songDetails: try songDetailRecords(db, playlistID: playlistID),
            songSections: try songSectionRecords(db, playlistID: playlistID)
        )
    }

    private func restore(
        target: PlaylistStateSnapshot,
        current: PlaylistStateSnapshot,
        playlistID: UUID,
        db: Database
    ) throws {
        try db.execute(
            sql: "DELETE FROM playlist_item WHERE playlist_id = ?",
            arguments: [playlistID.uuidString]
        )
        try db.execute(
            sql: "DELETE FROM song_detail WHERE playlist_id = ?",
            arguments: [playlistID.uuidString]
        )
        try db.execute(
            sql: "DELETE FROM song_section WHERE playlist_id = ?",
            arguments: [playlistID.uuidString]
        )
        for cut in target.cuts {
            try insertCutRecord(cut, db: db, orIgnore: true)
        }
        try writeItems(db: db, playlistID: playlistID, records: target.items)
        for detail in target.songDetails {
            try insertSongDetailRecord(detail, db: db)
        }
        for section in target.songSections {
            try insertSongSectionRecord(section, db: db)
        }
        try db.execute(
            sql: "UPDATE playlist SET notes = ?, updated_at = ? WHERE id = ?",
            arguments: [target.notes, Int64(Date().timeIntervalSince1970), playlistID.uuidString]
        )

        let targetCutIDs = Set(target.cuts.map(\.id))
        var candidates = Set(
            current.cuts.map(\.id).filter { !targetCutIDs.contains($0) }
        )
        var progressed = true
        while progressed {
            progressed = false
            for id in candidates.sorted() {
                let itemReferences = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM playlist_item WHERE cut_id = ?",
                    arguments: [id]
                ) ?? 0
                guard itemReferences == 0 else { continue }
                let derivedReferences = try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM cut WHERE derived_from_cut_id = ?",
                    arguments: [id]
                ) ?? 0
                guard derivedReferences == 0 else { continue }
                try db.execute(sql: "DELETE FROM cut WHERE id = ?", arguments: [id])
                candidates.remove(id)
                progressed = true
            }
        }
    }

    private func itemRows(_ db: Database, playlistID: UUID) throws -> [Row] {
        try Row.fetchAll(
            db,
            sql: "SELECT * FROM playlist_item WHERE playlist_id = ? ORDER BY position",
            arguments: [playlistID.uuidString]
        )
    }

    private func itemRecords(_ db: Database, playlistID: UUID) throws -> [PlaylistItemRecord] {
        try itemRows(db, playlistID: playlistID).map { itemRecord(from: $0) }
    }

    private func writeItems(
        db: Database,
        playlistID: UUID,
        records: [PlaylistItemRecord]
    ) throws {
        let existingIDs = Set(
            try String.fetchAll(
                db,
                sql: "SELECT id FROM playlist_item WHERE playlist_id = ?",
                arguments: [playlistID.uuidString]
            )
        )
        let targetIDs = Set(records.map(\.id))
        for removedID in existingIDs.subtracting(targetIDs) {
            try db.execute(
                sql: "DELETE FROM playlist_item WHERE playlist_id = ? AND id = ?",
                arguments: [playlistID.uuidString, removedID]
            )
        }
        let remainingIDs = existingIDs.intersection(targetIDs)
        if !remainingIDs.isEmpty {
            try db.execute(
                sql: "UPDATE playlist_item SET position = -position - 1 WHERE playlist_id = ?",
                arguments: [playlistID.uuidString]
            )
        }
        for (index, record) in records.enumerated() {
            var positioned = record
            positioned.position = index
            if remainingIDs.contains(record.id) {
                try updateItemRecord(positioned, db: db)
            } else {
                try insertItemRecord(positioned, db: db)
            }
        }
    }

    private func updateItemRecord(_ record: PlaylistItemRecord, db: Database) throws {
        try db.execute(
            sql: """
            UPDATE playlist_item SET
                position = ?, kind = ?, track_id = ?, cut_id = ?,
                transition_out_seconds = ?, segment_name = ?,
                segment_duration_seconds = ?, segment_child_ids = ?,
                created_at = ?
            WHERE id = ? AND playlist_id = ?
            """,
            arguments: [
                record.position, record.kind, record.trackID, record.cutID,
                record.transitionOutSeconds, record.segmentName,
                record.segmentDurationSeconds, record.segmentChildIDs,
                record.createdAt, record.id, record.playlistID
            ]
        )
    }

    private func insertItemRecord(_ record: PlaylistItemRecord, db: Database) throws {
        try db.execute(
            sql: """
            INSERT INTO playlist_item (
                id, playlist_id, position, kind, track_id, cut_id,
                transition_out_seconds, segment_name, segment_duration_seconds,
                segment_child_ids, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                record.id, record.playlistID, record.position, record.kind,
                record.trackID, record.cutID, record.transitionOutSeconds,
                record.segmentName, record.segmentDurationSeconds,
                record.segmentChildIDs, record.createdAt
            ]
        )
    }

    private func insertCutRecord(_ record: CutRecord, db: Database, orIgnore: Bool) throws {
        let verb = orIgnore ? "INSERT OR IGNORE" : "INSERT"
        try db.execute(
            sql: """
            \(verb) INTO cut (
                id, track_id, in_frame, out_frame, fade_in_seconds,
                fade_out_seconds, derived_from_cut_id, version, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                record.id, record.trackID, record.inFrame, record.outFrame,
                record.fadeInSeconds, record.fadeOutSeconds, record.derivedFromCutID,
                record.version, record.createdAt, record.updatedAt
            ]
        )
    }

    // MARK: - Song cue persistence helpers

    private func trackItemDuration(
        _ db: Database,
        playlistID: UUID,
        itemID: UUID
    ) throws -> Double {
        guard let row = try Row.fetchOne(
            db,
            sql: """
            SELECT t.duration_frames AS duration_frames, t.sample_rate AS sample_rate
            FROM playlist_item pi
            JOIN track t ON t.id = pi.track_id
            WHERE pi.id = ? AND pi.playlist_id = ? AND pi.kind = 'track'
            """,
            arguments: [itemID.uuidString, playlistID.uuidString]
        ) else {
            throw BuildRepositoryError.playlistItemNotFound(itemID)
        }
        let frames: Int64 = row["duration_frames"]
        let sampleRate: Double = row["sample_rate"]
        return sampleRate > 0 ? Double(frames) / sampleRate : 0
    }

    private func songDetailRecords(
        _ db: Database,
        playlistID: UUID
    ) throws -> [SongDetailRecord] {
        try Row.fetchAll(
            db,
            sql: "SELECT * FROM song_detail WHERE playlist_id = ?",
            arguments: [playlistID.uuidString]
        ).map { songDetailRecord(from: $0) }
    }

    private func songSectionRecords(
        _ db: Database,
        playlistID: UUID
    ) throws -> [SongSectionRecord] {
        try Row.fetchAll(
            db,
            sql: "SELECT * FROM song_section WHERE playlist_id = ? ORDER BY start_seconds, id",
            arguments: [playlistID.uuidString]
        ).map { songSectionRecord(from: $0) }
    }

    private func songSectionRecords(
        _ db: Database,
        playlistID: UUID,
        itemID: UUID
    ) throws -> [SongSectionRecord] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT * FROM song_section
            WHERE playlist_id = ? AND playlist_item_id = ?
            ORDER BY start_seconds, id
            """,
            arguments: [playlistID.uuidString, itemID.uuidString]
        ).map { songSectionRecord(from: $0) }
    }

    private func songSection(from record: SongSectionRecord) -> SongSection? {
        guard let id = UUID(uuidString: record.id),
              let itemID = UUID(uuidString: record.playlistItemID) else { return nil }
        return SongSection(
            id: id,
            playlistItemID: itemID,
            startSeconds: record.startSeconds,
            endSeconds: record.endSeconds,
            tag: CueTag(rawValue: record.tag) ?? .none,
            note: record.note
        )
    }

    private func replaceSongSections(
        _ db: Database,
        playlistID: UUID,
        itemID: UUID,
        sections: [SongSection],
        existingRecords: [SongSectionRecord]
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        var createdAtByID: [String: Int64] = [:]
        for record in existingRecords {
            createdAtByID[record.id] = record.createdAt
        }
        try db.execute(
            sql: "DELETE FROM song_section WHERE playlist_item_id = ?",
            arguments: [itemID.uuidString]
        )
        for section in sections {
            let idString = section.id.uuidString
            let createdAt = createdAtByID[idString] ?? now
            let record = SongSectionRecord(
                id: idString,
                playlistItemID: itemID.uuidString,
                playlistID: playlistID.uuidString,
                startSeconds: section.startSeconds,
                endSeconds: section.endSeconds,
                tag: section.tag.rawValue,
                note: section.note,
                createdAt: createdAt,
                updatedAt: now
            )
            try insertSongSectionRecord(record, db: db)
        }
    }

    private func insertSongDetailRecord(_ record: SongDetailRecord, db: Database) throws {
        try db.execute(
            sql: """
            INSERT INTO song_detail (
                playlist_item_id, playlist_id, title_override, subtitle, brief,
                updated_at
            ) VALUES (?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                record.playlistItemID, record.playlistID, record.titleOverride,
                record.subtitle, record.brief, record.updatedAt
            ]
        )
    }

    private func insertSongSectionRecord(_ record: SongSectionRecord, db: Database) throws {
        try db.execute(
            sql: """
            INSERT INTO song_section (
                id, playlist_item_id, playlist_id, start_seconds, end_seconds,
                tag, note, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                record.id, record.playlistItemID, record.playlistID,
                record.startSeconds, record.endSeconds, record.tag, record.note,
                record.createdAt, record.updatedAt
            ]
        )
    }

    // MARK: - Row decoding

    private func track(from row: Row) -> Track? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        let modeRaw: String = row["storage_mode"]
        let sourcePath: String = row["source_path"]
        let relPath: String? = row["file_rel_path"]

        let storageMode: StorageMode
        if modeRaw == "copy" {
            let absolute = relPath.map { libraryRoot.appendingPathComponent($0) }
                ?? URL(fileURLWithPath: sourcePath)
            storageMode = .managedCopy(absolute)
        } else {
            storageMode = .reference(URL(fileURLWithPath: sourcePath))
        }

        let statusRaw: String = row["status"]
        let missingSinceRaw: Int64? = row["missing_since"]
        let importedAtRaw: Int64 = row["imported_at"]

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
            bpmTag: row["bpm_tag"]
        )
    }

    private func analysis(from row: Row) -> AudioAnalysis {
        let stateRaw: String = row["bpm_state"]
        let bpmLockedRaw: Int64 = row["bpm_locked"]
        let octaveRaw: Int64 = row["octave_ambiguous"]
        let peakLimitedRaw: Int64 = row["peak_limited"]
        return AudioAnalysis(
            contentSHA256: row["content_sha256"],
            analyzerVersion: row["analyzer_version"],
            bpmTag: row["bpm_tag"],
            bpmDetected: row["bpm_detected"],
            bpmEffective: row["bpm_effective"],
            bpmState: bpmState(from: stateRaw),
            bpmLocked: bpmLockedRaw != 0,
            octaveAmbiguous: octaveRaw != 0,
            integratedLUFS: row["integrated_lufs"],
            truePeakDBTP: row["true_peak_dbtp"],
            appliedGainDB: row["applied_gain_db"],
            peakLimited: peakLimitedRaw != 0,
            loudnessShortfallLU: row["loudness_shortfall_lu"]
        )
    }

    private func bpmState(from raw: String) -> BPMState {
        switch raw {
        case "measured_high": return .measured(confidence: .high)
        case "measured_medium": return .measured(confidence: .medium)
        case "measured_low": return .measured(confidence: .low)
        case "no_bpm": return .noBPM
        default: return .unmeasured
        }
    }

    private func playlist(from row: Row) -> Playlist? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        let kindRaw: String = row["kind"]
        let templateRaw: String? = row["template_id"]
        let createdAtRaw: Int64 = row["created_at"]
        let updatedAtRaw: Int64 = row["updated_at"]
        return Playlist(
            id: id,
            kind: PlaylistKind(rawValue: kindRaw) ?? .class,
            name: row["name"],
            notes: row["notes"],
            templateID: templateRaw.flatMap(UUID.init(uuidString:)),
            version: row["version"],
            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAtRaw)),
            updatedAt: Date(timeIntervalSince1970: TimeInterval(updatedAtRaw))
        )
    }

    private func item(from row: Row) -> PlaylistItem? {
        guard let id = UUID(uuidString: row["id"]),
              let playlistID = UUID(uuidString: row["playlist_id"]) else { return nil }
        let kindRaw: String = row["kind"]
        let kind: PlaylistItem.Kind
        if kindRaw == "segment" {
            let nameRaw: String? = row["segment_name"]
            let durationRaw: Double? = row["segment_duration_seconds"]
            let childRaw: String? = row["segment_child_ids"]
            kind = .segment(
                id: id,
                name: nameRaw ?? "",
                durationSeconds: durationRaw ?? 0,
                childIDs: decodeChildIDs(childRaw)
            )
        } else {
            guard let trackIDString: String = row["track_id"],
                  let trackID = UUID(uuidString: trackIDString) else { return nil }
            let cutIDString: String? = row["cut_id"]
            let cutID = cutIDString.flatMap(UUID.init(uuidString:))
            let transition: Double? = row["transition_out_seconds"]
            kind = .track(trackID: trackID, cutID: cutID, transitionOutSeconds: transition)
        }
        return PlaylistItem(id: id, playlistID: playlistID, position: row["position"], kind: kind)
    }

    private func cut(from row: Row) -> Cut? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        return Cut(
            id: id,
            inFrame: row["in_frame"],
            outFrame: row["out_frame"],
            fadeInSeconds: row["fade_in_seconds"],
            fadeOutSeconds: row["fade_out_seconds"]
        )
    }

    private func itemRecord(from row: Row) -> PlaylistItemRecord {
        PlaylistItemRecord(
            id: row["id"],
            playlistID: row["playlist_id"],
            position: row["position"],
            kind: row["kind"],
            trackID: row["track_id"],
            cutID: row["cut_id"],
            transitionOutSeconds: row["transition_out_seconds"],
            segmentName: row["segment_name"],
            segmentDurationSeconds: row["segment_duration_seconds"],
            segmentChildIDs: row["segment_child_ids"],
            createdAt: row["created_at"]
        )
    }

    private func cutRecord(from row: Row) -> CutRecord {
        CutRecord(
            id: row["id"],
            trackID: row["track_id"],
            inFrame: row["in_frame"],
            outFrame: row["out_frame"],
            fadeInSeconds: row["fade_in_seconds"],
            fadeOutSeconds: row["fade_out_seconds"],
            derivedFromCutID: row["derived_from_cut_id"],
            version: row["version"],
            createdAt: row["created_at"],
            updatedAt: row["updated_at"]
        )
    }

    private func songDetailRecord(from row: Row) -> SongDetailRecord {
        let titleOverride: String? = row["title_override"]
        let subtitle: String = row["subtitle"]
        let brief: String = row["brief"]
        let updatedAt: Int64 = row["updated_at"]
        return SongDetailRecord(
            playlistItemID: row["playlist_item_id"],
            playlistID: row["playlist_id"],
            titleOverride: titleOverride,
            subtitle: subtitle,
            brief: brief,
            updatedAt: updatedAt
        )
    }

    private func songSectionRecord(from row: Row) -> SongSectionRecord {
        let endSeconds: Double? = row["end_seconds"]
        let note: String = row["note"]
        let createdAt: Int64 = row["created_at"]
        let updatedAt: Int64 = row["updated_at"]
        return SongSectionRecord(
            id: row["id"],
            playlistItemID: row["playlist_item_id"],
            playlistID: row["playlist_id"],
            startSeconds: row["start_seconds"],
            endSeconds: endSeconds,
            tag: row["tag"],
            note: note,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func relativePath(for url: URL) -> String? {
        let root = libraryRoot.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        return nil
    }

    private func encodeChildIDs(_ ids: [UUID]) -> String {
        let strings = ids.map(\.uuidString)
        guard let data = try? JSONEncoder().encode(strings),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private func decodeChildIDs(_ json: String?) -> [UUID] {
        guard let json,
              let data = json.data(using: .utf8),
              let strings = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return strings.compactMap(UUID.init(uuidString:))
    }
}

// MARK: - Snapshot records

private struct PlaylistStateSnapshot: Codable, Equatable {
    var notes: String
    var items: [PlaylistItemRecord]
    var cuts: [CutRecord]
    var songDetails: [SongDetailRecord]
    var songSections: [SongSectionRecord]

    init(
        notes: String,
        items: [PlaylistItemRecord],
        cuts: [CutRecord],
        songDetails: [SongDetailRecord] = [],
        songSections: [SongSectionRecord] = []
    ) {
        self.notes = notes
        self.items = items
        self.cuts = cuts
        self.songDetails = songDetails
        self.songSections = songSections
    }

    private enum CodingKeys: String, CodingKey {
        case notes, items, cuts, songDetails, songSections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        notes = try container.decode(String.self, forKey: .notes)
        items = try container.decode([PlaylistItemRecord].self, forKey: .items)
        cuts = try container.decode([CutRecord].self, forKey: .cuts)
        songDetails = try container.decodeIfPresent(
            [SongDetailRecord].self, forKey: .songDetails
        ) ?? []
        songSections = try container.decodeIfPresent(
            [SongSectionRecord].self, forKey: .songSections
        ) ?? []
    }
}

private struct PlaylistItemRecord: Codable, Equatable {
    var id: String
    var playlistID: String
    var position: Int
    var kind: String
    var trackID: String?
    var cutID: String?
    var transitionOutSeconds: Double?
    var segmentName: String?
    var segmentDurationSeconds: Double?
    var segmentChildIDs: String?
    var createdAt: Int64
}

private struct CutRecord: Codable, Equatable {
    var id: String
    var trackID: String
    var inFrame: Int64
    var outFrame: Int64
    var fadeInSeconds: Double
    var fadeOutSeconds: Double
    var derivedFromCutID: String?
    var version: Int
    var createdAt: Int64
    var updatedAt: Int64
}

private struct SongDetailRecord: Codable, Equatable {
    var playlistItemID: String
    var playlistID: String
    var titleOverride: String?
    var subtitle: String
    var brief: String
    var updatedAt: Int64
}

private struct SongSectionRecord: Codable, Equatable {
    var id: String
    var playlistItemID: String
    var playlistID: String
    var startSeconds: Double
    var endSeconds: Double?
    var tag: String
    var note: String
    var createdAt: Int64
    var updatedAt: Int64
}

private struct UndoMarker: Codable {
    var undoneSeq: Int64
}
