import XCTest
import AVFoundation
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
        let shouldFail: Bool

        func detect(pcm: AVAudioPCMBuffer, sampleRate: Double) throws -> BPMResult {
            recorder.recordBPM()
            if shouldFail { throw FixtureDetectorError.failed }
            return BPMResult(
                beats: [Beat(timeSeconds: 0.25, isDownbeat: true)],
                bpmDetected: 128,
                confidence: .high,
                octaveAmbiguous: false
            )
        }
    }

    private struct FixtureLoudnessMeasurer: LoudnessMeasuring {
        let recorder: CallRecorder

        func measure(pcm: AVAudioPCMBuffer, sampleRate: Double) throws -> LoudnessResult {
            recorder.recordLoudness()
            return LoudnessResult(integratedLUFS: -14, truePeakDBTP: -1)
        }
    }

    private func makeQueue(
        _ environment: Environment,
        recorder: CallRecorder,
        failBPM: Bool = false,
        analyzerVersion: String = "v1"
    ) -> AnalysisQueue {
        AnalysisQueue(
            store: environment.store,
            libraryRoot: environment.root,
            analyzerVersion: analyzerVersion,
            bpmDetectorFactory: {
                FixtureBPMDetector(recorder: recorder, shouldFail: failBPM)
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
}
