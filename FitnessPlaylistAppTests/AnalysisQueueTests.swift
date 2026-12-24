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

    private final class FailureToggle {
        private let lock = NSLock()
        private var failing = false

        var fails: Bool {
            get {
                lock.lock()
                defer { lock.unlock() }
                return failing
            }
            set {
                lock.lock()
                failing = newValue
                lock.unlock()
            }
        }
    }

    private struct GatedBPMDetector: BPMDetecting {
        let recorder: CallRecorder
        let toggle: FailureToggle
        var analyzerVersion: String = "fixture-bpm-v1"

        func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws {
            recorder.recordBPM()
            if toggle.fails { throw FixtureDetectorError.failed }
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

    private func makeGatedQueue(
        _ environment: Environment,
        recorder: CallRecorder,
        toggle: FailureToggle
    ) -> AnalysisQueue {
        AnalysisQueue(
            store: environment.store,
            libraryRoot: environment.root,
            analyzerVersion: "v1",
            bpmDetectorFactory: {
                GatedBPMDetector(recorder: recorder, toggle: toggle)
            },
            loudnessMeasurerFactory: {
                FixtureLoudnessMeasurer(recorder: recorder)
            }
        )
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

        var analysis = AudioAnalysis(
            contentSHA256: track.contentSHA256,
            analyzerVersion: "v1",
            bpmTag: nil,
            bpmDetected: 128,
            bpmEffective: 128,
            bpmState: .measured(confidence: .high),
            bpmLocked: false,
            octaveAmbiguous: false,
            integratedLUFS: nil,
            truePeakDBTP: nil,
            appliedGainDB: 0,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
        BeatGrid.lockEffectiveBPM(&analysis, 140)
        XCTAssertTrue(analysis.bpmLocked)
        try environment.store.dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE audio_analysis
                SET bpm_effective = ?, bpm_state = ?, bpm_locked = ?, octave_ambiguous = ?
                WHERE content_sha256 = ?
                """,
                arguments: [
                    analysis.bpmEffective,
                    "measured_high",
                    analysis.bpmLocked ? 1 : 0,
                    analysis.octaveAmbiguous ? 1 : 0,
                    analysis.contentSHA256
                ]
            )
        }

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

        // The newest analyzer version's beat rows are the ones a latest-version
        // reader selects; old-version rows remain untouched.
        let latest = try environment.store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT time_seconds, is_downbeat FROM beat
                WHERE content_sha256 = ? AND analyzer_version = 'v2'
                ORDER BY time_seconds
                """,
                arguments: [track.contentSHA256]
            ).map { row -> (Double, Bool) in
                let time: Double = row["time_seconds"]
                let downbeat: Int64 = row["is_downbeat"]
                return (time, downbeat != 0)
            }
        }
        XCTAssertEqual(latest.map(\.0), [0.5, 0.75])
        XCTAssertEqual(latest.map(\.1), [false, true])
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

    // MARK: - Visible queue state, retry, stages

    func testSnapshotTracksQueuedRunningFailedCompleted() throws {
        let environment = try makeEnvironment()
        let first = try importTrack("tone.wav", into: environment)
        let second = try importTrack("tone.aiff", into: environment)
        let queue = makeQueue(environment, recorder: CallRecorder())

        queue.setLiveActive(true)
        queue.enqueue(trackIDs: [first.id, second.id], priority: .batch)
        let queued = queue.snapshot()
        XCTAssertEqual(queued.queued, 2)
        XCTAssertEqual(queued.active, 0)
        XCTAssertEqual(queued.failed, 0)
        XCTAssertEqual(queued.completedCount, 0)

        let lock = NSLock()
        var startSnapshot: AnalysisQueueSnapshot?
        queue.onProgress = { trackID, analysis in
            guard analysis == nil, trackID == first.id else { return }
            lock.lock()
            startSnapshot = queue.snapshot()
            lock.unlock()
        }

        queue.setLiveActive(false)
        queue.waitUntilIdle()

        lock.lock()
        let running = startSnapshot
        lock.unlock()
        XCTAssertEqual(running?.active, 1)
        XCTAssertEqual(running?.queued, 1)

        let finished = queue.snapshot()
        XCTAssertEqual(finished.active, 0)
        XCTAssertEqual(finished.queued, 0)
        XCTAssertEqual(finished.failed, 0)
        XCTAssertEqual(finished.completedCount, 2)

        let failingTrack = try importTrack("tone.mp3", into: environment)
        let failingQueue = makeQueue(environment, recorder: CallRecorder(), failBPM: true)
        failingQueue.enqueue(trackIDs: [failingTrack.id], priority: .batch)
        failingQueue.waitUntilIdle()

        let failed = failingQueue.snapshot()
        XCTAssertEqual(failed.active, 0)
        XCTAssertEqual(failed.queued, 0)
        XCTAssertEqual(failed.failed, 1)
        XCTAssertEqual(failed.completedCount, 0)
    }

    func testRetryFailedTrackRequeuesWithBPM() throws {
        let environment = try makeEnvironment()
        let failedTrack = try importTrack("tone.wav", into: environment)
        let batchTrack = try importTrack("tone.aiff", into: environment)
        let recorder = CallRecorder()
        let toggle = FailureToggle()
        toggle.fails = true
        let queue = makeGatedQueue(environment, recorder: recorder, toggle: toggle)

        var errors: [UUID] = []
        queue.onError = { trackID, _ in errors.append(trackID) }
        queue.enqueue(trackIDs: [failedTrack.id], priority: .batch)
        queue.waitUntilIdle()

        XCTAssertEqual(errors, [failedTrack.id])
        XCTAssertEqual(queue.snapshot().failed, 1)
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 0)
        let callsAfterFailure = recorder.bpmCalls
        XCTAssertGreaterThan(callsAfterFailure, 0)

        toggle.fails = false
        queue.setLiveActive(true)
        queue.enqueue(trackIDs: [batchTrack.id], priority: .batch)
        queue.retry(trackID: failedTrack.id)
        let paused = queue.snapshot()
        XCTAssertEqual(paused.queued, 2)
        XCTAssertEqual(paused.failed, 0)

        var processed: [UUID] = []
        queue.onProgress = { trackID, analysis in
            if analysis != nil { processed.append(trackID) }
        }
        queue.setLiveActive(false)
        queue.waitUntilIdle()

        XCTAssertEqual(processed, [failedTrack.id, batchTrack.id], "retry uses playlistAdd priority")
        XCTAssertGreaterThan(recorder.bpmCalls, callsAfterFailure)
        XCTAssertEqual(queue.snapshot().failed, 0)
        XCTAssertEqual(queue.snapshot().completedCount, 2)
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 2)
    }

    func testStageTransitionsAreMonotonic() throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let queue = makeQueue(environment, recorder: CallRecorder())

        let lock = NSLock()
        var stages: [AnalysisStage] = []
        queue.onStateChange = { _ in
            guard let job = queue.jobs().first(where: { $0.trackID == track.id }) else { return }
            lock.lock()
            if stages.last != job.stage { stages.append(job.stage) }
            lock.unlock()
        }
        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()

        lock.lock()
        let observed = stages
        lock.unlock()
        XCTAssertEqual(observed, [.waveform, .bpm, .loudness, .saving])
        for (previous, next) in zip(observed, observed.dropFirst()) {
            XCTAssertLessThanOrEqual(previous, next)
        }
        let job = try XCTUnwrap(queue.jobs().first(where: { $0.trackID == track.id }))
        XCTAssertEqual(job.state, .completed)
        XCTAssertNil(job.queuePosition)
    }

    func testEnqueueStaleIgnoresDeletedTracks() throws {
        let environment = try makeEnvironment()
        let deleted = try importTrack("tone.wav", into: environment)
        let present = try importTrack("tone.aiff", into: environment)
        let missing = try importTrack("tone.mp3", into: environment)
        let repository = LibraryRepository(store: environment.store, libraryRoot: environment.root)
        try repository.markTrackDeleted(id: deleted.id)
        try FileManager.default.removeItem(at: missing.sourcePath)
        _ = try environment.importer.reconcile()

        let queue = makeQueue(environment, recorder: CallRecorder())
        let lock = NSLock()
        var analyzed: [UUID] = []
        queue.onProgress = { trackID, analysis in
            guard analysis != nil else { return }
            lock.lock()
            analyzed.append(trackID)
            lock.unlock()
        }
        queue.enqueueStale()
        queue.waitUntilIdle()

        lock.lock()
        let result = analyzed
        lock.unlock()
        XCTAssertEqual(result, [present.id])
        XCTAssertEqual(try rowCount("audio_analysis", in: environment.store), 1)
        XCTAssertEqual(try repository.loadTrack(id: deleted.id)?.status, .deleted)
    }

    @MainActor
    func testAnalysisMonitorPublishesStateOnMainAndRetriesFailures() async throws {
        let environment = try makeEnvironment()
        let track = try importTrack("tone.wav", into: environment)
        let toggle = FailureToggle()
        toggle.fails = true
        let queue = makeGatedQueue(environment, recorder: CallRecorder(), toggle: toggle)
        let monitor = AnalysisMonitor(queue: queue)

        queue.enqueue(trackIDs: [track.id], priority: .playlistAdd)
        queue.waitUntilIdle()
        try await waitUntil { monitor.snapshot.failed == 1 }
        let failedJob = try XCTUnwrap(monitor.jobs.first(where: { $0.trackID == track.id }))
        guard case .failed = failedJob.state else {
            return XCTFail("expected failed job, got \(failedJob.state)")
        }

        toggle.fails = false
        monitor.retry(trackID: track.id)
        queue.waitUntilIdle()
        try await waitUntil { monitor.snapshot.completedCount == 1 }
        XCTAssertEqual(monitor.snapshot.failed, 0)
        XCTAssertEqual(monitor.snapshot.active, 0)
        XCTAssertEqual(monitor.jobs.first(where: { $0.trackID == track.id })?.state, .completed)
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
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
