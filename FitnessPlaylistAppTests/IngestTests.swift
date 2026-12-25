import XCTest
import CoreGraphics
import ImageIO
@testable import FitnessPlaylistApp

final class IngestTests: XCTestCase {
    // MARK: - Fixtures

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private func makeImporter() throws -> (Importer, LibraryStore, URL) {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistIngest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (Importer(store: store, libraryRoot: root), store, root)
    }

    private func copyFixture(_ name: String, into directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = fixturesDirectory.appendingPathComponent(name)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    private func makeSolidImageData(width: Int, height: Int) -> Data {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return Data() }
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(),
              let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(
                output,
                "public.png" as CFString,
                1,
                nil
              ) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return output as Data
    }

    private func audioFileCount(under root: URL) -> Int {
        let audioRoot = root.appendingPathComponent("Audio", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: audioRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var count = 0
        for case let url as URL in enumerator {
            let isRegularFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isRegularFile, url.pathExtension.lowercased() != "partial" {
                count += 1
            }
        }
        return count
    }

    // MARK: - Tests

    func testCopyImportDuplicatesContentAndReferenceDoesNot() throws {
        let (importer, _, root) = try makeImporter()
        let sources = root.appendingPathComponent("sources", isDirectory: true)

        let wav = try copyFixture("tone.wav", into: sources)
        let copied = try importer.importFile(at: wav, mode: .copyDefault)

        guard case let .managedCopy(copiedURL) = copied.storageMode else {
            return XCTFail("copy import must store a managed copy")
        }
        let audioPrefix = root.appendingPathComponent("Audio", isDirectory: true).path
        XCTAssertTrue(copiedURL.path.hasPrefix(audioPrefix + "/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))
        XCTAssertEqual(try Data(contentsOf: copiedURL), try Data(contentsOf: wav))
        XCTAssertEqual(audioFileCount(under: root), 1)

        let aiff = try copyFixture("tone.aiff", into: sources)
        let referenced = try importer.importFile(at: aiff, mode: .reference)

        guard case let .reference(referenceURL) = referenced.storageMode else {
            return XCTFail("reference import must store the original URL")
        }
        XCTAssertEqual(referenceURL.standardizedFileURL, aiff.standardizedFileURL)
        XCTAssertEqual(referenced.sourcePath.standardizedFileURL, aiff.standardizedFileURL)
        // Reference mode never adds a managed copy.
        XCTAssertEqual(audioFileCount(under: root), 1)
    }

    func testSameContentDifferentPathsIsOneTrack() throws {
        let (importer, store, root) = try makeImporter()
        let a = try copyFixture("tone.wav", into: root.appendingPathComponent("a", isDirectory: true))
        let b = try copyFixture("tone.wav", into: root.appendingPathComponent("b", isDirectory: true))

        let first = try importer.importFile(at: a, mode: .copyDefault)
        let second = try importer.importFile(at: b, mode: .copyDefault)

        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(first.contentSHA256, second.contentSHA256)

        let trackCount = try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0
        }
        XCTAssertEqual(trackCount, 1)

        let report = importer.importBatch(at: [a, b], mode: .reference)
        XCTAssertEqual(report.importedTrackIDs.count, 0)
        XCTAssertEqual(Set(report.duplicatesByHash), [first.id])
    }

    func testTruncatedFileIsNamedErrorNotCrash() throws {
        let (importer, _, root) = try makeImporter()
        let truncated = root.appendingPathComponent("truncated.mp3")
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent("truncated.mp3"),
            to: truncated
        )

        let report = importer.importBatch(at: [truncated], mode: .copyDefault)
        XCTAssertEqual(report.importedTrackIDs.count, 0)
        XCTAssertEqual(report.undecodable.count, 1) // named, never silent skip
        XCTAssertFalse(report.undecodable.first?.reason.isEmpty ?? true)

        XCTAssertThrowsError(try importer.importFile(at: truncated, mode: .copyDefault)) { error in
            guard let importError = error as? ImportError,
                  case .undecodable = importError else {
                return XCTFail("expected .undecodable, got \(error)")
            }
        }
    }

    func testNativeFormatsImport() throws {
        let (importer, _, root) = try makeImporter()
        let formatsDir = root.appendingPathComponent("formats", isDirectory: true)
        let urls = try ["tone.wav", "tone.aiff", "tone.mp3"].map {
            try copyFixture($0, into: formatsDir)
        }

        let report = importer.importBatch(at: urls, mode: .reference)
        XCTAssertEqual(report.undecodable.count, 0, "\(report.undecodable)")
        XCTAssertEqual(report.importedTrackIDs.count, urls.count)
    }

    func testMissingReferenceFlaggedByName() throws {
        let (importer, store, root) = try makeImporter()
        let referenceDir = root.appendingPathComponent("reference-only", isDirectory: true)
        let file = try copyFixture("tone.aiff", into: referenceDir)
        let track = try importer.importFile(at: file, mode: .reference)

        let before = try importer.reconcile()
        XCTAssertEqual(before.present.count, 1)

        try FileManager.default.removeItem(at: file)
        let report = try importer.reconcile()

        XCTAssertEqual(report.missing.count, 1)
        guard case let .missing(trackID, name)? = report.missing.first else {
            return XCTFail("expected .missing(trackID:name:)")
        }
        XCTAssertEqual(trackID, track.id)
        XCTAssertFalse(name.isEmpty)

        let persistedStatus = try store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT status FROM track WHERE id = ?",
                arguments: [track.id.uuidString]
            )
        }
        XCTAssertEqual(persistedStatus, Track.Status.missing.rawValue)
    }

    func testGarbageHeadersOnlyProduceUndecodable() throws {
        let (importer, store, root) = try makeImporter()
        let fuzzDir = root.appendingPathComponent("fuzz", isDirectory: true)
        try FileManager.default.createDirectory(at: fuzzDir, withIntermediateDirectories: true)

        var urls: [URL] = []
        for index in 0..<8 {
            var bytes = Data((0..<256).map { _ in UInt8.random(in: 0...255) })
            bytes.replaceSubrange(0..<4, with: Data([0xFF, 0xFB, 0x90, 0xC0]))
            let url = fuzzDir.appendingPathComponent("fuzz-\(index).mp3")
            try bytes.write(to: url)
            urls.append(url)
        }

        let report = importer.importBatch(at: urls, mode: .copyDefault)
        XCTAssertEqual(report.importedTrackIDs.count, 0)
        XCTAssertEqual(report.undecodable.count, urls.count)
        let trackCount = try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0
        }
        XCTAssertEqual(trackCount, 0)
    }

    func testMovedManagedCopyRelinksByHash() throws {
        let (importer, store, root) = try makeImporter()
        let source = try copyFixture("tone.wav", into: root.appendingPathComponent("src", isDirectory: true))
        let track = try importer.importFile(at: source, mode: .copyDefault)

        guard case let .managedCopy(copiedURL) = track.storageMode else {
            return XCTFail("copy import must store a managed copy")
        }
        let moved = copiedURL
            .deletingLastPathComponent()
            .appendingPathComponent("relocated.wav")
        try FileManager.default.moveItem(at: copiedURL, to: moved)

        let report = try importer.reconcile()
        XCTAssertEqual(report.relinked.count, 1)
        guard case let .relinked(trackID, movedTo)? = report.relinked.first else {
            return XCTFail("expected .relinked(trackID:movedTo:)")
        }
        XCTAssertEqual(trackID, track.id)
        XCTAssertEqual(movedTo.standardizedFileURL, moved.standardizedFileURL)

        let relPath = try store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT file_rel_path FROM track WHERE id = ?",
                arguments: [track.id.uuidString]
            )
        }
        XCTAssertTrue(relPath?.hasSuffix("relocated.wav") ?? false)
    }

    func testArtworkCacheStoresDownscaledAndReturnsNilForGarbage() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistArtwork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let cache = ArtworkCache(libraryRoot: root)
        let hash = String(repeating: "a", count: 64)
        let imageData = makeSolidImageData(width: 1024, height: 768)

        let stored = try XCTUnwrap(cache.store(data: imageData, contentSHA256: hash))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
        XCTAssertEqual(cache.cachedURL(contentSHA256: hash), stored)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(stored as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertLessThanOrEqual(max(image.width, image.height), 512)

        let garbageHash = String(repeating: "b", count: 64)
        XCTAssertNil(cache.store(data: Data([0, 1, 2, 3]), contentSHA256: garbageHash))
        XCTAssertNil(cache.cachedURL(contentSHA256: garbageHash))
    }

    func testImportWithoutArtworkSucceedsAndLeavesArtworkCacheEmpty() throws {
        let (importer, _, root) = try makeImporter()
        let source = try copyFixture(
            "tone.wav",
            into: root.appendingPathComponent("noart", isDirectory: true)
        )
        let track = try importer.importFile(at: source, mode: .reference)
        XCTAssertNil(ArtworkCache(libraryRoot: root).cachedURL(contentSHA256: track.contentSHA256))
    }

    // MARK: - Non-audio rejection and duplicates

    func testExplicitImportReportsNonAudioAsNamedFailureLine() throws {
        let (importer, store, root) = try makeImporter()
        let sources = root.appendingPathComponent("mixed", isDirectory: true)
        let wav = try copyFixture("tone.wav", into: sources)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let notes = sources.appendingPathComponent("notes.txt")
        try Data("not audio".utf8).write(to: notes)

        let report = importer.importBatch(at: [wav, notes], mode: .copyDefault)
        XCTAssertEqual(report.importedTrackIDs.count, 1)
        XCTAssertEqual(report.undecodable.count, 1)
        XCTAssertEqual(report.undecodable.first?.0.lastPathComponent, "notes.txt")

        let summary = ImportSummary(
            importedTrackIDs: report.importedTrackIDs,
            duplicateTrackIDs: report.duplicatesByHash,
            undecodable: report.undecodable.map { (url: $0.0, reason: $0.1) }
        )
        XCTAssertTrue(summary.hasFailures)
        XCTAssertTrue(
            summary.failureLines.contains { $0.hasPrefix("notes.txt:") },
            "\(summary.failureLines)"
        )
        let count: Int = try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0
        }
        XCTAssertEqual(count, 1)
    }

    func testDuplicateContentSkippedOnExplicitImport() throws {
        let (importer, store, root) = try makeImporter()
        let a = try copyFixture("tone.wav", into: root.appendingPathComponent("one", isDirectory: true))
        let b = try copyFixture("tone.wav", into: root.appendingPathComponent("two", isDirectory: true))

        let report = importer.importBatch(at: [a, b], mode: .reference)
        XCTAssertEqual(report.importedTrackIDs.count, 1)
        XCTAssertEqual(report.duplicatesByHash, report.importedTrackIDs)

        let summary = ImportSummary(
            importedTrackIDs: report.importedTrackIDs,
            duplicateTrackIDs: report.duplicatesByHash,
            undecodable: report.undecodable.map { (url: $0.0, reason: $0.1) }
        )
        XCTAssertEqual(summary.importedTrackIDs.count, 1)
        XCTAssertEqual(summary.duplicateTrackIDs.count, 1)
        XCTAssertFalse(summary.hasFailures)
        let count: Int = try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0
        }
        XCTAssertEqual(count, 1)
    }

    // MARK: - Embedded BPM tag

    func testParseBPMTagAcceptsNumbersAndRejectsGarbage() {
        XCTAssertEqual(Importer.parseBPMTag("128"), 128)
        XCTAssertEqual(Importer.parseBPMTag(" 128.5 "), 128.5)
        XCTAssertNil(Importer.parseBPMTag(nil))
        XCTAssertNil(Importer.parseBPMTag(""))
        XCTAssertNil(Importer.parseBPMTag("128 BPM"))
        XCTAssertNil(Importer.parseBPMTag("garbage"))
        XCTAssertNil(Importer.parseBPMTag("0"))
        XCTAssertNil(Importer.parseBPMTag("-120"))
    }

    // MARK: - Batch import and reconciliation surfaces

    func testImportBatchReportsImportedAndNamesFailures() throws {
        let (importer, store, root) = try makeImporter()
        let sources = root.appendingPathComponent("ui-import", isDirectory: true)
        let wav = try copyFixture("tone.wav", into: sources)
        let garbage = sources.appendingPathComponent("garbage.mp3")
        try Data([0x00, 0x01, 0x02, 0x03, 0x04]).write(to: garbage)

        let report = importer.importBatch(at: [wav, garbage], mode: .copyDefault)
        XCTAssertEqual(report.importedTrackIDs.count, 1)
        XCTAssertEqual(report.undecodable.count, 1)
        XCTAssertEqual(report.undecodable.first?.0.lastPathComponent, "garbage.mp3")

        let summary = ImportSummary(
            importedTrackIDs: report.importedTrackIDs,
            duplicateTrackIDs: report.duplicatesByHash,
            undecodable: report.undecodable.map { (url: $0.0, reason: $0.1) }
        )
        XCTAssertFalse(summary.failureLines.isEmpty)
        XCTAssertTrue(summary.failureLines[0].hasPrefix("garbage.mp3:"))

        let count: Int = try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? -1
        }
        XCTAssertEqual(count, 1)
    }

    func testReconcileFlagsMissingTrackAndPersistsStatus() throws {
        let (importer, store, root) = try makeImporter()
        let directory = root.appendingPathComponent("reconcile", isDirectory: true)
        let file = try copyFixture("tone.aiff", into: directory)
        let track = try importer.importFile(at: file, mode: .reference)

        try FileManager.default.removeItem(at: file)
        let report = try importer.reconcile()

        XCTAssertEqual(report.missing.count, 1)
        guard case let .missing(trackID, name)? = report.missing.first else {
            return XCTFail("expected .missing(trackID:name:)")
        }
        XCTAssertEqual(trackID, track.id)
        XCTAssertFalse(name.isEmpty)
        let status: String? = try store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT status FROM track WHERE id = ?",
                arguments: [track.id.uuidString]
            )
        }
        XCTAssertEqual(status, "missing", "UI rows follow persisted status")
    }

    func testImportingIdenticalContentAfterDeleteRevivesTrackIDAndPreservesSegments() throws {
        let (importer, store, root) = try makeImporter()
        let repository = LibraryRepository(store: store, libraryRoot: root)
        let source = try copyFixture("tone.wav", into: root.appendingPathComponent("original", isDirectory: true))
        let track = try importer.importFile(at: source, mode: .copyDefault)
        try repository.updateTrackMetadata(
            id: track.id,
            title: "Custom Title",
            artist: "Custom Artist",
            genre: "Custom Genre"
        )
        let duration = Double(track.durationFrames) / track.sampleRate
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: 0,
            endSeconds: duration / 2,
            name: "Build",
            tag: .build
        )
        try repository.saveSegments(trackID: track.id, segments: [segment])
        try repository.markTrackDeleted(id: track.id)

        let replacement = try copyFixture(
            "tone.wav",
            into: root.appendingPathComponent("replacement", isDirectory: true)
        )
        let report = importer.importBatch(at: [replacement], mode: .copyDefault)

        XCTAssertEqual(report.revivedTrackIDs, [track.id])
        XCTAssertEqual(report.importedTrackIDs, [])
        XCTAssertEqual(report.duplicatesByHash, [])

        let revived = try XCTUnwrap(try repository.loadTrack(id: track.id))
        XCTAssertEqual(revived.id, track.id)
        XCTAssertEqual(revived.status, .present)
        XCTAssertNil(revived.deletedAt)
        XCTAssertNil(revived.missingSince)
        XCTAssertEqual(revived.title, "Custom Title")
        XCTAssertEqual(revived.artist, "Custom Artist")
        XCTAssertEqual(revived.genre, "Custom Genre")
        XCTAssertEqual(revived.contentSHA256, track.contentSHA256)
        XCTAssertEqual(try repository.loadSegments(trackID: track.id), [segment])
        let trackCount: Int = try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") ?? 0
        }
        XCTAssertEqual(trackCount, 1)
    }

    func testRelinkRejectsDifferentContentHash() throws {
        let (importer, store, root) = try makeImporter()
        let repository = LibraryRepository(store: store, libraryRoot: root)
        let source = try copyFixture("tone.wav", into: root.appendingPathComponent("relink-src", isDirectory: true))
        let track = try importer.importFile(at: source, mode: .reference)
        try repository.markTrackDeleted(id: track.id)

        let different = try copyFixture("tone.aiff", into: root.appendingPathComponent("relink-other", isDirectory: true))
        XCTAssertThrowsError(try importer.relink(trackID: track.id, to: different, mode: .reference)) { error in
            guard case RelinkError.contentHashMismatch(let trackID, _, _) = error else {
                return XCTFail("expected contentHashMismatch, got \(error)")
            }
            XCTAssertEqual(trackID, track.id)
        }

        let unchanged = try XCTUnwrap(try repository.loadTrack(id: track.id))
        XCTAssertEqual(unchanged.status, .deleted)
        XCTAssertEqual(unchanged.sourcePath.standardizedFileURL, source.standardizedFileURL)
    }

    func testReconcileSkipsDeletedTracks() throws {
        let (importer, store, root) = try makeImporter()
        let repository = LibraryRepository(store: store, libraryRoot: root)
        let source = try copyFixture("tone.aiff", into: root.appendingPathComponent("deleted", isDirectory: true))
        let track = try importer.importFile(at: source, mode: .reference)
        try repository.markTrackDeleted(id: track.id)
        try FileManager.default.removeItem(at: source)

        let report = try importer.reconcile()
        XCTAssertTrue(report.results.isEmpty)
        XCTAssertEqual(try repository.loadTrack(id: track.id)?.status, .deleted)
    }

    func testScanImportPolicyNeverRevivesDeletedTrack() throws {
        let (importer, store, root) = try makeImporter()
        let repository = LibraryRepository(store: store, libraryRoot: root)
        let source = try copyFixture(
            "tone.wav",
            into: root.appendingPathComponent("deleted-policy", isDirectory: true)
        )
        let track = try importer.importFile(at: source, mode: .reference)
        try repository.markTrackDeleted(id: track.id)

        let scanReport = importer.importBatch(
            at: [source],
            mode: .reference,
            allowDeletedRevival: false
        )
        XCTAssertTrue(scanReport.importedTrackIDs.isEmpty)
        XCTAssertTrue(scanReport.revivedTrackIDs.isEmpty)
        XCTAssertTrue(scanReport.duplicatesByHash.isEmpty)
        XCTAssertEqual(try repository.loadTrack(id: track.id)?.status, .deleted)

        let explicitReport = importer.importBatch(
            at: [source],
            mode: .reference,
            allowDeletedRevival: true
        )
        XCTAssertEqual(explicitReport.revivedTrackIDs, [track.id])
        XCTAssertEqual(try repository.loadTrack(id: track.id)?.status, .present)
    }
}
