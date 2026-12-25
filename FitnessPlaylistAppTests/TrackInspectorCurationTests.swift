import XCTest
@testable import FitnessPlaylistApp

@MainActor
final class TrackInspectorCurationTests: XCTestCase {
    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private func makeEnvironment() throws -> (
        store: LibraryStore, importer: Importer, repository: LibraryRepository, root: URL
    ) {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistInspectorCuration-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (
            store,
            Importer(store: store, libraryRoot: libraryRoot),
            LibraryRepository(store: store, libraryRoot: libraryRoot),
            root
        )
    }

    private func importTrack(env: (
        store: LibraryStore, importer: Importer, repository: LibraryRepository, root: URL
    )) throws -> Track {
        let dir = env.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("tone.wav")
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent("tone.wav"),
            to: url
        )
        return try env.importer.importFile(at: url, mode: .reference)
    }

    func testCommentPlayCountAndFolderMutationsPersist() throws {
        let env = try makeEnvironment()
        let track = try importTrack(env: env)
        let folder = try env.repository.createFolder(name: "Spin")
        let vm = TrackInspectorViewModel(
            store: env.store,
            repository: env.repository,
            trackID: track.id
        )
        XCTAssertEqual(vm.folders.map(\.name), ["Spin"])

        vm.updateComment("  Strong closer  ")
        XCTAssertEqual(vm.track?.comment, "  Strong closer  ")
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.comment, "  Strong closer  ")

        vm.setPlayCount(5)
        XCTAssertEqual(vm.track?.playCount, 5)
        vm.setPlayCount(-2)
        XCTAssertEqual(vm.track?.playCount, 0)
        vm.setPlayCount(4)
        vm.resetPlayCount()
        XCTAssertEqual(vm.track?.playCount, 0)

        vm.setFolder(folder.id)
        XCTAssertEqual(vm.track?.folderID, folder.id)
        vm.setFolder(nil)
        XCTAssertNil(vm.track?.folderID)
    }
}
