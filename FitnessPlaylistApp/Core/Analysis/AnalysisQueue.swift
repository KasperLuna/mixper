import Foundation
import AVFoundation
import GRDB

// MARK: - Detector contracts (owned here; Tasks 6 and 7 implement against these)

/// One detected beat. `timeSeconds` is relative to the start of the decoded
/// track.
struct Beat: Equatable {
    var timeSeconds: Double
    var isDownbeat: Bool
}

struct BPMResult: Equatable {
    var beats: [Beat]
    var bpmDetected: Double
    var confidence: Confidence
    var octaveAmbiguous: Bool
}

struct LoudnessResult: Equatable {
    var integratedLUFS: Double
    var truePeakDBTP: Double
}

/// Detection contract. The queue creates one instance per track, calls
/// `consume` once per decoded chunk in file order, then calls `finish` exactly
/// once after the last chunk. Implementations accumulate state in `consume` and
/// return the complete result from `finish`; they may require at least one
/// chunk. A throwing `consume` or `finish` aborts the track without persisting.
protocol BPMDetecting {
    /// Pinned model + runtime identity, recorded per result row. Composed with
    /// the loudness measurer's version by `AnalysisQueue` unless an explicit
    /// analyzer version is injected.
    var analyzerVersion: String { get }
    func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws
    func finish() throws -> BPMResult
}

protocol LoudnessMeasuring {
    var analyzerVersion: String { get }
    func consume(pcm: AVAudioPCMBuffer, sampleRate: Double) throws
    func finish() throws -> LoudnessResult
}

enum AnalysisError: Error, Equatable {
    case unreadableFile(url: URL, reason: String)
    case noAudioFrames(url: URL)
}

enum AnalysisStage: Int, Equatable, Comparable {
    case waveform = 0
    case bpm = 1
    case loudness = 2
    case saving = 3

