import XCTest
import AppKit
import UniformTypeIdentifiers
@testable import FitnessPlaylistApp

@MainActor
final class LibraryCurationViewModelTests: XCTestCase {
    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let repository: LibraryRepository
        let playlistRepository: PlaylistRepository
        let root: URL
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistLibraryCurationVM-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            repository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlistRepository: PlaylistRepository(store: store),
            root: root
        )
    }

    private func importTrack(
        _ fixture: String,
        title: String,
        env: Environment
    ) throws -> Track {
        let directory = env.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fixture)
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(fixture),
            to: url
        )
        let track = try env.importer.importFile(at: url, mode: .reference)
        try env.repository.updateTrackMetadata(id: track.id, title: title, artist: "Coach", genre: nil)
        return track
    }

    private func makeViewModel(env: Environment) -> LibraryViewModel {
        LibraryViewModel(
            store: env.store,
            repository: env.repository,
            playlistRepository: env.playlistRepository,
            importer: env.importer
        )
    }

    func testFolderFilterAndAssignment() throws {
        let env = try makeEnvironment()
        let alpha = try importTrack("tone.wav", title: "Alpha", env: env)
        let beta = try importTrack("tone.aiff", title: "Beta", env: env)
        let vm = makeViewModel(env: env)
        let folder = try XCTUnwrap(vm.createFolder(name: "Spin"))

        vm.folderFilter = .folder(folder.id)
        XCTAssertTrue(vm.visibleRows.isEmpty)
        vm.folderFilter = .unfiled
        XCTAssertEqual(Set(vm.visibleRows.map(\.id)), [alpha.id, beta.id])

        vm.assignTracks([alpha.id], to: folder.id)
        vm.folderFilter = .folder(folder.id)
        XCTAssertEqual(vm.visibleRows.map(\.id), [alpha.id])
        vm.folderFilter = .unfiled
        XCTAssertEqual(vm.visibleRows.map(\.id), [beta.id])

        vm.deleteFolder(id: folder.id)
        XCTAssertTrue(vm.folders.isEmpty)
        vm.folderFilter = .unfiled
        XCTAssertEqual(Set(vm.visibleRows.map(\.id)), [alpha.id, beta.id])
    }

    func testCommentIsSearchable() throws {
        let env = try makeEnvironment()
        let alpha = try importTrack("tone.wav", title: "Alpha", env: env)
        _ = try importTrack("tone.aiff", title: "Beta", env: env)
        try env.repository.updateComment(trackID: alpha.id, comment: "Great for hill sprints")
        let vm = makeViewModel(env: env)

        vm.searchText = "hill sprints"
        XCTAssertEqual(vm.visibleRows.map(\.id), [alpha.id])
    }

    func testAssignSelectionClearsFolder() throws {
        let env = try makeEnvironment()
        let alpha = try importTrack("tone.wav", title: "Alpha", env: env)
        let folder = try env.repository.createFolder(name: "Spin")
        let vm = makeViewModel(env: env)
        vm.selection = [alpha.id]
        vm.assignSelection(to: folder.id)
        XCTAssertEqual(try env.repository.loadTrack(id: alpha.id)?.folderID, folder.id)
        vm.assignSelection(to: nil)
        XCTAssertNil(try env.repository.loadTrack(id: alpha.id)?.folderID)
    }

    func testLibraryTrackDragPayloadPublishesCustomAndPlainTextProviders() {
        let trackIDs = [UUID(), UUID()]
        let provider = LibraryTrackDragPayload.itemProvider(trackIDs: trackIDs)
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.libraryTrackIDs.identifier))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier))

        let loaded = expectation(description: "load track IDs")
        var received: [UUID] = []
        LibraryTrackDragPayload.loadTrackIDs(from: [provider]) { ids in
            received = ids
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 2)
        XCTAssertEqual(received, trackIDs)
    }

    func testTrackInspectorFolderAssignmentAndCommentPersist() throws {
        let env = try makeEnvironment()
        let alpha = try importTrack("tone.wav", title: "Alpha", env: env)
        let folder = try env.repository.createFolder(name: "Spin")
        let vm = LibraryViewModel(
            store: env.store,
            repository: env.repository,
            playlistRepository: env.playlistRepository,
            importer: env.importer
        )
        vm.assignTracks([alpha.id], to: folder.id)
        try env.repository.updateComment(trackID: alpha.id, comment: "Warm-up")
        vm.refresh()
        XCTAssertEqual(vm.visibleRows.first?.track.folderID, folder.id)
        XCTAssertEqual(vm.visibleRows.first?.track.comment, "Warm-up")
    }

    func testDragSelectionPreservesMultiSelectionAndComputesPayloadIDs() throws {
        let env = try makeEnvironment()
        let alpha = try importTrack("tone.wav", title: "Alpha", env: env)
        let beta = try importTrack("tone.aiff", title: "Beta", env: env)
        let gamma = try importTrack("tone.mp3", title: "Gamma", env: env)
        let vm = makeViewModel(env: env)
        XCTAssertEqual(vm.visibleRows.map(\.id), [alpha.id, beta.id, gamma.id])

        vm.selection = [beta.id, alpha.id]
        vm.selectTrackForDrag(alpha.id)
        XCTAssertEqual(vm.selection, [beta.id, alpha.id], "clicking selected row keeps multi-selection")
        XCTAssertEqual(vm.dragTrackIDs(for: alpha.id), [alpha.id, beta.id])

        vm.selectTrackForDrag(gamma.id)
        XCTAssertEqual(vm.selection, [gamma.id])
        XCTAssertEqual(vm.dragTrackIDs(for: gamma.id), [gamma.id])
        XCTAssertEqual(vm.dragTrackIDs(for: alpha.id), [alpha.id])
    }

    func testTitleMouseDownSelectionSupportsMultiAndDragSnapshots() throws {
        let env = try makeEnvironment()
        let alpha = try importTrack("tone.wav", title: "Alpha", env: env)
        let beta = try importTrack("tone.aiff", title: "Beta", env: env)
        let gamma = try importTrack("tone.mp3", title: "Gamma", env: env)
        let vm = makeViewModel(env: env)

        vm.handleTrackMouseDown(alpha.id, modifiers: [])
        XCTAssertEqual(vm.selection, [alpha.id])
        XCTAssertEqual(vm.dragTrackIDs(for: alpha.id), [alpha.id])

        vm.handleTrackMouseDown(beta.id, modifiers: [.command])
        XCTAssertEqual(vm.selection, [alpha.id, beta.id])
        XCTAssertEqual(vm.dragTrackIDs(for: alpha.id), [alpha.id, beta.id])
        XCTAssertEqual(vm.dragTrackIDs(for: beta.id), [alpha.id, beta.id])

        // Dragging an unselected row selects just it first.
        vm.handleTrackMouseDown(gamma.id, modifiers: [])
        XCTAssertEqual(vm.selection, [gamma.id])
        XCTAssertEqual(vm.dragTrackIDs(for: gamma.id), [gamma.id])

        vm.handleTrackMouseDown(alpha.id, modifiers: [])
        vm.handleTrackMouseDown(gamma.id, modifiers: [.shift])
        XCTAssertEqual(vm.selection, Set([alpha.id, beta.id, gamma.id]))
    }
}
