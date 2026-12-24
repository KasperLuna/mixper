import XCTest
@testable import FitnessPlaylistApp

final class LibraryRepositoryTests: XCTestCase {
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
            .appendingPathComponent("FitnessPlaylistLibraryRepository-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let importer = Importer(store: store, libraryRoot: root)
        let repository = LibraryRepository(store: store, libraryRoot: root)
        return (repository, importer, store, root)
    }

    private func copyFixture(_ name: String, into directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = fixturesDirectory.appendingPathComponent(name)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func duration(of track: Track) -> Double {
        Double(track.durationFrames) / track.sampleRate
    }

    func testSoftDeleteHidesFromLibraryButKeepsSegmentsAndTrackRow() throws {
        let env = try makeEnvironment()
        let source = try copyFixture(
            "tone.aiff",
            into: env.root.appendingPathComponent("source", isDirectory: true)
        )
        let track = try env.importer.importFile(at: source, mode: .reference)
        let total = duration(of: track)
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0,
            endSeconds: total / 2,
            name: "Build",
            tag: .build
        )
        try env.repository.saveSegments(trackID: track.id, segments: [segment])

        try env.repository.markTrackDeleted(id: track.id)

        XCTAssertEqual(try env.repository.loadTracks(includeUnavailable: false).count, 0)
        let all = try env.repository.loadTracks(includeUnavailable: true)
        XCTAssertEqual(all.map(\.id), [track.id])
        XCTAssertEqual(all.first?.status, .deleted)
        XCTAssertNotNil(all.first?.deletedAt)

        let deletedRow = try env.repository.loadTrack(id: track.id)
        XCTAssertEqual(deletedRow?.status, .deleted)
        XCTAssertNotNil(deletedRow?.deletedAt)
        XCTAssertEqual(try env.repository.loadSegments(trackID: track.id), [segment])

        let trackCount: Int = try env.store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0
        }
        XCTAssertEqual(trackCount, 1)
    }

    func testLocateRevivesDeletedTrackAndKeepsSegments() throws {
        let env = try makeEnvironment()
        let source = try copyFixture(
            "tone.aiff",
            into: env.root.appendingPathComponent("source", isDirectory: true)
        )
        let track = try env.importer.importFile(at: source, mode: .reference)
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0,
            endSeconds: duration(of: track) / 2,
            name: "Drop",
            tag: .drop
        )
        try env.repository.saveSegments(trackID: track.id, segments: [segment])
        try env.repository.markTrackDeleted(id: track.id)

        let located = try copyFixture(
            "tone.aiff",
            into: env.root.appendingPathComponent("located", isDirectory: true)
        )
        try env.repository.updateTrackAfterLocate(id: track.id, url: located, mode: .reference)

        let revived = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(revived.status, .present)
        XCTAssertNil(revived.deletedAt)
        XCTAssertNil(revived.missingSince)
        XCTAssertEqual(revived.sourcePath.standardizedFileURL, located.standardizedFileURL)
        guard case let .reference(url) = revived.storageMode else {
            return XCTFail("locate with reference mode must keep reference storage")
        }
        XCTAssertEqual(url.standardizedFileURL, located.standardizedFileURL)
        XCTAssertEqual(try env.repository.loadTracks(includeUnavailable: false).map(\.id), [track.id])
        XCTAssertEqual(try env.repository.loadSegments(trackID: track.id), [segment])
    }

    func testLocateWithCopyDefaultCopiesIntoLibraryAndPreservesSegments() throws {
        let env = try makeEnvironment()
        let source = try copyFixture(
            "tone.wav",
            into: env.root.appendingPathComponent("source", isDirectory: true)
        )
        let track = try env.importer.importFile(at: source, mode: .reference)
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0,
            endSeconds: duration(of: track) / 2,
            name: "Build",
            tag: .build
        )
        try env.repository.saveSegments(trackID: track.id, segments: [segment])
        try env.repository.markTrackDeleted(id: track.id)

        let located = try copyFixture(
            "tone.wav",
            into: env.root.appendingPathComponent("located-copy", isDirectory: true)
        )
        try env.repository.updateTrackAfterLocate(id: track.id, url: located, mode: .copyDefault)

        let revived = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(revived.status, .present)
        XCTAssertNil(revived.deletedAt)
        XCTAssertNil(revived.missingSince)
        XCTAssertEqual(revived.sourcePath.standardizedFileURL, located.standardizedFileURL)
        guard case let .managedCopy(managedURL) = revived.storageMode else {
            return XCTFail("locate with copyDefault mode must store a managed copy")
        }
        let audioPrefix = env.root.appendingPathComponent("Audio", isDirectory: true).path
        XCTAssertTrue(managedURL.path.hasPrefix(audioPrefix + "/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedURL.path))
        XCTAssertEqual(try Data(contentsOf: managedURL), try Data(contentsOf: located))
        XCTAssertNotEqual(
            managedURL.standardizedFileURL,
            located.standardizedFileURL,
            "managed copy must live inside the library, not at the located source URL"
        )
        XCTAssertEqual(try env.repository.loadTracks(includeUnavailable: false).map(\.id), [track.id])
        XCTAssertEqual(try env.repository.loadSegments(trackID: track.id), [segment])

        let relPath: String? = try env.store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT file_rel_path FROM track WHERE id = ?",
                arguments: [track.id.uuidString]
            )
        }
        XCTAssertNotNil(relPath)
        XCTAssertEqual(
            env.root.appendingPathComponent(try XCTUnwrap(relPath)).standardizedFileURL,
            managedURL.standardizedFileURL
        )
    }

    func testLocateRejectsDifferentContentHash() throws {
        let env = try makeEnvironment()
        let source = try copyFixture(
            "tone.wav",
            into: env.root.appendingPathComponent("source", isDirectory: true)
        )
        let track = try env.importer.importFile(at: source, mode: .reference)
        try env.repository.markTrackDeleted(id: track.id)

        let different = try copyFixture(
            "tone.aiff",
            into: env.root.appendingPathComponent("different", isDirectory: true)
        )
        XCTAssertThrowsError(
            try env.repository.updateTrackAfterLocate(id: track.id, url: different, mode: .copyDefault)
        ) { error in
            guard case RelinkError.contentHashMismatch(let trackID, _, _) = error else {
                return XCTFail("expected contentHashMismatch, got \(error)")
            }
            XCTAssertEqual(trackID, track.id)
        }

        let unchanged = try XCTUnwrap(try env.repository.loadTrack(id: track.id))
        XCTAssertEqual(unchanged.status, .deleted)
        XCTAssertEqual(unchanged.sourcePath.standardizedFileURL, source.standardizedFileURL)
        let audioRoot = env.root.appendingPathComponent("Audio", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioRoot.path))
    }

    func testSaveSegmentsSplitsOverlappingRange() throws {
        let env = try makeEnvironment()
        let source = try copyFixture(
            "tone.wav",
            into: env.root.appendingPathComponent("source", isDirectory: true)
        )
        let track = try env.importer.importFile(at: source, mode: .reference)
        let total = duration(of: track)

        let existing = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: total * 0.1,
            endSeconds: total * 0.6,
            name: "Build",
            tag: .build
        )
        let overlapping = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: total * 0.3,
            endSeconds: total * 0.4,
            name: "Drop",
            tag: .drop
        )

        try env.repository.saveSegments(trackID: track.id, segments: [existing, overlapping])

        let saved = try env.repository.loadSegments(trackID: track.id)
        XCTAssertEqual(saved.count, 3)
        XCTAssertEqual(saved[0].id, existing.id)
        XCTAssertEqual(saved[0].startSeconds, existing.startSeconds, accuracy: 1e-9)
        XCTAssertEqual(saved[0].endSeconds, overlapping.startSeconds, accuracy: 1e-9)
        XCTAssertEqual(saved[1].id, overlapping.id)
        XCTAssertEqual(saved[1].startSeconds, overlapping.startSeconds, accuracy: 1e-9)
        XCTAssertEqual(saved[1].endSeconds, overlapping.endSeconds, accuracy: 1e-9)
        XCTAssertEqual(saved[2].startSeconds, overlapping.endSeconds, accuracy: 1e-9)
        XCTAssertEqual(saved[2].endSeconds, existing.endSeconds, accuracy: 1e-9)
        XCTAssertNotEqual(saved[2].id, existing.id)
        XCTAssertEqual(saved[2].name, existing.name)
        XCTAssertEqual(saved[2].tag, existing.tag)
    }
}
