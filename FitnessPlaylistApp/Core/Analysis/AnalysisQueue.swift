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

/// Detection contract. The queue creates one instance per track and fans each
/// decoded chunk into it in file order (see `AnalysisQueue.DecodeContract`), so
/// an implementation may keep per-track accumulator state between calls. The
/// result returned for the final chunk is authoritative.
protocol BPMDetecting {
    func detect(pcm: AVAudioPCMBuffer, sampleRate: Double) throws -> BPMResult
}

protocol LoudnessMeasuring {
    func measure(pcm: AVAudioPCMBuffer, sampleRate: Double) throws -> LoudnessResult
}

enum AnalysisError: Error, Equatable {
    case unreadableFile(url: URL, reason: String)
    case noAudioFrames(url: URL)
}

private struct PausedForLive: Error {}

/// Serial background analysis queue.
///
/// ## Decode contract
/// A track is decoded exactly once, in `decodeChunkFrames` chunks. Every chunk
/// buffer is valid only for the duration of the call; detectors that need to
/// retain samples must copy them. `sampleRate` is the decoded (processing)
/// format's rate, identical for every chunk of a track. The queue keeps only
/// the result of the last chunk, so a stateful detector must fold earlier
/// chunks into its own state and return the complete result on the final call.
///
/// ## Cache and persistence
/// Results are keyed by `(contentSHA256, analyzerVersion)`. `enqueue` skips a
/// track whose fresh row already exists for that key. `enqueueStale()` is the
/// launch-scan entry point: it enqueues every present track that has no row for
/// the active analyzer version. Per-track analysis and waveform rows are written
/// together in one transaction only after both detectors succeed; on failure the
/// transaction never runs and the track stays unmeasured.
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

    private struct WorkItem {
        let trackID: UUID
        let priority: Priority
        let order: Int
    }

    private struct AnalysisTarget {
        let contentSHA256: String
        let url: URL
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

    init(
        store: LibraryStore,
        libraryRoot: URL,
        analyzerVersion: String = "v1",
        peaksPerSecond: Int = WaveformPeaks.defaultPeaksPerSecond,
        bpmDetectorFactory: @escaping () -> BPMDetecting,
        loudnessMeasurerFactory: @escaping () -> LoudnessMeasuring
    ) {
        self.store = store
        self.libraryRoot = libraryRoot
        self.analyzerVersion = analyzerVersion
        self.peaksPerSecond = WaveformPeaks.cappedResolution(peaksPerSecond)
        self.makeBPMDetector = bpmDetectorFactory
        self.makeLoudnessMeasurer = loudnessMeasurerFactory

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .background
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
            lock.unlock()
            added = true
        }
        if added { scheduleDrainIfNeeded() }
    }

    /// Launch-scan resume: enqueue every present track missing a fresh row for
    /// the active analyzer version.
    func enqueueStale() {
        let ids: [UUID] = ((try? store.dbWriter.read { db in
            try String.fetchAll(
                db,
                sql: """
                SELECT t.id FROM track t
                WHERE t.status != 'missing'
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
            lock.unlock()

            do {
                try process(item)
            } catch is PausedForLive {
                lock.lock()
                if pending[item.trackID] == nil {
                    pending[item.trackID] = item
                }
                draining = false
                lock.unlock()
                return
            } catch {
                onError?(item.trackID, error)
            }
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
        guard let target = analyzeTarget(for: item.trackID) else { return }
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
        var bpmResult: BPMResult?
        var loudnessResult: LoudnessResult?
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

            bpmResult = try bpmDetector.detect(pcm: buffer, sampleRate: sampleRate)
            loudnessResult = try loudnessMeasurer.measure(pcm: buffer, sampleRate: sampleRate)
            peaks.append(buffer)
            framesRemaining -= Int64(buffer.frameLength)
        }

        guard let bpm = bpmResult, let loudness = loudnessResult else {
            throw AnalysisError.noAudioFrames(url: target.url)
        }

        let analysis = AudioAnalysis(
            contentSHA256: target.contentSHA256,
            analyzerVersion: analyzerVersion,
            bpmTag: nil,
            bpmDetected: bpm.bpmDetected,
            bpmEffective: bpm.bpmDetected,
            bpmState: .measured(confidence: bpm.confidence),
            octaveAmbiguous: bpm.octaveAmbiguous,
            integratedLUFS: loudness.integratedLUFS,
            truePeakDBTP: loudness.truePeakDBTP,
            appliedGainDB: nil,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
        let waveform = peaks.finish(contentSHA256: target.contentSHA256)
        try persist(analysis: analysis, waveform: waveform)
        onProgress?(item.trackID, analysis)
    }

    // MARK: - Persistence (one transaction per track)

    private func persist(analysis: AudioAnalysis, waveform: WaveformPeaks) throws {
        let analyzedAt = Int64(Date().timeIntervalSince1970)
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (
                    content_sha256, analyzer_version, bpm_tag, bpm_detected,
                    bpm_effective, bpm_state, octave_ambiguous, integrated_lufs,
                    true_peak_dbtp, applied_gain_db, peak_limited,
                    loudness_shortfall_lu, analyzed_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_sha256, analyzer_version) DO UPDATE SET
                    bpm_tag = excluded.bpm_tag,
                    bpm_detected = excluded.bpm_detected,
                    bpm_effective = excluded.bpm_effective,
                    bpm_state = excluded.bpm_state,
                    octave_ambiguous = excluded.octave_ambiguous,
                    integrated_lufs = excluded.integrated_lufs,
                    true_peak_dbtp = excluded.true_peak_dbtp,
                    applied_gain_db = excluded.applied_gain_db,
                    peak_limited = excluded.peak_limited,
                    loudness_shortfall_lu = excluded.loudness_shortfall_lu,
                    analyzed_at = excluded.analyzed_at
                """,
                arguments: [
                    analysis.contentSHA256,
                    analysis.analyzerVersion,
                    analysis.bpmTag,
                    analysis.bpmDetected,
                    analysis.bpmEffective,
                    Self.encoded(analysis.bpmState),
                    analysis.octaveAmbiguous ? 1 : 0,
                    analysis.integratedLUFS,
                    analysis.truePeakDBTP,
                    analysis.appliedGainDB,
                    analysis.peakLimited ? 1 : 0,
                    analysis.loudnessShortfallLU,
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
        }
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

    // MARK: - Track resolution / cache checks

    private func analyzeTarget(for trackID: UUID) -> AnalysisTarget? {
        do {
            return try store.dbWriter.read { db -> AnalysisTarget? in
                guard let row = try Row.fetchOne(
                    db,
                    sql: """
                    SELECT content_sha256, storage_mode, source_path, file_rel_path
                    FROM track WHERE id = ? AND status != 'missing'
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
                    url: url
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