    static func < (lhs: AnalysisStage, rhs: AnalysisStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum AnalysisJobState: Equatable {
    case queued
    case running
    case failed(String)
    case completed
}

struct AnalysisJob: Identifiable, Equatable {
    let trackID: UUID
    var stage: AnalysisStage
    var state: AnalysisJobState
    var queuePosition: Int?

    var id: UUID { trackID }
}

struct AnalysisQueueSnapshot: Equatable {
    var active: Int
    var queued: Int
    var failed: Int
    var completedCount: Int
}

private struct PausedForLive: Error {}

/// Serial background analysis queue.
///
/// ## Decode contract
/// A track is decoded exactly once, in `decodeChunkFrames` chunks. Every chunk
/// buffer is valid only for the duration of the call; detectors that need to
/// retain samples must copy them. `sampleRate` is the decoded (processing)
/// format's rate, identical for every chunk of a track. Each chunk is fed to
/// `consume` in file order; after the last chunk, `finish()` is called exactly
/// once per detector and it returns the complete result. A detector may keep
/// per-track accumulator state between `consume` calls.
///
/// ## Cache and persistence
/// Results are keyed by `(contentSHA256, analyzerVersion)`. `enqueue` skips a
/// track whose fresh row already exists for that key. `enqueueStale()` is the
/// launch-scan entry point: it enqueues every present track that has no row for
/// the active analyzer version. Per-track analysis and waveform rows are written
/// together in one transaction only after both detectors succeed; on failure the
/// transaction never runs and the track stays unmeasured.
///
/// ## Analyzer version
/// Each detector exposes its own pinned model/runtime version. Unless a caller
/// injects an explicit override, the queue composes them as
/// `"<bpm>+<loudness>"` so a model or runtime change invalidates the cache key
/// and reanalyzes. An explicit override always wins (tests and migrations).
///
/// ## Live pause
/// `setLiveActive(true)` prevents new tracks from starting and aborts the
/// current track at the next chunk boundary (partial work is discarded and
/// re-queued). `setLiveActive(false)` restarts draining.
///
/// ## Callbacks
/// `onProgress(trackID, nil)` fires when a track starts (analyzing placeholder),
/// `onProgress(trackID, analysis)` on success, and `onError(trackID, error)` on
/// detector/decode failure. Callbacks are delivered on the queue's background
/// operation thread.
final class AnalysisQueue {
    enum Priority: Int, Comparable {
        case batch = 0
        case playlistAdd = 1

        static func < (lhs: Priority, rhs: Priority) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    static let decodeChunkFrames: AVAudioFrameCount = 65_536

    var onProgress: ((UUID, AudioAnalysis?) -> Void)?
    var onError: ((UUID, Error) -> Void)?
    var onStateChange: ((AnalysisQueueSnapshot) -> Void)?

    private struct WorkItem {
        let trackID: UUID
        let priority: Priority
        let order: Int
    }

    private struct JobEntry {
        var job: AnalysisJob
        let order: Int
    }

    private struct AnalysisTarget {
        let contentSHA256: String
        let url: URL
        let bpmTag: Double?
    }

    private let store: LibraryStore
    private let libraryRoot: URL
    private let analyzerVersion: String
    private let peaksPerSecond: Int
    private let makeBPMDetector: () -> BPMDetecting
    private let makeLoudnessMeasurer: () -> LoudnessMeasuring
    private let operationQueue: OperationQueue
    private let lock = NSLock()

    private var pending: [UUID: WorkItem] = [:]
    private var nextOrder = 0
    private var draining = false
    private var liveActive = false
    private var jobEntries: [UUID: JobEntry] = [:]
    private var nextJobOrder = 0

    init(
        store: LibraryStore,
        libraryRoot: URL,
        analyzerVersion: String? = nil,
        peaksPerSecond: Int = WaveformPeaks.defaultPeaksPerSecond,
        bpmDetectorFactory: @escaping () -> BPMDetecting,
        loudnessMeasurerFactory: @escaping () -> LoudnessMeasuring
    ) {
        self.store = store
        self.libraryRoot = libraryRoot
        self.peaksPerSecond = WaveformPeaks.cappedResolution(peaksPerSecond)
        self.makeBPMDetector = bpmDetectorFactory
        self.makeLoudnessMeasurer = loudnessMeasurerFactory
        self.analyzerVersion = analyzerVersion ?? (
            bpmDetectorFactory().analyzerVersion + "+" + loudnessMeasurerFactory().analyzerVersion
        )

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        queue.name = "FitnessPlaylist.AnalysisQueue"
        self.operationQueue = queue
    }

    // MARK: - Enqueueing

    func enqueue(trackIDs: [UUID], priority: Priority) {
        var added = false
        for trackID in trackIDs {
            guard let target = analyzeTarget(for: trackID) else { continue }
            guard !hasFreshAnalysis(for: target) else { continue }

            lock.lock()
            if let existing = pending[trackID], existing.priority >= priority {
                lock.unlock()
                continue
            }
            pending[trackID] = WorkItem(trackID: trackID, priority: priority, order: nextOrder)
            nextOrder += 1
            if jobEntries[trackID] == nil {
                jobEntries[trackID] = JobEntry(
                    job: AnalysisJob(
                        trackID: trackID,
                        stage: .waveform,
                        state: .queued,
                        queuePosition: nil
                    ),
                    order: nextJobOrder
                )
                nextJobOrder += 1
            } else {
                jobEntries[trackID]?.job.stage = .waveform
                jobEntries[trackID]?.job.state = .queued
                jobEntries[trackID]?.job.queuePosition = nil
            }
            refreshQueuePositionsLocked()
            lock.unlock()
            added = true
        }
        if added {
            notifyStateChange()
            scheduleDrainIfNeeded()
        }
    }

    /// Launch-scan resume: enqueue every present track missing a fresh row for
    /// the active analyzer version.
    func enqueueStale() {
        let ids: [UUID] = ((try? store.dbWriter.read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT t.id FROM track t
                WHERE t.status NOT IN ('missing', 'deleted')
                  AND NOT EXISTS (
                      SELECT 1 FROM audio_analysis a
                      WHERE a.content_sha256 = t.content_sha256
                        AND a.analyzer_version = ?
                  )
                """,
                arguments: [analyzerVersion]
            )
        }) ?? []).compactMap { UUID(uuidString: $0) }
        enqueue(trackIDs: ids, priority: .batch)
    }

    func setLiveActive(_ active: Bool) {
        lock.lock()
        liveActive = active
        lock.unlock()
        if !active { scheduleDrainIfNeeded() }
    }

    /// Re-enqueues a failed track at high priority; a successful retry clears
    /// the failure and completes the job.
    func retry(trackID: UUID) {
        lock.lock()
        let state = jobEntries[trackID]?.job.state
        lock.unlock()
        guard case .failed? = state else { return }
        enqueue(trackIDs: [trackID], priority: .playlistAdd)
    }

    func snapshot() -> AnalysisQueueSnapshot {
        lock.lock()
        defer { lock.unlock() }
        var active = 0
        var queued = 0
        var failed = 0
        var completed = 0
        for entry in jobEntries.values {
            switch entry.job.state {
            case .running: active += 1
            case .queued: queued += 1
            case .failed: failed += 1
            case .completed: completed += 1
            }
        }
        return AnalysisQueueSnapshot(
            active: active,
            queued: queued,
            failed: failed,
            completedCount: completed
        )
    }

    /// Jobs ordered active, queued (by position), failed, then completed.
    func jobs() -> [AnalysisJob] {
        lock.lock()
        let entries = Array(jobEntries.values)
        lock.unlock()
        return entries.sorted { lhs, rhs in
            let leftRank = Self.stateRank(lhs.job.state)
            let rightRank = Self.stateRank(rhs.job.state)
            if leftRank != rightRank { return leftRank < rightRank }
            if let leftPosition = lhs.job.queuePosition,
               let rightPosition = rhs.job.queuePosition,
               leftPosition != rightPosition {
                return leftPosition < rightPosition
            }
            return lhs.order < rhs.order
        }.map(\.job)
    }

    /// Blocks until currently queued analysis work finishes. Intended for tests
    /// and orderly shutdown; never call from an `onProgress`/`onError` callback.
    func waitUntilIdle() {
        operationQueue.waitUntilAllOperationsAreFinished()
    }

    // MARK: - Draining

    private func scheduleDrainIfNeeded() {
        lock.lock()
        let shouldStart = !draining && !liveActive && !pending.isEmpty
        if shouldStart { draining = true }
        lock.unlock()
        guard shouldStart else { return }
        operationQueue.addOperation { [weak self] in
            self?.drain()
        }
    }

    private func drain() {
        while true {
            lock.lock()
            if liveActive || pending.isEmpty {
                draining = false
                lock.unlock()
                return
            }
            guard let item = highestPriorityItemLocked() else {
                draining = false
                lock.unlock()
                return
            }
            pending.removeValue(forKey: item.trackID)
            markRunningLocked(item.trackID)
            refreshQueuePositionsLocked()
            lock.unlock()
            notifyStateChange()

            do {
                try process(item)
            } catch is PausedForLive {
                lock.lock()
                if pending[item.trackID] == nil {
                    pending[item.trackID] = item
                }
                requeuePausedLocked(item.trackID)
                refreshQueuePositionsLocked()
                draining = false
                lock.unlock()
                notifyStateChange()
                return
            } catch {
                markFailed(item.trackID, error: error)
                onError?(item.trackID, error)
            }
        }
    }

    private func markRunningLocked(_ trackID: UUID) {
        jobEntries[trackID]?.job.state = .running
        jobEntries[trackID]?.job.stage = .waveform
        jobEntries[trackID]?.job.queuePosition = nil
    }

    private func requeuePausedLocked(_ trackID: UUID) {
        jobEntries[trackID]?.job.state = .queued
        jobEntries[trackID]?.job.stage = .waveform
    }

    private func refreshQueuePositionsLocked() {
        for trackID in Array(jobEntries.keys) {
            jobEntries[trackID]?.job.queuePosition = nil
        }
        let ordered = pending.values.sorted { lhs, rhs in
            if lhs.priority.rawValue != rhs.priority.rawValue {
                return lhs.priority.rawValue > rhs.priority.rawValue
            }
            return lhs.order < rhs.order
        }
        for (index, item) in ordered.enumerated() {
            jobEntries[item.trackID]?.job.queuePosition = index + 1
        }
    }

    private func reportStage(_ trackID: UUID, _ stage: AnalysisStage) {
        lock.lock()
        guard var entry = jobEntries[trackID], stage > entry.job.stage else {
            lock.unlock()
            return
        }
        entry.job.stage = stage
        jobEntries[trackID] = entry
        lock.unlock()
        notifyStateChange()
    }

    private func markCompleted(_ trackID: UUID) {
        lock.lock()
        jobEntries[trackID]?.job.state = .completed
        jobEntries[trackID]?.job.queuePosition = nil
        lock.unlock()
        notifyStateChange()
    }

    private func markFailed(_ trackID: UUID, error: Error) {
        lock.lock()
        jobEntries[trackID]?.job.state = .failed(Self.failureReason(for: error))
        jobEntries[trackID]?.job.queuePosition = nil
        lock.unlock()
        notifyStateChange()
    }

    private func notifyStateChange() {
        onStateChange?(snapshot())
    }

    private static func stateRank(_ state: AnalysisJobState) -> Int {
        switch state {
        case .running: return 0
        case .queued: return 1
        case .failed: return 2
        case .completed: return 3
        }
    }

    private static func failureReason(for error: Error) -> String {
        switch error {
        case let AnalysisError.unreadableFile(url, reason):
            return "\(url.lastPathComponent): \(reason)"
        case let AnalysisError.noAudioFrames(url):
            return "\(url.lastPathComponent): no audio frames"
        default:
            return String(describing: error)
        }
    }

    private func highestPriorityItemLocked() -> WorkItem? {
        pending.values.min { lhs, rhs in
            if lhs.priority.rawValue != rhs.priority.rawValue {
                return lhs.priority.rawValue > rhs.priority.rawValue
            }
            return lhs.order < rhs.order
        }
    }

    private func isLiveActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return liveActive
    }

    // MARK: - One decode pass

    private func process(_ item: WorkItem) throws {
        guard let target = analyzeTarget(for: item.trackID) else {
            markCompleted(item.trackID)
            return
        }
        // A fresh row may have landed while this item sat in the queue or while
        // another queue instance analyzed the same content.
        guard !hasFreshAnalysis(for: target) else {
            markCompleted(item.trackID)
            return
        }
        onProgress?(item.trackID, nil)

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: target.url)
        } catch {
            throw AnalysisError.unreadableFile(url: target.url, reason: error.localizedDescription)
        }

        let format = audioFile.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0 else {
            throw AnalysisError.unreadableFile(url: target.url, reason: "invalid sample rate")
        }

        let bpmDetector = makeBPMDetector()
        let loudnessMeasurer = makeLoudnessMeasurer()
        var peaks = WaveformPeaks.Accumulator(
            sampleRate: sampleRate,
            resolvedPeaksPerSecond: peaksPerSecond
        )
        var didConsume = false
        var framesRemaining = audioFile.length

        while framesRemaining > 0 {
            if isLiveActive() { throw PausedForLive() }

            let frameCount = AVAudioFrameCount(
                min(Int64(Self.decodeChunkFrames), framesRemaining)
            )
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
                throw AnalysisError.unreadableFile(
                    url: target.url,
                    reason: "could not allocate decode buffer"
                )
            }
            do {
                try audioFile.read(into: buffer, frameCount: frameCount)
            } catch {
                throw AnalysisError.unreadableFile(
                    url: target.url,
                    reason: error.localizedDescription
                )
            }
            guard buffer.frameLength > 0 else { break }

            try bpmDetector.consume(pcm: buffer, sampleRate: sampleRate)
            try loudnessMeasurer.consume(pcm: buffer, sampleRate: sampleRate)
            peaks.append(buffer)
            didConsume = true
            framesRemaining -= Int64(buffer.frameLength)
        }

        guard didConsume else {
            throw AnalysisError.noAudioFrames(url: target.url)
        }

        reportStage(item.trackID, .bpm)
        let bpm = try bpmDetector.finish()
        reportStage(item.trackID, .loudness)
        let loudness = try loudnessMeasurer.finish()

        // Non-finite loudness (digital silence, sub-400 ms input) is stored as
        // NULL — "not measurable" — and kept at unity gain. Never persist NaN
        // or ±∞ into the gain column.
        let measurable = loudness.integratedLUFS.isFinite && loudness.truePeakDBTP.isFinite
        let gain = GainPolicy.appliedGain(
            integratedLUFS: loudness.integratedLUFS,
            truePeakDBTP: loudness.truePeakDBTP
        )

        let analysis = AudioAnalysis(
            contentSHA256: target.contentSHA256,
            analyzerVersion: analyzerVersion,
            bpmTag: target.bpmTag,
            bpmDetected: bpm.bpmDetected,
            bpmEffective: bpm.bpmDetected,
            bpmState: .measured(confidence: bpm.confidence),
            bpmLocked: false,
            octaveAmbiguous: bpm.octaveAmbiguous,
            integratedLUFS: measurable ? loudness.integratedLUFS : nil,
            truePeakDBTP: measurable ? loudness.truePeakDBTP : nil,
            appliedGainDB: measurable ? gain.gainDB : 0,
            peakLimited: measurable ? gain.peakLimited : false,
            loudnessShortfallLU: measurable ? gain.shortfallLU : nil
        )
        let waveform = peaks.finish(contentSHA256: target.contentSHA256)
        reportStage(item.trackID, .saving)
        let stored = try persist(analysis: analysis, waveform: waveform, beats: bpm.beats)
        onProgress?(item.trackID, stored)
        markCompleted(item.trackID)
    }

    // MARK: - Persistence (one transaction per track)

    /// Persists the analysis + waveform + beat grid atomically and returns the
    /// row as actually written. A manual `.noBPM` tag from any prior analyzer
    /// version for the same content survives reanalysis: the new row stays
    /// `.noBPM` with a nil effective BPM, while the freshly detected BPM is
    /// still stored. A manual BPM lock (`bpm_locked`) from any prior version
    /// wins outright: the locked effective value and state are preserved while
    /// the detected value is refreshed. Beat rows are written for this
    /// `analyzer_version` in the same transaction; old-version rows may remain
    /// (the reader picks the latest version present).
    @discardableResult
    private func persist(
        analysis: AudioAnalysis,
        waveform: WaveformPeaks,
        beats: [Beat]
    ) throws -> AudioAnalysis {
        let analyzedAt = Int64(Date().timeIntervalSince1970)
        var stored = analysis
        try store.dbWriter.write { db in
            let priors = try Row.fetchAll(
                db,
                sql: """
                SELECT bpm_state, bpm_locked, bpm_effective
                FROM audio_analysis WHERE content_sha256 = ?
                """,
                arguments: [analysis.contentSHA256]
            )
            if let lockedRow = priors.first(where: { row in
                let locked: Int64 = row["bpm_locked"]
                return locked == 1
            }) {
                let lockedState: String = lockedRow["bpm_state"]
                stored.bpmLocked = true
                stored.bpmEffective = lockedRow["bpm_effective"]
                stored.bpmState = Self.decoded(lockedState)
            } else if priors.contains(where: { row in
                let state: String = row["bpm_state"]
                return state == Self.encoded(.noBPM)
            }) {
                stored.bpmState = .noBPM
                stored.bpmEffective = nil
            }

            try db.execute(
                sql: """
                INSERT INTO audio_analysis (
                    content_sha256, analyzer_version, bpm_tag, bpm_detected,
                    bpm_effective, bpm_state, bpm_locked, octave_ambiguous,
                    integrated_lufs, true_peak_dbtp, applied_gain_db,
                    peak_limited, loudness_shortfall_lu, analyzed_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_sha256, analyzer_version) DO UPDATE SET
                    bpm_tag = excluded.bpm_tag,
                    bpm_detected = excluded.bpm_detected,
                    bpm_effective = excluded.bpm_effective,
                    bpm_state = excluded.bpm_state,
                    bpm_locked = excluded.bpm_locked,
                    octave_ambiguous = excluded.octave_ambiguous,
                    integrated_lufs = excluded.integrated_lufs,
                    true_peak_dbtp = excluded.true_peak_dbtp,
                    applied_gain_db = excluded.applied_gain_db,
                    peak_limited = excluded.peak_limited,
                    loudness_shortfall_lu = excluded.loudness_shortfall_lu,
                    analyzed_at = excluded.analyzed_at
                """,
                arguments: [
                    stored.contentSHA256,
                    stored.analyzerVersion,
                    stored.bpmTag,
                    stored.bpmDetected,
                    stored.bpmEffective,
                    Self.encoded(stored.bpmState),
                    stored.bpmLocked ? 1 : 0,
                    stored.octaveAmbiguous ? 1 : 0,
                    stored.integratedLUFS,
                    stored.truePeakDBTP,
                    stored.appliedGainDB,
                    stored.peakLimited ? 1 : 0,
                    stored.loudnessShortfallLU,
                    analyzedAt
                ]
            )
            try db.execute(
                sql: """
                INSERT INTO waveform_peaks (
                    content_sha256, resolved_peaks_per_second, channels,
                    encoding, data, generated_from_sha256
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_sha256, resolved_peaks_per_second) DO UPDATE SET
                    channels = excluded.channels,
                    encoding = excluded.encoding,
                    data = excluded.data,
                    generated_from_sha256 = excluded.generated_from_sha256
                """,
                arguments: [
                    waveform.contentSHA256,
                    waveform.resolvedPeaksPerSecond,
                    waveform.channels,
                    waveform.encoding,
                    waveform.data,
                    waveform.generatedFromSHA256
                ]
            )
            // Beat grid lives in the same transaction: a detector failure never
            // reaches here, so a failed track writes no beat rows either.
            try db.execute(
                sql: "DELETE FROM beat WHERE content_sha256 = ? AND analyzer_version = ?",
                arguments: [stored.contentSHA256, stored.analyzerVersion]
            )
            for beat in beats {
                try db.execute(
                    sql: """
                    INSERT OR REPLACE INTO beat (
                        content_sha256, analyzer_version, time_seconds, is_downbeat
                    ) VALUES (?, ?, ?, ?)
                    """,
                    arguments: [
                        stored.contentSHA256,
                        stored.analyzerVersion,
                        beat.timeSeconds,
                        beat.isDownbeat ? 1 : 0
                    ]
                )
            }
        }
        return stored
    }

    private static func encoded(_ state: BPMState) -> String {
        switch state {
        case .unmeasured:
            return "unmeasured"
        case .noBPM:
            return "no_bpm"
        case let .measured(confidence):
            switch confidence {
            case .high: return "measured_high"
            case .medium: return "measured_medium"
            case .low: return "measured_low"
            }
        }
    }

    private static func decoded(_ raw: String) -> BPMState {
        switch raw {
        case "measured_high": return .measured(confidence: .high)
        case "measured_medium": return .measured(confidence: .medium)
        case "measured_low": return .measured(confidence: .low)
        case "no_bpm": return .noBPM
        default: return .unmeasured
        }
    }

    // MARK: - Track resolution / cache checks

    private func analyzeTarget(for trackID: UUID) -> AnalysisTarget? {
        do {
            return try store.dbWriter.read { db -> AnalysisTarget? in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                    SELECT content_sha256, storage_mode, source_path, file_rel_path, bpm_tag
                    FROM track WHERE id = ? AND status NOT IN ('missing', 'deleted')
                    """,
                    arguments: [trackID.uuidString]
                ) else { return nil }

                let contentSHA256: String = row["content_sha256"]
                let storageMode: String = row["storage_mode"]
                let sourcePath: String = row["source_path"]
                let fileRelPath: String? = row["file_rel_path"]

                let url: URL
                if storageMode == "copy", let relative = fileRelPath {
                    url = libraryRoot.appendingPathComponent(relative)
                } else {
                    url = URL(fileURLWithPath: sourcePath)
                }
                return AnalysisTarget(
                    contentSHA256: contentSHA256,
                    url: url,
                    bpmTag: row["bpm_tag"]
                )
            }
        } catch {
            return nil
        }
    }

    private func hasFreshAnalysis(for target: AnalysisTarget) -> Bool {
        do {
            return try store.dbWriter.read { db in
                try Int.fetchOne(
                    db,
                    sql: """
                    SELECT 1 FROM audio_analysis
                    WHERE content_sha256 = ? AND analyzer_version = ?
                    """,
                    arguments: [target.contentSHA256, analyzerVersion]
                ) != nil
            }
        } catch {
            return false
        }
    }
}
