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
            try store.dbWriter.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO playback_state
                        (id, playlist_id, item_index, position_seconds, in_crossfade, saved_at)
                    VALUES (1, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        playlist_id = excluded.playlist_id,
                        item_index = excluded.item_index,
                        position_seconds = excluded.position_seconds,
                        in_crossfade = excluded.in_crossfade,
                        saved_at = excluded.saved_at
                    """,
                    arguments: [
                        snapshot.playlistID.uuidString,
                        snapshot.itemIndex,
                        snapshot.positionSeconds,
                        snapshot.inCrossfade,
                        snapshot.savedAt.timeIntervalSinceReferenceDate
                    ]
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
                    SELECT playlist_id, item_index, position_seconds, in_crossfade, saved_at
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
                return PlaybackSnapshot(
                    playlistID: playlistID,
                    itemIndex: itemIndex,
                    positionSeconds: positionSeconds,
                    inCrossfade: inCrossfade,
                    savedAt: Date(timeIntervalSinceReferenceDate: savedAt)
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
