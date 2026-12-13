import XCTest
@testable import FitnessPlaylistApp

final class StorageTests: XCTestCase {
    func testMigrationsAndIntegrity() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        XCTAssertNoThrow(try store.runIntegrityChecks())
        XCTAssertEqual(LibraryStore.schemaVersion, 3)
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
}
