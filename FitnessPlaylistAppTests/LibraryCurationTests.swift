import XCTest
@testable import FitnessPlaylistApp

final class LibraryCurationTests: XCTestCase {
    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private func makeEnvironment() throws -> (
        repository: LibraryRepository,
        importer: Importer,
        store: LibraryStore,
        root: URL
    ) {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistCuration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let importer = Importer(store: store, libraryRoot: root)
        let repository = LibraryRepository(store: store, libraryRoot: root)
        return (repository, importer, store, root)
    }

    private func importTrack(_ name: String = "tone.wav", env: (
        repository: LibraryRepository,
        importer: Importer,
        store: LibraryStore,
        root: URL
    )) throws -> Track {
        let directory = env.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(name),
            to: destination
        )
        return try env.importer.importFile(at: destination, mode: .reference)
    }

    func testFolderCRUDAndDeleteUnfilesTracks() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)

        let folder = try env.repository.createFolder(name: "Warm-ups")
        XCTAssertEqual(try env.repository.loadFolders().map(\.name), ["Warm-ups"])
        XCTAssertNil(try env.repository.loadTrack(id: track.id)?.folderID)

        try env.repository.assignFolder(trackIDs: [track.id], folderID: folder.id)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.folderID, folder.id)

        try env.repository.renameFolder(id: folder.id, name: "Cool-downs")
        XCTAssertEqual(try env.repository.loadFolders().first?.name, "Cool-downs")

        try env.repository.deleteFolder(id: folder.id)
        XCTAssertTrue(try env.repository.loadFolders().isEmpty)
        let afterDelete = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertNil(afterDelete.folderID)
        XCTAssertEqual(afterDelete.status, .present)

        try env.repository.assignFolder(trackIDs: [track.id], folderID: folder.id)
        XCTAssertNil(try env.repository.loadTrack(id: track.id)?.folderID)
    }

    func testCommentPersistsAndPlayCountMutatesWithClamp() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)

        try env.repository.updateComment(trackID: track.id, comment: "Great drop at 1:30")
        try env.repository.setPlayCount(trackID: track.id, count: 3)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.playCount, 3)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.comment, "Great drop at 1:30")

        try env.repository.setPlayCount(trackID: track.id, count: -4)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.playCount, 0)

        try env.repository.incrementPlayCount(trackID: track.id)
        try env.repository.incrementPlayCount(trackID: track.id)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.playCount, 2)
    }

    func testCurationPersistsAcrossStoreReopen() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistCurationReopen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let databaseURL = root.appendingPathComponent("Library.sqlite")
        let store = try LibraryStore(path: databaseURL)
        let libraryRoot = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let importer = Importer(store: store, libraryRoot: libraryRoot)
        let repository = LibraryRepository(store: store, libraryRoot: libraryRoot)
        let source = root.appendingPathComponent("tone.wav")
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent("tone.wav"),
            to: source
        )
        let track = try importer.importFile(at: source, mode: .reference)
        let folder = try repository.createFolder(name: "Spin")
        try repository.assignFolder(trackIDs: [track.id], folderID: folder.id)
        try repository.updateComment(trackID: track.id, comment: "note")
        try repository.setPlayCount(trackID: track.id, count: 7)

        let reopened = try LibraryStore(path: databaseURL)
        let reopenedRepository = LibraryRepository(store: reopened, libraryRoot: libraryRoot)
        let loaded = try XCTUnwrap(try reopenedRepository.loadTrack(id: track.id))
        XCTAssertEqual(loaded.folderID, folder.id)
        XCTAssertEqual(loaded.comment, "note")
        XCTAssertEqual(loaded.playCount, 7)
        XCTAssertEqual(try reopenedRepository.loadFolders().map(\.name), ["Spin"])
    }
}
