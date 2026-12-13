import XCTest
import AVFoundation
import GRDB
@testable import FitnessPlaylistApp

final class AnalysisQueueTests: XCTestCase {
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

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistAnalysis-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: root),
            root: root
        )
    }

    private func importTrack(_ fixture: String, into environment: Environment) throws -> Track {
        let directory = environment.root.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(fixture)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(
                at: fixturesDirectory.appendingPathComponent(fixture),
                to: destination
            )
        }
        return try environment.importer.importFile(at: destination, mode: .reference)
    }

    /// Copies a fixture after flipping one PCM byte so the content hash differs
    /// while the file stays valid audio.
    private func importDistinctCopy(
        of fixture: String,
        as name: String,
        into environment: Environment
    ) throws -> Track {
        let directory = environment.root.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var data = try Data(contentsOf: fixturesDirectory.appendingPathComponent(fixture))
        if data.count > 200 { data[200] ^= 0x01 }
        let destination = directory.appendingPathComponent(name)
        try data.write(to: destination)
        return try environment.importer.importFile(at: destination, mode: .reference)
    }

    // MARK: - Test doubles (fixture-only, never production detectors)

    private enum FixtureDetectorError: Error {
        case failed
    }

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
        let failOnConsume: Bool
        let failOnFinish: Bool
        var analyzerVersion: String = "fixture-bpm-v1"
        var beats: [Beat] = [Beat(timeSeconds: 0.25, isDownbeat: true)]

        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {
            recorder.recordBPM()
            if failOnConsume { throw FixtureDetectorError.failed }
        }

        func finish() throws -> BPMResult {
            if failOnFinish { throw FixtureDetectorError.failed }
            return BPMResult(
                beats: beats,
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

    private func makeQueue(
        _ environment: Environment,
        recorder: CallRecorder,
        failBPM: Bool = false,
        failFinish: Bool = false,
        analyzerVersion: String? = "v1",
        bpmAnalyzerVersion: String = "fixture-bpm-v1",
        bpmBeats: [Beat] = [Beat(timeSeconds: 0.25, isDownbeat: true)]
    ) -> AnalysisQueue {
        AnalysisQueue(
            store: environment.store,
            libraryRoot: environment.root,
            analyzerVersion: analyzerVersion,
            bpmDetectorFactory: {
                FixtureBPMDetector(
                    recorder: recorder,
                    failOnConsume: failBPM,
                    failOnFinish: failFinish,
                    analyzerVersion: bpmAnalyzerVersion,
                    beats: bpmBeats
                )
            },
            loudnessMeasurerFactory: {
                FixtureLoudnessMeasurer(recorder: recorder)
            }
        )
    }

    private func rowCount(_ table: String, in store: LibraryStore) throws -> Int {
        try store.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
        }
    }

    // MARK: - Tests

    func testReanalysisSkippedWhenHashAndVersionUnchanged() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let recorder = CallRecorder()
        let queue = makeQueue(environment, recorder: recorder)

        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        XCTAssertGreaterThan(recorder.bpmCalls, 0)
        XCTAssertGreaterThan(recorder.loudnessCalls, 0)
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 1)

        let callsAfterFirstPass = recorder.bpmCalls
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        XCTAssertEqual(recorder.bpmCalls, callsAfterFirstPass, "fresh row must skip re-analysis")
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 1)
    }

    func testLiveActivePausesQueue() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let recorder = CallRecorder()
        let queue = makeQueue(environment, recorder: recorder)

        queue.setLiveActive(true)
        queue.enqueue(trackIDs: [track.id], priority: .batch)
        queue.waitUntilIdle()
        XCTAssertEqual(recorder.bpmCalls, 0, "no analysis may start while Live is active")

        queue.setLiveActive(false)
        queue.waitUntilIdle()
        XCTAssertGreaterThan(recorder.bpmCalls, 0, "queue resumes when Live clears")
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 1)
    }

    func testPlaylistAddJumpsBatchQueue() throws {
        let environment = try makeEnvironment()
        let batchA = try importTrack("tone.wav", into: environment)
        let batchB = try importTrack("tone.aiff", into: environment)
        let playlistAdd = try importDistinctCopy(
            of: "tone.aiff",
            as: "tone-distinct.aiff",
            into: environment
        )
        let recorder = CallRecorder()
        let queue = makeQueue(environment, recorder: recorder)

        queue.setLiveActive(true)
        queue.enqueue(trackIDs: [batchA.id, batchB.id], priority: .batch)
        queue.enqueue(trackIDs: [playlistAdd.id], priority: .playlistAdd)

        var processed: [UUID] = []
        queue.onProgress = { trackID, analysis in
            if analysis != nil { processed.append(trackID) }
        }

        queue.setLiveActive(false)
        queue.waitUntilIdle()

        XCTAssertEqual(processed, [playlistAdd.id, batchA.id, batchB.id])
    }

    func testDetectorFailureLeavesNoPartialRow() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let recorder = CallRecorder()
        let queue = makeQueue(environment, recorder: recorder, failBPM: true)

        var errors: [UUID] = []
        var results: [UUID] = []
        queue.onError = { trackID, _ in errors.append(trackID) }
        queue.onProgress = { trackID, analysis in
            if analysis != nil { results.append(trackID) }
        }

        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        XCTAssertEqual(errors, [track.id])
        XCTAssertEqual(results, [])
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 0)
        XCTAssertEqual(try rowCount("waveform_peaks", in: environment.store), 0)
        XCTAssertEqual(try rowCount("beat", in: environment.store), 0)
    }

    func testFinishFailureLeavesNoPartialRow() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let queue = makeQueue(environment, recorder: CallRecorder(), failFinish: true)

        var errors: [UUID] = []
        queue.onError = { trackID, _ in errors.append(trackID) }
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        XCTAssertEqual(errors, [track.id])
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 0)
        XCTAssertEqual(try rowCount("waveform_peaks", in: environment.store), 0)
        XCTAssertEqual(try rowCount("beat", in: environment.store), 0)
    }

    func testEnqueueStaleResumesUnanalyzedTracks() throws {
        let environment = try makeEnvironment()
        let alreadyAnalyzed = try importTrack("tone.aiff", into: environment)
        _ = try importTrack("tone.wav", into: environment)
        let recorder = CallRecorder()
        let queue = makeQueue(environment, recorder: recorder)

        queue.enqueue(trackIDs: [alreadyAnalyzed.id], priority: .playlistAdd)
        queue.waitUntilIdle()
        let callsAfterAnalyzed = recorder.bpmCalls
        XCTAssertGreaterThan(callsAfterAnalyzed, 0)
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 1)

        queue.enqueueStale()
        queue.waitUntilIdle()
        XCTAssertGreaterThan(recorder.bpmCalls, callsAfterAnalyzed, "stale track is analyzed")
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 2)

        let callsAfterStalePass = recorder.bpmCalls
        queue.enqueueStale()
        queue.waitUntilIdle()
        XCTAssertEqual(recorder.bpmCalls, callsAfterStalePass, "second scan is a no-op")
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 2)
    }

    func testManualNoBPMPreservedAcrossReanalysis() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        try environment.store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (content_sha256, analyzer_version, bpm_state)
                VALUES (?, 'v0', 'no_bpm')
                """,
                arguments: [track.contentSHA256]
            )
        }

        let queue = makeQueue(environment, recorder: CallRecorder())
        var reported: [AudioAnalysis] = []
        queue.onProgress = { _, analysis in
            if let analysis { reported.append(analysis) }
        }
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let row = try XCTUnwrap(
            try environment.store.dbWriter.read { db in
                try Row.fetchOne(
                    db,
                    sql: """
                    SELECT bpm_state, bpm_effective, bpm_detected
                    FROM audio_analysis
                    WHERE content_sha256 = ? AND analyzer_version = 'v1'
                    """,
                    arguments: [track.contentSHA256]
                )
            }
        )
        let state: String = row["bpm_state"]
        let effective: Double? = row["bpm_effective"]
        let detected: Double? = row["bpm_detected"]
        XCTAssertEqual(state, "no_bpm")
        XCTAssertNil(effective)
        XCTAssertNotNil(detected)
        XCTAssertEqual(reported.last?.bpmState, .noBPM)
        XCTAssertNil(reported.last?.bpmEffective)
        XCTAssertEqual(reported.last?.bpmDetected, 128.0)
    }

    func testManualBPMLockPreservedAcrossReanalysis() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)

        let v1 = makeQueue(environment, recorder: CallRecorder(), analyzerVersion: "v1")
        v1.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        v1.waitUntilIdle()

        let repository = BuildRepository(store: environment.store, libraryRoot: environment.root)
        var analysis = try XCTUnwrap(try repository.loadLatestAnalyses()[track.contentSHA256])
        BeatGrid.lockEffectiveBPM(&analysis, 140)
        XCTAssertTrue(analysis.bpmLocked)
        try ManualBPMEditStore(store: environment.store).persist(analysis)

        let v2 = makeQueue(environment, recorder: CallRecorder(), analyzerVersion: "v2")
        v2.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        v2.waitUntilIdle()

        let row = try XCTUnwrap(
            try environment.store.dbWriter.read { db in
                try Row.fetchOne(
                    db,
                    sql: """
                    SELECT bpm_locked, bpm_effective, bpm_state, bpm_detected
                    FROM audio_analysis
                    WHERE content_sha256 = ? AND analyzer_version = 'v2'
                    """,
                    arguments: [track.contentSHA256]
                )
            }
        )
        let locked: Int64 = row["bpm_locked"]
        let effective: Double? = row["bpm_effective"]
        let state: String = row["bpm_state"]
        let detected: Double? = row["bpm_detected"]
        XCTAssertEqual(locked, 1)
        XCTAssertEqual(effective, 140)
        XCTAssertEqual(state, "measured_high")
        XCTAssertEqual(detected, 128, "the detector's fresh value is still recorded")
    }

    func testQueueCopiesEmbeddedBPMTagIntoAnalysis() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        try environment.store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE track SET bpm_tag = 126 WHERE id = ?",
                arguments: [track.id.uuidString]
            )
        }

        let queue = makeQueue(environment, recorder: CallRecorder())
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let tag = try environment.store.dbWriter.read { db in
            try Double.fetchOne(
                db,
                sql: """
                SELECT bpm_tag FROM audio_analysis
                WHERE content_sha256 = ? AND analyzer_version = 'v1'
                """,
                arguments: [track.contentSHA256]
            )
        }
        XCTAssertEqual(tag, 126)
    }

    func testWaveformPeaksPersistedAtDefaultResolution() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let queue = makeQueue(environment, recorder: CallRecorder())

        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let peaks = try XCTUnwrap(
            try WaveformPeaks.peaks(
                for: track.contentSHA256,
                resolvedPeaksPerSecond: WaveformPeaks.defaultPeaksPerSecond,
                in: environment.store
            )
        )
        XCTAssertEqual(peaks.resolvedPeaksPerSecond, WaveformPeaks.defaultPeaksPerSecond)
        XCTAssertEqual(peaks.channels, 1)
        XCTAssertEqual(peaks.encoding, WaveformPeaks.encoding)
        XCTAssertEqual(peaks.generatedFromSHA256, track.contentSHA256)
        // 0.25 s at 20 peaks/s is 5 buckets.
        XCTAssertEqual(peaks.bucketValues().count, 5)
        XCTAssertEqual(try rowCount("waveform_peaks", in: environment.store), 1)
    }

    func testBeatsPersistedAtomicallyWithAnalysis() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let queue = makeQueue(environment, recorder: CallRecorder())

        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let rows = try environment.store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT analyzer_version, time_seconds, is_downbeat FROM beat
                WHERE content_sha256 = ? ORDER BY time_seconds
                """,
                arguments: [track.contentSHA256]
            )
        }
        XCTAssertEqual(rows.count, 1)
        let version: String = rows[0]["analyzer_version"]
        let time: Double = rows[0]["time_seconds"]
        let downbeat: Int64 = rows[0]["is_downbeat"]
        XCTAssertEqual(version, "v1")
        XCTAssertEqual(time, 0.25, accuracy: 1e-9)
        XCTAssertEqual(downbeat, 1)
    }

    func testReanalysisNewVersionPersistsBeatsAndLatestWins() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)

        let v1 = makeQueue(
            environment,
            recorder: CallRecorder(),
            analyzerVersion: "v1",
            bpmBeats: [Beat(timeSeconds: 0.25, isDownbeat: true)]
        )
        v1.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        v1.waitUntilIdle()

        let v2 = makeQueue(
            environment,
            recorder: CallRecorder(),
            analyzerVersion: "v2",
            bpmBeats: [
                Beat(timeSeconds: 0.5, isDownbeat: false),
                Beat(timeSeconds: 0.75, isDownbeat: true)
            ]
        )
        v2.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        v2.waitUntilIdle()

        // Old-version rows may remain; the new version's rows are written.
        let v1Count = try environment.store.dbWriter.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM beat WHERE content_sha256 = ? AND analyzer_version = 'v1'",
                arguments: [track.contentSHA256]
            ) ?? 0
        }
        let v2Count = try environment.store.dbWriter.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM beat WHERE content_sha256 = ? AND analyzer_version = 'v2'",
                arguments: [track.contentSHA256]
            ) ?? 0
        }
        XCTAssertEqual(v1Count, 1)
        XCTAssertEqual(v2Count, 2)

        // Latest analyzer version wins on read.
        let repository = BuildRepository(store: environment.store, libraryRoot: environment.root)
        let latest = try repository.loadLatestBeats(contentSHA256: track.contentSHA256)
        XCTAssertEqual(latest.map(\.timeSeconds), [0.5, 0.75])
        XCTAssertEqual(latest.map(\.isDownbeat), [false, true])
    }

    @MainActor
    func testCutEditorLoadsBeatsFromStoreAfterQueueRun() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let queue = makeQueue(
            environment,
            recorder: CallRecorder(),
            bpmBeats: [Beat(timeSeconds: 0.25, isDownbeat: true)]
        )
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let repository = BuildRepository(store: environment.store, libraryRoot: environment.root)
        let cut = Cut(
            id: UUID(),
            inFrame: 0,
            outFrame: track.durationFrames,
            fadeInSeconds: 2,
            fadeOutSeconds: 2
        )
        let playlistID = UUID()
        let item = PlaylistItem(
            id: UUID(),
            playlistID: playlistID,
            position: 0,
            kind: .track(trackID: track.id, cutID: nil, transitionOutSeconds: nil)
        )
        let viewModel = CutEditorViewModel(
            playlistID: playlistID,
            item: item,
            track: track,
            cut: cut,
            repository: repository
        )
        XCTAssertTrue(viewModel.beats.isEmpty, "no injected beats before load")

        viewModel.loadBeats()
        XCTAssertFalse(viewModel.beats.isEmpty, "beats load from the persisted grid")

        let frame = viewModel.secondsToFrame(0.24)
        XCTAssertNotNil(
            viewModel.suggestTrimSnap(atFrame: frame, edge: .trimIn),
            "a persisted beat makes a confirmable snap suggestion available"
        )
    }

    func testCappedResolutionIsBounded() {
        XCTAssertEqual(WaveformPeaks.cappedResolution(0), 1)
        XCTAssertEqual(
            WaveformPeaks.cappedResolution(WaveformPeaks.maxPeaksPerSecond * 4),
            WaveformPeaks.maxPeaksPerSecond
        )
        XCTAssertEqual(WaveformPeaks.cappedResolution(20), 20)
    }

    func testNewAnalyzerVersionReanalyzes() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)

        let first = CallRecorder()
        let v1Queue = makeQueue(environment, recorder: first, analyzerVersion: "v1")
        v1Queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        v1Queue.waitUntilIdle()
        let callsAfterV1 = first.bpmCalls

        let second = CallRecorder()
        let v2Queue = makeQueue(environment, recorder: second, analyzerVersion: "v2")
        v2Queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        v2Queue.waitUntilIdle()

        XCTAssertGreaterThan(callsAfterV1, 0)
        XCTAssertGreaterThan(second.bpmCalls, 0, "a new analyzer version invalidates the cache key")
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 2)
    }

    func testComposedAnalyzerVersionFromDetectorsKeysResults() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let recorder = CallRecorder()

        // No explicit override: the queue composes both detectors' versions.
        let queue = makeQueue(environment, recorder: recorder, analyzerVersion: nil)
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        let storedVersion: String? = try environment.store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT analyzer_version FROM audio_analysis WHERE content_sha256 = ?",
                arguments: [track.contentSHA256]
            )
        }
        XCTAssertEqual(storedVersion, "fixture-bpm-v1+fixture-loudness-v1")

        // A changed model token changes the composed key, so analysis reruns.
        let callsBefore = recorder.bpmCalls
        let changed = makeQueue(
            environment,
            recorder: recorder,
            analyzerVersion: nil,
            bpmAnalyzerVersion: "fixture-bpm-v2"
        )
        changed.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        changed.waitUntilIdle()

        XCTAssertGreaterThan(recorder.bpmCalls, callsBefore)
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 2)
        let versions: [String] = try environment.store.dbWriter.read { db in
            try String.fetchAll(db, sql: "SELECT analyzer_version FROM audio_analysis")
        }
        XCTAssertTrue(versions.contains("fixture-bpm-v2+fixture-loudness-v1"))
    }
}
