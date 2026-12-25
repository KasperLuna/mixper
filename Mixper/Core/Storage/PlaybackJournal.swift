import Foundation
import GRDB

final class PlaybackJournal {
    private let store: LibraryStore
    /// Debug-only trap on save/load/clear failure. Tests that exercise the
    /// failure path disable it; production keeps the loud assertion.
    private let assertOnError: Bool
    private(set) var lastError: Error?
    /// Number of `save` calls; test seam for asserting journaling stopped.
    private(set) var saveCount = 0

    init(store: LibraryStore, assertOnError: Bool = true) {
        self.store = store
        self.assertOnError = assertOnError
    }

    /// Returns and clears the last error so a caller can react once per failure
    /// without the sticky `lastError` flag masking later outcomes.
    @discardableResult
    func takeLastError() -> Error? {
        defer { lastError = nil }
        return lastError
    }

    func save(_ snapshot: PlaybackSnapshot) {
        saveCount += 1
        do {
            let arguments: [any DatabaseValueConvertible?] = [
                snapshot.playlistID.uuidString,
                snapshot.itemIndex,
                snapshot.positionSeconds,
                snapshot.inCrossfade,
                snapshot.savedAt.timeIntervalSinceReferenceDate,
                snapshot.entryID?.uuidString,
                snapshot.effectivePositionSeconds,
                snapshot.sourcePositionSeconds
            ]
            try store.dbWriter.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO playback_state
                        (id, playlist_id, item_index, position_seconds, in_crossfade, saved_at,
                         entry_id, effective_position_seconds, source_position_seconds)
                    VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        playlist_id = excluded.playlist_id,
                        item_index = excluded.item_index,
                        position_seconds = excluded.position_seconds,
                        in_crossfade = excluded.in_crossfade,
                        saved_at = excluded.saved_at,
                        entry_id = excluded.entry_id,
                        effective_position_seconds = excluded.effective_position_seconds,
                        source_position_seconds = excluded.source_position_seconds
                    """,
                    arguments: StatementArguments(arguments)
                )
            }
        } catch {
            lastError = error
            if assertOnError { assertionFailure("Playback journal save failed: \(error)") }
        }
    }

    func load() -> PlaybackSnapshot? {
        do {
            return try store.dbWriter.read { db in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                    SELECT playlist_id, item_index, position_seconds, in_crossfade, saved_at,
                           entry_id, effective_position_seconds, source_position_seconds
                    FROM playback_state WHERE id = 1
                    """
                ) else {
                    return nil
                }
                guard let playlistID = UUID(uuidString: row["playlist_id"]) else {
                    return nil
                }
                let itemIndex: Int = row["item_index"]
                let positionSeconds: Double = row["position_seconds"]
                let inCrossfade: Bool = row["in_crossfade"]
                let savedAt: Double = row["saved_at"]
                let entryIDString: String? = row["entry_id"]
                let effectivePosition: Double? = row["effective_position_seconds"]
                let sourcePosition: Double? = row["source_position_seconds"]
                return PlaybackSnapshot(
                    playlistID: playlistID,
                    itemIndex: itemIndex,
                    positionSeconds: positionSeconds,
                    inCrossfade: inCrossfade,
                    savedAt: Date(timeIntervalSinceReferenceDate: savedAt),
                    entryID: entryIDString.flatMap { UUID(uuidString: $0) },
                    effectivePositionSeconds: effectivePosition,
                    sourcePositionSeconds: sourcePosition
                )
            }
        } catch {
            lastError = error
            if assertOnError { assertionFailure("Playback journal load failed: \(error)") }
            return nil
        }
    }

    func clear() {
        do {
            try store.dbWriter.write { db in
                try db.execute(sql: "DELETE FROM playback_state WHERE id = 1")
            }
        } catch {
            lastError = error
            if assertOnError { assertionFailure("Playback journal clear failed: \(error)") }
        }
    }
}
