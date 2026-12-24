import XCTest
import AVFoundation
import CoreGraphics
import GRDB
import ImageIO
@testable import FitnessPlaylistApp

final class ExportTests: XCTestCase {
    // MARK: - Fixtures

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let repository: BuildRepository
        let root: URL
    }

    private func makeEnvironment(label: String = "Source") throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistExport\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: root),
            repository: BuildRepository(store: store, libraryRoot: root),
            root: root
        )
    }

    private func makeTargetRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistExportTarget-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func makeBundleURL() -> URL {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistBundles-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: parent) }
        return parent
            .appendingPathComponent("MyLibrary", isDirectory: true)
            .appendingPathExtension("fitnesslibrary")
    }

    @discardableResult
    private func importTrack(
        _ fixture: String,
        mode: StorageModeChoice,
        into environment: Environment
    ) throws -> Track {
        let directory = environment.root.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(fixture)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(
                at: fixturesDirectory.appendingPathComponent(fixture),
                to: destination
            )
        }
        return try environment.importer.importFile(at: destination, mode: mode)
    }

    private func makeSolidJPEGData(width: Int, height: Int) -> Data {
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
                "public.jpeg" as CFString,
                1,
                nil
              ) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return output as Data
    }

    // MARK: - Analysis test doubles (count detector calls, never production code)

    private final class CallRecorder {
        private let lock = NSLock()
        private var bpmCount = 0
        private var loudnessCount = 0

        var bpmCalls: Int {
            lock.lock()
            defer { lock.unlock() }
            return bpmCount
        }

        var loudnessCalls: Int {
            lock.lock()
            defer { lock.unlock() }
            return loudnessCount
        }

        func recordBPM() {
            lock.lock()
            bpmCount += 1
            lock.unlock()
        }

        func recordLoudness() {
            lock.lock()
            loudnessCount += 1
            lock.unlock()
        }
    }

    private struct FixtureBPMDetector: BPMDetecting {
        let recorder: CallRecorder
        var analyzerVersion: String = "fixture-bpm-v1"

        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {
            recorder.recordBPM()
        }

        func finish() throws -> BPMResult {
            BPMResult(
                beats: [Beat(timeSeconds: 0.25, isDownbeat: true)],
                bpmDetected: 128,
                confidence: .high,
                octaveAmbiguous: false
            )
        }
    }

    private struct FixtureLoudnessMeasurer: LoudnessMeasuring {
        let recorder: CallRecorder
        var analyzerVersion: String = "fixture-loudness-v1"

        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {
            recorder.recordLoudness()
        }

        func finish() throws -> LoudnessResult {
            LoudnessResult(integratedLUFS: -14, truePeakDBTP: -1)
        }
    }

    private func makeQueue(_ store: LibraryStore, root: URL, recorder: CallRecorder) -> AnalysisQueue {
        AnalysisQueue(
            store: store,
            libraryRoot: root,
            analyzerVersion: "fixture-v1",
            bpmDetectorFactory: { FixtureBPMDetector(recorder: recorder) },
            loudnessMeasurerFactory: { FixtureLoudnessMeasurer(recorder: recorder) }
        )
    }

    // MARK: - Snapshot helpers

    private func analysisSnapshot(in store: LibraryStore) throws -> [String] {
        try store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT content_sha256, analyzer_version, bpm_detected, bpm_effective,
                       bpm_state, integrated_lufs, true_peak_dbtp, applied_gain_db
                FROM audio_analysis ORDER BY content_sha256
                """
            ).map { row in
                let bpmDetected: Double? = row["bpm_detected"]
                let bpmEffective: Double? = row["bpm_effective"]
                let lufs: Double? = row["integrated_lufs"]
                let peak: Double? = row["true_peak_dbtp"]
                let gain: Double? = row["applied_gain_db"]
                let hash: String = row["content_sha256"]
                let version: String = row["analyzer_version"]
                let state: String = row["bpm_state"]
                return [
                    hash,
                    version,
                    String(bpmDetected ?? -1),
                    String(bpmEffective ?? -1),
                    state,
                    String(lufs ?? -999),
                    String(peak ?? -999),
                    String(gain ?? -999)
                ].joined(separator: "|")
            }
        }
    }

    private func rowCount(_ table: String, in store: LibraryStore) throws -> Int {
        try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
        }
    }

    private func makeExportedFixture() throws -> (
        environment: Environment,
        managed: Track,
        reference: Track,
        playlist: Playlist,
        cut: Cut,
        bundleURL: URL,
        summary: ExportSummary
    ) {
        let environment = try makeEnvironment()
        let managed = try importTrack("tone.wav", mode: .copyDefault, into: environment)
        let reference = try importTrack("tone.aiff", mode: .reference, into: environment)

        // Give the managed track artwork so the artwork layout is exercised.
        let artworkDirectory = environment.root.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
        try makeSolidJPEGData(width: 48, height: 48).write(
            to: artworkDirectory.appendingPathComponent("\(managed.contentSHA256).jpg")
        )

        let recorder = CallRecorder()
        let queue = makeQueue(environment.store, root: environment.root, recorder: recorder)
        queue.enqueue(trackIDs: [managed.id, reference.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let playlist = Playlist(
            id: UUID(),
            kind: .class,
            name: "Export Round Trip",
            notes: "keep every row",
            templateID: nil,
            version: 1,
            createdAt: Date(timeIntervalSince1970: 1_000),
            updatedAt: Date(timeIntervalSince1970: 2_000)
        )
        try environment.repository.insertPlaylist(playlist)

        let cut = Cut(
            id: UUID(),
            inFrame: 100,
            outFrame: 1_000,
            fadeInSeconds: 2,
            fadeOutSeconds: 3
        )
        try environment.repository.insertCut(cut, trackID: managed.id)
        try environment.repository.addTrack(
            playlistID: playlist.id,
            trackID: managed.id,
            cutID: cut.id,
            transitionOutSeconds: 4,
            at: nil
        )
        let item = try XCTUnwrap(
            try environment.repository.loadItems(playlistID: playlist.id).first
        )
        try environment.repository.updateSongDetail(
            playlistID: playlist.id,
            itemID: item.id,
            titleOverride: "Managed Override",
            subtitle: "Managed Subtitle",
            brief: "Managed Brief"
        )
        try environment.repository.addSongSection(
            playlistID: playlist.id,
            itemID: item.id,
            startSeconds: 0.02,
            endSeconds: 0.08,
            tag: .build,
            note: "build"
        )
        try environment.repository.addSongSection(
            playlistID: playlist.id,
            itemID: item.id,
            startSeconds: 0.18,
            endSeconds: nil,
            tag: .drop,
            note: "hit"
        )

        let bundleURL = makeBundleURL()
        let summary = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)
        return (environment, managed, reference, playlist, cut, bundleURL, summary)
    }

    // MARK: - Tests

    func testBundleRoundTripRestoresWithoutReanalysis() throws {
        let fixture = try makeExportedFixture()
        let source = fixture.environment
        let sourceAnalyses = try analysisSnapshot(in: source.store)
        let sourceBeats = try source.repository.loadLatestBeats(
            contentSHA256: fixture.managed.contentSHA256
        )
        XCTAssertEqual(fixture.summary.exportedTrackCount, 2)
        XCTAssertTrue(fixture.summary.missingReport.isEmpty)

        let manifest = try ExportManifest.load(
            from: fixture.bundleURL.appendingPathComponent("manifest.json")
        )
        XCTAssertEqual(
            manifest.playlists,
            [ManifestPlaylist(
                id: fixture.playlist.id,
                name: fixture.playlist.name,
                notes: fixture.playlist.notes
            )]
        )
        XCTAssertEqual(manifest.itemCount, 1)
        XCTAssertEqual(manifest.cutIDs, [fixture.cut.id.uuidString])
        XCTAssertEqual(
            Set(manifest.analysisKeys.map(\.contentSHA256)),
            Set([fixture.managed.contentSHA256, fixture.reference.contentSHA256])
        )
        XCTAssertEqual(manifest.analysisKeys.count, 2)
        XCTAssertEqual(manifest.beatCount, 2)
        XCTAssertEqual(manifest.songDetailCount, 1)
        XCTAssertEqual(manifest.songSectionCount, 2)

        let audioRoot = fixture.bundleURL.appendingPathComponent("Audio", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioRoot.path))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: fixture.bundleURL.appendingPathComponent("library.sqlite").path
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: fixture.bundleURL.appendingPathComponent("manifest.json").path
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: fixture.bundleURL
                    .appendingPathComponent("Artwork", isDirectory: true)
                    .appendingPathComponent("\(fixture.managed.contentSHA256).jpg").path
            )
        )

        let targetRoot = try makeTargetRoot()
        let summary = try ExportBundle.importBundle(
            at: fixture.bundleURL,
            into: targetRoot
        )

        XCTAssertTrue(summary.databaseInstalled)
        XCTAssertTrue(summary.managedAudioFailures.isEmpty)
        XCTAssertEqual(summary.restoredTrackCount, 2)
        XCTAssertEqual(summary.restoredPlaylistCount, 1)
        XCTAssertEqual(summary.restoredCutCount, 1)
        XCTAssertEqual(summary.restoredAnalysisCount, 2)
        XCTAssertEqual(summary.restoredBeatCount, 2)

        let databaseURL = try XCTUnwrap(summary.databaseURL)
        let targetStore = try LibraryStore(path: databaseURL)
        let targetRepository = BuildRepository(store: targetStore, libraryRoot: targetRoot)

        let targetTracks = try targetRepository.loadTracks()
        XCTAssertEqual(targetTracks.count, 2)
        let restoredManaged = try XCTUnwrap(targetRepository.loadTrack(id: fixture.managed.id))
        guard case let .managedCopy(copiedURL) = restoredManaged.storageMode else {
            return XCTFail("managed track must stay a managed copy")
        }
        XCTAssertTrue(copiedURL.path.hasPrefix(targetRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))
        XCTAssertEqual(
            try FileIdentity.hashContents(of: copiedURL),
            fixture.managed.contentSHA256
        )

        let restoredReference = try XCTUnwrap(targetRepository.loadTrack(id: fixture.reference.id))
        guard case let .reference(referenceURL) = restoredReference.storageMode else {
            return XCTFail("reference track must stay a reference")
        }
        XCTAssertEqual(referenceURL.standardizedFileURL, fixture.reference.sourcePath.standardizedFileURL)

        XCTAssertEqual(try analysisSnapshot(in: targetStore), sourceAnalyses)
        XCTAssertEqual(
            try targetRepository.loadLatestBeats(contentSHA256: fixture.managed.contentSHA256),
            sourceBeats
        )
        XCTAssertEqual(
            try targetRepository.loadPlaylist(id: fixture.playlist.id),
            try source.repository.loadPlaylist(id: fixture.playlist.id)
        )
        XCTAssertEqual(
            try targetRepository.loadItems(playlistID: fixture.playlist.id),
            try source.repository.loadItems(playlistID: fixture.playlist.id)
        )
        XCTAssertEqual(try targetRepository.loadCut(id: fixture.cut.id), fixture.cut)
        XCTAssertEqual(
            try targetRepository.loadSongDetails(playlistID: fixture.playlist.id),
            try source.repository.loadSongDetails(playlistID: fixture.playlist.id)
        )
        XCTAssertEqual(
            try targetRepository.loadSongSections(playlistID: fixture.playlist.id),
            try source.repository.loadSongSections(playlistID: fixture.playlist.id)
        )

        // The manifest inventory matches what the restored database holds.
        XCTAssertEqual(try rowCount("playlist", in: targetStore), manifest.playlists.count)
        XCTAssertEqual(try rowCount("playlist_item", in: targetStore), manifest.itemCount)
        XCTAssertEqual(try rowCount("cut", in: targetStore), manifest.cutIDs.count)
        XCTAssertEqual(try rowCount("audio_analysis", in: targetStore), manifest.analysisKeys.count)
        XCTAssertEqual(try rowCount("beat", in: targetStore), manifest.beatCount)
        XCTAssertEqual(try rowCount("song_detail", in: targetStore), manifest.songDetailCount)
        XCTAssertEqual(try rowCount("song_section", in: targetStore), manifest.songSectionCount)

        // Zero re-analysis: a stale scan sees the restored rows as fresh.
        let recorder = CallRecorder()
        let queue = makeQueue(targetStore, root: targetRoot, recorder: recorder)
        queue.enqueueStale()
        queue.waitUntilIdle()
        XCTAssertEqual(recorder.bpmCalls, 0)
        XCTAssertEqual(recorder.loudnessCalls, 0)
        XCTAssertEqual(try rowCount("audio_analysis", in: targetStore), 2)
    }

    func testReferenceEntriesExportAsManifestWithMissingReport() throws {
        let environment = try makeEnvironment()
        let reference = try importTrack("tone.aiff", mode: .reference, into: environment)
        try FileManager.default.removeItem(at: reference.sourcePath)

        let bundleURL = makeBundleURL()
        let exportSummary = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)

        XCTAssertEqual(exportSummary.exportedTrackCount, 1)
        XCTAssertEqual(exportSummary.missingReport.count, 1)
        let missing = try XCTUnwrap(exportSummary.missingReport.first)
        XCTAssertEqual(missing.trackID, reference.id)
        XCTAssertEqual(missing.storageMode, .reference)
        XCTAssertEqual(missing.path.standardizedFileURL, reference.sourcePath.standardizedFileURL)

        let manifest = try ExportManifest.load(
            from: bundleURL.appendingPathComponent("manifest.json")
        )
        let entry = try XCTUnwrap(manifest.tracks.first)
        XCTAssertEqual(entry.storageMode, .reference)
        XCTAssertEqual(entry.sourcePath, reference.sourcePath.path)
        XCTAssertNil(entry.relativePath)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: bundleURL.appendingPathComponent("Audio", isDirectory: true).path
            ),
            "reference bytes must never be copied into the bundle"
        )

        let targetRoot = try makeTargetRoot()
        let importSummary = try ExportBundle.importBundle(at: bundleURL, into: targetRoot)
        XCTAssertTrue(importSummary.databaseInstalled)
        XCTAssertEqual(importSummary.restoredTrackCount, 1)
        XCTAssertEqual(importSummary.missingReport.count, 1)
        XCTAssertEqual(importSummary.missingReport.first?.trackID, reference.id)
        XCTAssertTrue(importSummary.managedAudioFailures.isEmpty)

        let targetStore = try LibraryStore(path: try XCTUnwrap(importSummary.databaseURL))
        let restored = try XCTUnwrap(
            BuildRepository(store: targetStore, libraryRoot: targetRoot).loadTrack(id: reference.id)
        )
        guard case let .reference(restoredURL) = restored.storageMode else {
            return XCTFail("reference track must restore as reference")
        }
        XCTAssertEqual(restoredURL.standardizedFileURL, reference.sourcePath.standardizedFileURL)
    }

    func testFutureSchemaVersionRejectedByName() throws {
        let environment = try makeEnvironment()
        _ = try importTrack("tone.wav", mode: .copyDefault, into: environment)

        let bundleURL = makeBundleURL()
        _ = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)

        let manifestURL = bundleURL.appendingPathComponent("manifest.json")
        var manifest = try ExportManifest.load(from: manifestURL)
        manifest.schemaVersion = LibraryStore.schemaVersion + 1
        try manifest.write(to: manifestURL)

        let targetRoot = try makeTargetRoot()
        XCTAssertThrowsError(
            try ExportBundle.importBundle(at: bundleURL, into: targetRoot)
        ) { error in
            guard let bundleError = error as? ExportBundleError,
                  case let .unsupportedSchemaVersion(found, current) = bundleError else {
                return XCTFail("expected .unsupportedSchemaVersion, got \(error)")
            }
            XCTAssertEqual(found, LibraryStore.schemaVersion + 1)
            XCTAssertEqual(current, LibraryStore.schemaVersion)
        }
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: targetRoot.appendingPathComponent("Library.sqlite").path
            )
        )
    }

    func testCorruptedManagedAudioHashBlocksDatabaseInstall() throws {
        let environment = try makeEnvironment()
        _ = try importTrack("tone.wav", mode: .copyDefault, into: environment)

        let bundleURL = makeBundleURL()
        _ = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)

        let manifest = try ExportManifest.load(
            from: bundleURL.appendingPathComponent("manifest.json")
        )
        let entry = try XCTUnwrap(manifest.tracks.first)
        let relativePath = try XCTUnwrap(entry.relativePath)
        let audioURL = bundleURL.appendingPathComponent(relativePath)
        var bytes = try Data(contentsOf: audioURL)
        XCTAssertFalse(bytes.isEmpty)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: audioURL)

        let targetRoot = try makeTargetRoot()
        let summary = try ExportBundle.importBundle(at: bundleURL, into: targetRoot)

        XCTAssertFalse(summary.databaseInstalled)
        XCTAssertEqual(summary.managedAudioFailures.count, 1)
        let failure = try XCTUnwrap(summary.managedAudioFailures.first)
        XCTAssertEqual(failure.relativePath, relativePath)
        XCTAssertEqual(failure.expectedSHA256, entry.contentSHA256)
        XCTAssertNotEqual(failure.actualSHA256, Optional(entry.contentSHA256))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: targetRoot.appendingPathComponent("Library.sqlite").path
            ),
            "a failed verification must never install a half-restored library"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: targetRoot.appendingPathComponent("Audio", isDirectory: true).path
            )
        )
    }

    func testImportRefusesToOverwriteExistingLibraryWithoutOptIn() throws {
        let environment = try makeEnvironment()
        _ = try importTrack("tone.wav", mode: .copyDefault, into: environment)

        let bundleURL = makeBundleURL()
        _ = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)

        let targetRoot = try makeTargetRoot()
        try FileManager.default.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        let existingDatabase = targetRoot.appendingPathComponent("Library.sqlite")
        let sentinel = Data("do-not-overwrite".utf8)
        try sentinel.write(to: existingDatabase)

        XCTAssertThrowsError(
            try ExportBundle.importBundle(at: bundleURL, into: targetRoot)
        ) { error in
            guard let bundleError = error as? ExportBundleError,
                  case let .libraryExists(url) = bundleError else {
                return XCTFail("expected .libraryExists, got \(error)")
            }
            XCTAssertEqual(url.standardizedFileURL, existingDatabase.standardizedFileURL)
        }
        XCTAssertEqual(
            try Data(contentsOf: existingDatabase),
            sentinel,
            "a refused import must leave the live database byte-identical"
        )

        let summary = try ExportBundle.importBundle(
            at: bundleURL,
            into: targetRoot,
            replacingExisting: true
        )
        XCTAssertTrue(summary.databaseInstalled)
        let restored = try LibraryStore(path: existingDatabase)
        XCTAssertEqual(try rowCount("track", in: restored), 1)
    }

    func testUndecodableArtworkBlocksDatabaseInstall() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", mode: .copyDefault, into: environment)
        let artworkDirectory = environment.root.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
        try makeSolidJPEGData(width: 32, height: 32).write(
            to: artworkDirectory.appendingPathComponent("\(track.contentSHA256).jpg")
        )

        let bundleURL = makeBundleURL()
        _ = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)

        let bundleArtwork = bundleURL
            .appendingPathComponent("Artwork", isDirectory: true)
            .appendingPathComponent("\(track.contentSHA256).jpg")
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: bundleArtwork)

        let targetRoot = try makeTargetRoot()
        let summary = try ExportBundle.importBundle(at: bundleURL, into: targetRoot)

        XCTAssertFalse(summary.databaseInstalled)
        XCTAssertEqual(summary.artworkFailures.count, 1)
        XCTAssertEqual(
            summary.artworkFailures.first?.relativePath,
            "Artwork/\(track.contentSHA256).jpg"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: targetRoot.appendingPathComponent("Library.sqlite").path
            )
        )
    }

    func testManifestWithoutInventoryFieldsDecodesWithDefaults() throws {
        let environment = try makeEnvironment()
        let bundleURL = makeBundleURL()
        _ = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)

        let manifestURL = bundleURL.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        var object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        for key in [
            "playlists", "itemCount", "cutIDs", "analysisKeys", "beatCount",
            "songDetailCount", "songSectionCount"
        ] {
            object.removeValue(forKey: key)
        }
        let stripped = try JSONSerialization.data(withJSONObject: object)
        try stripped.write(to: manifestURL)

        let manifest = try ExportManifest.load(from: manifestURL)
        XCTAssertEqual(manifest.playlists, [])
        XCTAssertEqual(manifest.itemCount, 0)
        XCTAssertEqual(manifest.cutIDs, [])
        XCTAssertEqual(manifest.analysisKeys, [])
        XCTAssertEqual(manifest.beatCount, 0)
        XCTAssertEqual(manifest.songDetailCount, 0)
        XCTAssertEqual(manifest.songSectionCount, 0)
    }
}
