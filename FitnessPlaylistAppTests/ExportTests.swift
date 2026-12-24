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

    private func beatRows(in store: LibraryStore, contentSHA256: String) throws -> [String] {
        try store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT analyzer_version, time_seconds, is_downbeat FROM beat
                WHERE content_sha256 = ? ORDER BY analyzer_version, time_seconds
                """,
                arguments: [contentSHA256]
            ).map { row in
                let version: String = row["analyzer_version"]
                let time: Double = row["time_seconds"]
                let downbeat: Int64 = row["is_downbeat"]
                return "\(version)|\(time)|\(downbeat)"
            }
        }
    }

    private func trackRow(
        in store: LibraryStore,
        id: UUID
    ) throws -> (storageMode: String, sourcePath: String, fileRelPath: String?)? {
        try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT storage_mode, source_path, file_rel_path FROM track WHERE id = ?",
                arguments: [id.uuidString]
            ) else { return nil }
            let storageMode: String = row["storage_mode"]
            let sourcePath: String = row["source_path"]
            let fileRelPath: String? = row["file_rel_path"]
            return (storageMode, sourcePath, fileRelPath)
        }
    }

    private func makeExportedFixture() throws -> (
        environment: Environment,
        managed: Track,
        reference: Track,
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

        let bundleURL = makeBundleURL()
        let summary = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)
        return (environment, managed, reference, bundleURL, summary)
    }

    // MARK: - Tests

    func testBundleRoundTripRestoresWithoutReanalysis() throws {
        let fixture = try makeExportedFixture()
        let source = fixture.environment
        let sourceAnalyses = try analysisSnapshot(in: source.store)
        let sourceBeats = try beatRows(
            in: source.store,
            contentSHA256: fixture.managed.contentSHA256
        )
        XCTAssertEqual(fixture.summary.exportedTrackCount, 2)
        XCTAssertTrue(fixture.summary.missingReport.isEmpty)

        let manifest = try ExportManifest.load(
            from: fixture.bundleURL.appendingPathComponent("manifest.json")
        )
        XCTAssertEqual(manifest.schemaVersion, 5)
        XCTAssertEqual(manifest.schemaVersion, LibraryStore.schemaVersion)
        XCTAssertEqual(manifest.playlists, [])
        XCTAssertEqual(manifest.itemCount, 0)
        XCTAssertEqual(manifest.cutIDs, [])
        XCTAssertEqual(
            Set(manifest.analysisKeys.map(\.contentSHA256)),
            Set([fixture.managed.contentSHA256, fixture.reference.contentSHA256])
        )
        XCTAssertEqual(manifest.analysisKeys.count, 2)
        XCTAssertEqual(manifest.beatCount, 2)
        XCTAssertEqual(manifest.trackSegmentCount, 0)
        XCTAssertEqual(manifest.playlistCueCount, 0)
        XCTAssertEqual(manifest.playlistEditCount, 0)
        XCTAssertEqual(manifest.joins, [])
        XCTAssertEqual(manifest.sourceFolderCount, 0)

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
        XCTAssertEqual(summary.restoredPlaylistCount, 0)
        XCTAssertEqual(summary.restoredCutCount, 0)
        XCTAssertEqual(summary.restoredAnalysisCount, 2)
        XCTAssertEqual(summary.restoredBeatCount, 2)
        XCTAssertEqual(summary.restoredSegmentCount, 0)
        XCTAssertEqual(summary.restoredCueCount, 0)
        XCTAssertEqual(summary.restoredEditCount, 0)
        XCTAssertEqual(summary.restoredSourceFolderCount, 0)

        let databaseURL = try XCTUnwrap(summary.databaseURL)
        let targetStore = try LibraryStore(path: databaseURL)

        XCTAssertEqual(try rowCount("track", in: targetStore), 2)
        let restoredManaged = try XCTUnwrap(try trackRow(in: targetStore, id: fixture.managed.id))
        XCTAssertEqual(restoredManaged.storageMode, "copy")
        let copiedRelPath = try XCTUnwrap(restoredManaged.fileRelPath)
        let copiedURL = targetRoot.appendingPathComponent(copiedRelPath)
        XCTAssertTrue(copiedURL.path.hasPrefix(targetRoot.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))
        XCTAssertEqual(
            try FileIdentity.hashContents(of: copiedURL),
            fixture.managed.contentSHA256
        )

        let restoredReference = try XCTUnwrap(try trackRow(in: targetStore, id: fixture.reference.id))
        XCTAssertEqual(restoredReference.storageMode, "reference")
        XCTAssertEqual(
            URL(fileURLWithPath: restoredReference.sourcePath).standardizedFileURL,
            fixture.reference.sourcePath.standardizedFileURL
        )

        XCTAssertEqual(try analysisSnapshot(in: targetStore), sourceAnalyses)
        XCTAssertEqual(
            try beatRows(in: targetStore, contentSHA256: fixture.managed.contentSHA256),
            sourceBeats
        )

        // The manifest inventory matches what the restored database holds.
        XCTAssertEqual(try rowCount("playlist", in: targetStore), manifest.playlists.count)
        XCTAssertEqual(try rowCount("playlist_entry", in: targetStore), manifest.itemCount)
        XCTAssertEqual(
            try rowCount("playlist_edit", in: targetStore),
            manifest.playlistEditCount
        )
        XCTAssertEqual(
            try rowCount("track_segment", in: targetStore),
            manifest.trackSegmentCount
        )
        XCTAssertEqual(
            try rowCount("playlist_cue", in: targetStore),
            manifest.playlistCueCount
        )
        XCTAssertEqual(
            try rowCount("source_folder", in: targetStore),
            manifest.sourceFolderCount
        )
        XCTAssertEqual(try rowCount("audio_analysis", in: targetStore), manifest.analysisKeys.count)
        XCTAssertEqual(try rowCount("beat", in: targetStore), manifest.beatCount)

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
        let restored = try XCTUnwrap(try trackRow(in: targetStore, id: reference.id))
        XCTAssertEqual(restored.storageMode, "reference")
        XCTAssertEqual(
            URL(fileURLWithPath: restored.sourcePath).standardizedFileURL,
            reference.sourcePath.standardizedFileURL
        )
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
            "trackSegmentCount", "playlistCueCount", "playlistEditCount",
            "joins", "sourceFolderCount"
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
        XCTAssertEqual(manifest.trackSegmentCount, 0)
        XCTAssertEqual(manifest.playlistCueCount, 0)
        XCTAssertEqual(manifest.playlistEditCount, 0)
        XCTAssertEqual(manifest.joins, [])
        XCTAssertEqual(manifest.sourceFolderCount, 0)
    }

    // MARK: - New workspace schema inventory and round-trip

    private struct WorkspaceFixture {
        let environment: Environment
        let track: Track
        let playlist: Playlist
        let entries: [PlaylistEntry]
        let cues: [PlaylistCue]
        let edits: [PlaylistEdit]
        let segments: [TrackSegment]
        let sourceFolder: SourceFolder
        let snapshot: PlaylistSnapshot
    }

    private func makeWorkspaceFixture() throws -> WorkspaceFixture {
        let environment = try makeEnvironment(label: "Workspace")
        let track = try importTrack("tone.wav", mode: .copyDefault, into: environment)
        let libraryRepository = LibraryRepository(
            store: environment.store,
            libraryRoot: environment.root
        )
        let playlistRepository = PlaylistRepository(store: environment.store)

        let playlist = try playlistRepository.createPlaylist(name: "Spin")
        try playlistRepository.setAutoNormalize(playlistID: playlist.id, enabled: false)
        let storedPlaylist = try XCTUnwrap(
            try playlistRepository.loadPlaylist(id: playlist.id)
        )

        let entries = [
            PlaylistEntry(
                id: UUID(),
                playlistID: playlist.id,
                trackID: track.id,
                role: .walkIn,
                position: 0,
                titleOverride: "Warmup",
                subtitle: "Easy",
                brief: "Start",
                join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
            ),
            PlaylistEntry(
                id: UUID(),
                playlistID: playlist.id,
                trackID: track.id,
                role: .main,
                position: 1,
                titleOverride: nil,
                subtitle: "Build",
                brief: "Go",
                join: Join(mode: .crossfade, outSeconds: 1.5, inSeconds: 1.5, beatSnap: true)
            ),
            PlaylistEntry(
                id: UUID(),
                playlistID: playlist.id,
                trackID: track.id,
                role: .main,
                position: 2,
                titleOverride: "Peak",
                subtitle: "Push",
                brief: "Final",
                join: Join(mode: .fadeOutIn, outSeconds: 0.5, inSeconds: 0.75, beatSnap: false)
            ),
            PlaylistEntry(
                id: UUID(),
                playlistID: playlist.id,
                trackID: track.id,
                role: .walkOut,
                position: 3,
                titleOverride: nil,
                subtitle: "Cool",
                brief: "End",
                join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
            )
        ]

        let cues = [
            PlaylistCue(
                id: UUID(),
                playlistID: playlist.id,
                entryID: entries[1].id,
                startSeconds: 0.05,
                endSeconds: nil,
                text: "Drop",
                tag: .drop
            ),
            PlaylistCue(
                id: UUID(),
                playlistID: playlist.id,
                entryID: entries[2].id,
                startSeconds: 0.02,
                endSeconds: 0.12,
                text: "Push",
                tag: .build
            )
        ]

        let edits = [
            PlaylistEdit(
                id: UUID(),
                playlistID: playlist.id,
                entryID: entries[1].id,
                kind: .hardCut,
                startSeconds: 0.04,
                endSeconds: 0.08,
                gainDB: 0
            ),
            PlaylistEdit(
                id: UUID(),
                playlistID: playlist.id,
                entryID: entries[2].id,
                kind: .level,
                startSeconds: 0.02,
                endSeconds: 0.12,
                gainDB: -3
            )
        ]

        let segments = [
            TrackSegment(
                id: UUID(),
                trackID: track.id,
                startSeconds: 0.02,
                endSeconds: 0.10,
                name: "Build",
                tag: .build
            ),
            TrackSegment(
                id: UUID(),
                trackID: track.id,
                startSeconds: 0.10,
                endSeconds: 0.20,
                name: "Drop",
                tag: .drop
            )
        ]

        try playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: storedPlaylist,
                entries: entries,
                cues: cues,
                edits: edits,
                segmentsByTrack: [track.id: segments]
            )
        )

        let folderURL = environment.root.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let sourceFolder = try libraryRepository.addSourceFolder(
            url: folderURL,
            mode: .reference
        )
        let snapshot = try playlistRepository.loadSnapshot(playlistID: playlist.id)

        return WorkspaceFixture(
            environment: environment,
            track: track,
            playlist: storedPlaylist,
            entries: entries,
            cues: cues,
            edits: edits,
            segments: segments,
            sourceFolder: sourceFolder,
            snapshot: snapshot
        )
    }

    func testExportManifestSchemaVersion5CountsNewEntities() throws {
        let fixture = try makeWorkspaceFixture()
        let bundleURL = makeBundleURL()
        _ = try ExportBundle(
            store: fixture.environment.store,
            libraryRoot: fixture.environment.root
        ).export(to: bundleURL)

        let manifest = try ExportManifest.load(
            from: bundleURL.appendingPathComponent("manifest.json")
        )

        XCTAssertEqual(manifest.schemaVersion, 5)
        XCTAssertEqual(manifest.trackSegmentCount, fixture.segments.count)
        XCTAssertEqual(manifest.playlistCueCount, fixture.cues.count)
        XCTAssertEqual(manifest.playlistEditCount, fixture.edits.count)
        XCTAssertEqual(manifest.cutIDs.count, 1)
        XCTAssertEqual(manifest.itemCount, fixture.entries.count)
        XCTAssertEqual(manifest.sourceFolderCount, 1)
        XCTAssertEqual(manifest.joins.count, fixture.entries.count)
        XCTAssertEqual(manifest.playlists.count, 1)
        XCTAssertEqual(manifest.playlists.first?.id, fixture.playlist.id)
        XCTAssertEqual(manifest.playlists.first?.autoNormalize, false)

        let joins = Dictionary(
            uniqueKeysWithValues: manifest.joins.map { ($0.entryID, $0) }
        )
        for entry in fixture.entries {
            let join = try XCTUnwrap(joins[entry.id])
            XCTAssertEqual(join.playlistID, entry.playlistID)
            XCTAssertEqual(join.mode, entry.join.mode.rawValue)
            XCTAssertEqual(join.outSeconds, entry.join.outSeconds, accuracy: 1e-9)
            XCTAssertEqual(join.inSeconds, entry.join.inSeconds, accuracy: 1e-9)
            XCTAssertEqual(join.beatSnap, entry.join.beatSnap)
        }
    }

    func testExportBundleRoundTripsNewWorkspaceTables() throws {
        let fixture = try makeWorkspaceFixture()
        let bundleURL = makeBundleURL()
        let exportSummary = try ExportBundle(
            store: fixture.environment.store,
            libraryRoot: fixture.environment.root
        ).export(to: bundleURL)
        XCTAssertEqual(exportSummary.exportedTrackCount, 1)

        let targetRoot = try makeTargetRoot()
        let importSummary = try ExportBundle.importBundle(
            at: bundleURL,
            into: targetRoot
        )
        XCTAssertTrue(importSummary.databaseInstalled)
        XCTAssertTrue(importSummary.managedAudioFailures.isEmpty)
        XCTAssertEqual(importSummary.restoredPlaylistCount, 1)
        XCTAssertEqual(importSummary.restoredSegmentCount, fixture.segments.count)
        XCTAssertEqual(importSummary.restoredCueCount, fixture.cues.count)
        XCTAssertEqual(importSummary.restoredEditCount, fixture.edits.count)
        XCTAssertEqual(importSummary.restoredSourceFolderCount, 1)

        let databaseURL = try XCTUnwrap(importSummary.databaseURL)
        let targetStore = try LibraryStore(path: databaseURL)
        let targetPlaylistRepository = PlaylistRepository(store: targetStore)
        let restored = try targetPlaylistRepository.loadSnapshot(
            playlistID: fixture.playlist.id
        )

        XCTAssertEqual(restored.playlist.id, fixture.playlist.id)
        XCTAssertEqual(restored.playlist.name, fixture.playlist.name)
        XCTAssertFalse(restored.playlist.autoNormalize)
        XCTAssertEqual(restored.entries, fixture.entries)
        XCTAssertEqual(
            restored.cues.sorted { $0.id.uuidString < $1.id.uuidString },
            fixture.cues.sorted { $0.id.uuidString < $1.id.uuidString }
        )
        XCTAssertEqual(
            restored.edits.sorted { $0.id.uuidString < $1.id.uuidString },
            fixture.edits.sorted { $0.id.uuidString < $1.id.uuidString }
        )
        XCTAssertEqual(
            restored.segmentsByTrack[fixture.track.id]?.sorted {
                $0.id.uuidString < $1.id.uuidString
            },
            fixture.segments.sorted { $0.id.uuidString < $1.id.uuidString }
        )
        XCTAssertEqual(restored, fixture.snapshot)

        let targetLibraryRepository = LibraryRepository(
            store: targetStore,
            libraryRoot: targetRoot
        )
        let restoredFolders = try targetLibraryRepository.loadSourceFolders()
        XCTAssertEqual(restoredFolders.count, 1)
        XCTAssertEqual(restoredFolders.first?.id, fixture.sourceFolder.id)
        XCTAssertEqual(
            restoredFolders.first?.path.standardizedFileURL,
            fixture.sourceFolder.path.standardizedFileURL
        )
        XCTAssertEqual(restoredFolders.first?.mode, fixture.sourceFolder.mode)
    }

    func testTombstoneSurvivesExportImport() throws {
        let environment = try makeEnvironment(label: "Tombstone")
        let track = try importTrack("tone.wav", mode: .copyDefault, into: environment)
        let libraryRepository = LibraryRepository(
            store: environment.store,
            libraryRoot: environment.root
        )
        let playlistRepository = PlaylistRepository(store: environment.store)
        let playlist = try playlistRepository.createPlaylist(name: "Tombstone Class")
        let entry = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: track.id,
            role: .main,
            position: 0,
            titleOverride: "Saved title",
            subtitle: "Saved subtitle",
            brief: "Saved brief",
            join: Join(mode: .crossfade, outSeconds: 1, inSeconds: 1, beatSnap: true)
        )
        let cue = PlaylistCue(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            startSeconds: 0.05,
            endSeconds: nil,
            text: "Keep cue",
            tag: .drop
        )
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: entry.id,
            kind: .hardCut,
            startSeconds: 0.04,
            endSeconds: 0.08,
            gainDB: 0
        )
        try playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [entry],
                cues: [cue],
                edits: [cut],
                segmentsByTrack: [:]
            )
        )
        try MainActor.assumeIsolated {
            let library = LibraryViewModel(
                store: environment.store,
                repository: libraryRepository,
                playlistRepository: playlistRepository,
                importer: environment.importer,
                trashHandler: { try FileManager.default.removeItem(at: $0) }
            )
            library.selection = [track.id]
            library.deleteSelection()
            library.confirmDeleteSelection()
        }
        let deletedTrack = try XCTUnwrap(try libraryRepository.loadTrack(id: track.id))
        XCTAssertEqual(deletedTrack.status, .deleted)
        if case let .managedCopy(managedURL) = deletedTrack.storageMode {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: managedURL.path),
                "deleting through the Library trashes the managed copy"
            )
        } else {
            XCTFail("expected managed copy")
        }

        let bundleURL = makeBundleURL()
        let exportSummary = try ExportBundle(
            store: environment.store,
            libraryRoot: environment.root
        ).export(to: bundleURL)
        XCTAssertEqual(exportSummary.exportedTrackCount, 1)
        let manifest = try ExportManifest.load(
            from: bundleURL.appendingPathComponent("manifest.json")
        )
        let manifestTrack = try XCTUnwrap(manifest.tracks.first { $0.id == track.id })
        XCTAssertEqual(manifestTrack.status, .deleted)

        let targetRoot = try makeTargetRoot()
        let importSummary = try ExportBundle.importBundle(
            at: bundleURL,
            into: targetRoot
        )
        XCTAssertTrue(importSummary.databaseInstalled)
        XCTAssertTrue(importSummary.managedAudioFailures.isEmpty)

        let targetStore = try LibraryStore(path: try XCTUnwrap(importSummary.databaseURL))
        let targetLibraryRepository = LibraryRepository(
            store: targetStore,
            libraryRoot: targetRoot
        )
        let restoredTrack = try XCTUnwrap(try targetLibraryRepository.loadTrack(id: track.id))
        XCTAssertEqual(restoredTrack.status, .deleted)
        XCTAssertNotNil(restoredTrack.deletedAt)

        let restored = try PlaylistRepository(store: targetStore).loadSnapshot(
            playlistID: playlist.id
        )
        XCTAssertEqual(restored.entries, [entry])
        XCTAssertEqual(restored.cues, [cue])
        XCTAssertEqual(restored.edits, [cut])
    }

    func testMissingManagedAudioForPresentTrackStillBlocksImport() throws {
        let environment = try makeEnvironment(label: "PresentMissingAudio")
        let track = try importTrack("tone.wav", mode: .copyDefault, into: environment)
        let bundleURL = makeBundleURL()
        _ = try ExportBundle(store: environment.store, libraryRoot: environment.root)
            .export(to: bundleURL)
        let manifest = try ExportManifest.load(
            from: bundleURL.appendingPathComponent("manifest.json")
        )
        let manifestTrack = try XCTUnwrap(manifest.tracks.first { $0.id == track.id })
        XCTAssertEqual(manifestTrack.status, .present)
        let relativePath = try XCTUnwrap(manifestTrack.relativePath)
        try FileManager.default.removeItem(
            at: bundleURL.appendingPathComponent(relativePath)
        )

        let targetRoot = try makeTargetRoot()
        let summary = try ExportBundle.importBundle(at: bundleURL, into: targetRoot)

        XCTAssertFalse(summary.databaseInstalled)
        XCTAssertEqual(summary.managedAudioFailures.map(\.trackID), [track.id])
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: targetRoot.appendingPathComponent("Library.sqlite").path
            )
        )
    }

    func testLegacyManifestTrackDefaultsToPresent() throws {
        let data = Data(
            """
            {
              "schemaVersion": 5,
              "exportedAt": "2026-12-25T00:00:00Z",
              "tracks": [{
                "id": "00000000-0000-0000-0000-000000000001",
                "contentSHA256": "abc",
                "storageMode": "managedCopy",
                "title": "Legacy",
                "artist": "",
                "durationFrames": 100,
                "sampleRate": 100,
                "channelCount": 1
              }]
            }
            """.utf8
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(ExportManifest.self, from: data)
        XCTAssertEqual(manifest.tracks.first?.status, .present)
    }
}
