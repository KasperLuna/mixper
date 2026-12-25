import XCTest
import AVFoundation
@testable import FitnessPlaylistApp

@MainActor
final class TrackRestoreTests: XCTestCase {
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
        let libraryRoot: URL
        let root: URL
    }

    private final class FakeDownloadService: DownloadService {
        let result: URL
        init(result: URL) { self.result = result }
        func download(_ request: DownloadRequest) async throws -> URL { result }
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistRestore-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            repository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlistRepository: PlaylistRepository(store: store),
            libraryRoot: libraryRoot,
            root: root
        )
    }

    private func copyFixture(_ name: String, to destination: URL) throws -> URL {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(name),
            to: destination
        )
        return destination
    }

    private func sourceFile(
        _ fixture: String = "tone.wav",
        name: String = "source.wav",
        env: Environment
    ) throws -> URL {
        try copyFixture(
            fixture,
            to: env.root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent(name)
        )
    }

    private func makeViewModel(
        env: Environment,
        coordinator: SourceFolderCoordinator? = nil,
        locateURLProvider: ((Track) -> URL?)? = nil
    ) -> LibraryViewModel {
        LibraryViewModel(
            store: env.store,
            repository: env.repository,
            playlistRepository: env.playlistRepository,
            importer: env.importer,
            sourceFolderCoordinator: coordinator,
            locateURLProvider: locateURLProvider
        )
    }

    private func delete(_ track: Track, using vm: LibraryViewModel) {
        vm.refresh()
        vm.selection = [track.id]
        vm.deleteSelection()
        vm.confirmDeleteSelection()
    }

    private func libraryAudioFileCount(_ env: Environment) -> Int {
        let audioRoot = env.libraryRoot.appendingPathComponent("Audio", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: audioRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        for case let url as URL in enumerator {
            let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isRegular, url.pathExtension.lowercased() != "partial" { count += 1 }
        }
        return count
    }

    func testSoftDeleteRetainsFilesRestoresManagedCopyAndReactivatesPlaylist() async throws {
        let env = try makeEnvironment()
        let source = try sourceFile(name: "source.wav", env: env)
        let track = try env.importer.importFile(at: source, mode: .copyDefault)
        guard case let .managedCopy(managedURL) = track.storageMode else {
            return XCTFail("expected managed copy")
        }
        try env.repository.updateTrackMetadata(
            id: track.id,
            title: "Restorable",
            artist: "Coach",
            genre: "House"
        )
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0,
            endSeconds: 0.05,
            name: "Build",
            tag: .build
        )
        try env.repository.saveSegments(trackID: track.id, segments: [segment])
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        try env.playlistRepository.appendMainTracks(trackIDs: [track.id], playlistID: playlist.id)
        let catalog = PlaylistCatalogViewModel(
            store: env.store,
            repository: env.repository,
            playlistRepository: env.playlistRepository
        )
        XCTAssertFalse(catalog.cards.first?.hasUnavailable ?? true)

        let vm = makeViewModel(env: env)
        delete(track, using: vm)

        XCTAssertTrue(FileManager.default.fileExists(atPath: managedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(vm.visibleRows.isEmpty)
        XCTAssertEqual(vm.deletedTrackCount, 1)
        vm.folderFilter = .deleted
        XCTAssertEqual(vm.visibleRows.map(\.id), [track.id])
        catalog.reload()
        XCTAssertTrue(catalog.cards.first?.hasUnavailable ?? false)

        await vm.restoreDeletedTrack(id: track.id)

        let restored = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(restored.status, .present)
        XCTAssertNil(restored.deletedAt)
        XCTAssertEqual(restored.title, "Restorable")
        XCTAssertEqual(restored.artist, "Coach")
        guard case let .managedCopy(restoredURL) = restored.storageMode else {
            return XCTFail("expected managed copy after restore")
        }
        XCTAssertEqual(restoredURL.standardizedFileURL, managedURL.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: restoredURL.path))
        XCTAssertEqual(try env.repository.loadSegments(trackID: track.id), [segment])
        XCTAssertTrue(vm.visibleRows.isEmpty, "restored row leaves the Deleted filter")
        vm.folderFilter = .all
        XCTAssertEqual(vm.visibleRows.map(\.id), [track.id])
        catalog.reload()
        XCTAssertFalse(catalog.cards.first?.hasUnavailable ?? true)
    }

    func testRestoreReferenceKeepsReferenceModeAndOriginalPath() async throws {
        let env = try makeEnvironment()
        let source = try sourceFile(name: "reference.wav", env: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        let vm = makeViewModel(env: env)
        delete(track, using: vm)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))

        await vm.restoreDeletedTrack(id: track.id)

        let restored = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(restored.status, .present)
        guard case let .reference(url) = restored.storageMode else {
            return XCTFail("reference restore must not become a managed copy")
        }
        XCTAssertEqual(url.standardizedFileURL, source.standardizedFileURL)
        XCTAssertEqual(restored.sourcePath.standardizedFileURL, source.standardizedFileURL)
        XCTAssertEqual(libraryAudioFileCount(env), 0)
    }

    func testRestoreReferenceFindsMovedFileInsideSourceFolder() async throws {
        let env = try makeEnvironment()
        let folder = env.root.appendingPathComponent("Watched", isDirectory: true)
        let original = try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))
        let coordinator = SourceFolderCoordinator(
            store: env.store,
            libraryRoot: env.libraryRoot,
            importer: env.importer
        )
        try await coordinator.addFolder(url: folder, mode: .reference)
        let track = try XCTUnwrap(try env.repository.loadTracks().first)
        let moved = try copyFixture(
            "tone.wav",
            to: folder.appendingPathComponent("nested/moved.wav")
        )
        try FileManager.default.removeItem(at: original)
        let vm = makeViewModel(env: env, coordinator: coordinator)
        delete(track, using: vm)

        await vm.restoreDeletedTrack(id: track.id)

        let restored = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(restored.status, .present)
        guard case let .reference(url) = restored.storageMode else {
            return XCTFail("reference restore must remain reference mode")
        }
        XCTAssertEqual(url.standardizedFileURL, moved.standardizedFileURL)
        XCTAssertEqual(restored.sourcePath.standardizedFileURL, moved.standardizedFileURL)
        XCTAssertEqual(libraryAudioFileCount(env), 0)
    }

    func testRestoreManagedCopyRecopiesWhenRetainedCopyWentMissing() async throws {
        let env = try makeEnvironment()
        let source = try sourceFile(name: "source.wav", env: env)
        let track = try env.importer.importFile(at: source, mode: .copyDefault)
        guard case let .managedCopy(managedURL) = track.storageMode else {
            return XCTFail("expected managed copy")
        }
        let vm = makeViewModel(env: env)
        delete(track, using: vm)
        try FileManager.default.removeItem(at: managedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedURL.path))

        await vm.restoreDeletedTrack(id: track.id)

        let restored = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(restored.status, .present)
        guard case let .managedCopy(restoredURL) = restored.storageMode else {
            return XCTFail("expected managed copy after recopy")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: restoredURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(libraryAudioFileCount(env), 1)
    }

    func testLocateCorrectFileRestoresReferenceWithoutCopying() async throws {
        let env = try makeEnvironment()
        let original = try sourceFile(name: "original.wav", env: env)
        let track = try env.importer.importFile(at: original, mode: .reference)
        try FileManager.default.removeItem(at: original)
        let moved = try copyFixture(
            "tone.wav",
            to: env.root.appendingPathComponent("elsewhere/moved.wav")
        )
        let vm = makeViewModel(env: env, locateURLProvider: { _ in moved })
        delete(track, using: vm)

        await vm.restoreDeletedTrack(id: track.id)

        let restored = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(restored.status, .present)
        guard case let .reference(url) = restored.storageMode else {
            return XCTFail("Locate restore must keep reference mode")
        }
        XCTAssertEqual(url.standardizedFileURL, moved.standardizedFileURL)
        XCTAssertEqual(libraryAudioFileCount(env), 0)
    }

    func testLocateMismatchKeepsTrackDeletedAndCanImportAsNewTrack() async throws {
        let env = try makeEnvironment()
        let original = try sourceFile("tone.wav", name: "original.wav", env: env)
        let track = try env.importer.importFile(at: original, mode: .reference)
        try FileManager.default.removeItem(at: original)
        let different = try copyFixture(
            "tone.aiff",
            to: env.root.appendingPathComponent("elsewhere/different.aiff")
        )
        let vm = makeViewModel(env: env, locateURLProvider: { _ in different })
        delete(track, using: vm)

        await vm.restoreDeletedTrack(id: track.id)

        XCTAssertNotNil(vm.pendingRestoreMismatch)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.status, .deleted)

        await vm.importMismatchedRestoreAsNewTrack()

        XCTAssertNil(vm.pendingRestoreMismatch)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.status, .deleted)
        vm.refresh()
        vm.folderFilter = .all
        XCTAssertEqual(vm.visibleRows.count, 1)
        let newTrack = try XCTUnwrap(vm.visibleRows.first?.track)
        XCTAssertNotEqual(newTrack.id, track.id)
        XCTAssertEqual(newTrack.sourcePath.standardizedFileURL, different.standardizedFileURL)
        XCTAssertNotEqual(newTrack.contentSHA256, track.contentSHA256)
        XCTAssertEqual(vm.deletedTrackCount, 1)
    }

    func testRestoreAfterSourceFolderRemovalUsesRetainedReferencePath() async throws {
        let env = try makeEnvironment()
        let folder = env.root.appendingPathComponent("RemoveThenRestore", isDirectory: true)
        let source = try copyFixture("tone.wav", to: folder.appendingPathComponent("a.wav"))
        let coordinator = SourceFolderCoordinator(
            store: env.store,
            libraryRoot: env.libraryRoot,
            importer: env.importer
        )
        try await coordinator.addFolder(url: folder, mode: .reference)
        let track = try XCTUnwrap(try env.repository.loadTracks().first)
        let folderID = try XCTUnwrap(try env.repository.loadSourceFolders().first?.id)
        let vm = makeViewModel(env: env, coordinator: coordinator)
        vm.removeSourceFolder(id: folderID)
        XCTAssertEqual(try env.repository.loadTrack(id: track.id)?.status, .deleted)
        XCTAssertTrue(vm.sourceFolders.isEmpty)

        await vm.restoreDeletedTrack(id: track.id)

        let restored = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(restored.status, .present)
        guard case let .reference(url) = restored.storageMode else {
            return XCTFail("expected retained reference")
        }
        XCTAssertEqual(url.standardizedFileURL, source.standardizedFileURL)
    }

    func testExplicitDownloadReactivateDeletedTrackInsteadOfBeingSuppressed() async throws {
        let env = try makeEnvironment()
        let folder = env.root.appendingPathComponent("Downloads", isDirectory: true)
        let source = try copyFixture("tone.wav", to: folder.appendingPathComponent("tone.wav"))
        try env.repository.addSourceFolder(url: folder, mode: .reference)
        let track = try env.importer.importFile(at: source, mode: .reference)
        try env.repository.markTrackDeleted(id: track.id)

        let queue = DownloadQueue(service: FakeDownloadService(result: source))
        let vm = LibraryViewModel(
            store: env.store,
            repository: env.repository,
            playlistRepository: env.playlistRepository,
            importer: env.importer,
            downloadQueue: queue
        )
        XCTAssertTrue(vm.visibleRows.isEmpty)
        XCTAssertEqual(vm.deletedTrackCount, 1)

        let ids = queue.enqueue(
            urls: [URL(string: "https://soundcloud.com/artist/track")!],
            destinationFolder: folder
        )
        XCTAssertEqual(ids.count, 1)

        var restored = false
        for _ in 0..<300 {
            if try env.repository.loadTrack(id: track.id)?.status == .present {
                restored = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(restored, "explicit download must revive deleted matching content")
        await Task.yield()
        vm.refresh()
        vm.folderFilter = .all
        XCTAssertEqual(vm.visibleRows.map(\.id), [track.id])
        XCTAssertEqual(vm.deletedTrackCount, 0)
        XCTAssertEqual(try env.repository.loadTracks(includeUnavailable: true).count, 1)
    }

    func testRestoreReplacesCorruptManagedDestinationFromVerifiedSource() async throws {
        let env = try makeEnvironment()
        let source = try sourceFile(name: "source.wav", env: env)
        let track = try env.importer.importFile(at: source, mode: .copyDefault)
        guard case let .managedCopy(managedURL) = track.storageMode else {
            return XCTFail("expected managed copy")
        }
        let vm = makeViewModel(env: env)
        delete(track, using: vm)
        try Data("corrupt".utf8).write(to: managedURL)

        await vm.restoreDeletedTrack(id: track.id)

        let restored = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(restored.status, .present)
        guard case let .managedCopy(restoredURL) = restored.storageMode else {
            return XCTFail("expected managed copy")
        }
        let bytes = try Data(contentsOf: restoredURL)
        let sourceBytes = try Data(contentsOf: source)
        XCTAssertEqual(bytes, sourceBytes, "corrupt managed destination must be replaced")
    }
}
