import AVFoundation
import Foundation

/// Why a loaded program stopped producing audio. The engine never resumes audio
/// by itself after one of these; the caller decides when to play again.
enum Interruption: Equatable {
    case deviceChanged
    case outputUnavailable
    case fileMissing(trackID: UUID)
    case engineStopped
}

protocol PlaybackControlling: AnyObject {
    var onInterruption: ((Interruption) -> Void)? { get set }
    var currentPositionSeconds: Double { get }
    var currentItemIndex: Int { get }
    var programDurationSeconds: Double { get }
    func load(program: [ResolvedItem], startAt index: Int)
    func play()
    func pause()
    func duck(_ on: Bool)
    func jumpToItem(_ index: Int)
    func restartCurrentItem()
    func startAt(itemIndex: Int, positionSeconds: Double)
}

/// One scheduled playback unit produced by the Task 8 scheduler: a cut of a
/// track, or a stretch of silence that fills a segment remainder. Task 8 owns
/// construction; the engine only consumes this exact shape.
struct ResolvedItem: Equatable {
    var sourceItemID: UUID
    var trackID: UUID?
    var url: URL?
    var isSilence: Bool
    var durationSeconds: Double
    var inFrame: Int64
    var outFrame: Int64
    var fadeInSeconds: Double
    var fadeOutSeconds: Double
    var transitionOutSeconds: Double
    var gainDB: Double
    var segmentID: UUID?
}

enum PlaybackEngineError: Error, Equatable {
    case renderFormatMismatch
}

/// Sample-accurate playback over AVAudioEngine.
///
/// Graph: player node -> per-item gain mixer -> master gain mixer -> main
/// mixer. Every node on the path is a plain mixer, which is a zero-latency,
/// sample-transparent path (asserted by `testGraphLatencyIsZero`). Attenuation
/// is applied as linear mixer volumes: item linear(per-item dB) * fade
/// envelope, master linear(master dB + duck offset); they compose
/// multiplicatively in linear gain (additively in dB).
///
/// Positive per-item gain cannot be represented by `outputVolume` (documented
/// 0.0...1.0), so items with `gainDB > 0` are baked into PCM instead: their
/// segment is read in bounded chunks (converting rate/channels when needed) and
/// every sample is scaled by 10^(dB/20) before scheduling. The mixer then only
/// carries the fade envelope for those items. ⚠️ Master gain stays mixer-only,
/// so positive master dB clamps to unity: the master control is an attenuation
/// control, not a boost, and that limitation is deliberate until a boost stage
/// exists.
///
/// Equal-rate, equal-channel items with gain ≤ 0 schedule `scheduleSegment`
/// against the file's frame domain, so cuts and back-to-back joins stay
/// frame-exact. Mismatched items stream through `AVAudioConverter` in bounded
/// chunks (≤8192 source frames) scheduled back-to-back on the same player;
/// conversion never buffers a whole item. Silence items schedule a zero-filled
/// buffer of the requested duration, keeping the player timeline continuous so
/// `currentItemIndex` advances through them.
///
/// Fades are linear gain envelopes on the per-item mixer, updated per render
/// block (or by a 20 ms timer in real time).
///
/// Transitions are true overlapped crossfades: when the outgoing item carries a
/// positive `transitionOutSeconds` and the next item is another track, the
/// scheduler's join is a pre-rendered **overlap buffer** holding the outgoing
/// tail mixed with the incoming head. Both sides are audible for the whole
/// overlap, each with a complementary **linear** ramp (outgoing
/// `1 - t/T`, incoming `t/T`) and each with its own per-item gain baked in; the
/// buffer is scheduled atomically in program order on the single player, so the
/// sequential-scheduler invariant and the chunked cross-rate / positive-gain
/// paths are untouched. Program duration therefore shrinks by each overlap, and
/// the incoming item's timeline entry starts at the overlap start, which keeps
/// `currentItemIndex == incoming` during the transition (the Task 4 contract).
/// Transitions apply track-to-track only: joins into or out of silence, across
/// a segment boundary, or after the last item are butt joins.
///
/// Real-time mode renders each join on a serial background queue, but always
/// enqueues the outgoing body **first**: only the next item is deferred until
/// the join lands, so item 0 and an explicit play press are never left silent.
/// A buffer that arrives after the playhead reaches the join can only cause a
/// brief gap, never reordering; a render failure degrades to a butt join and
/// the incoming item still reports a genuinely missing file. Manual-render
/// (test) mode renders synchronously so the offline harness stays deterministic.
final class PlaybackEngine: PlaybackControlling {
    var onInterruption: ((Interruption) -> Void)?

    private static let duckGainDB: Double = -12
    private static let joinEpsilonSeconds: Double = 0.000_001

    private enum EnqueueOutcome {
        case fullyQueued
        case deferred
    }

    private struct TimelineEntry {
        let index: Int
        let startSeconds: Double
        let seekSeconds: Double
        let durationSeconds: Double
        let gainDB: Double
        let bakedGain: Bool
        let fadeInSeconds: Double
        let fadeOutSeconds: Double
        let fadeOutEndGain: Double
        let appliesFades: Bool
    }

    private let graphFormat: AVAudioFormat
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let itemGain = AVAudioMixerNode()
    private let masterGain = AVAudioMixerNode()

    private var programItems: [ResolvedItem] = []
    private var timeline: [TimelineEntry] = []
    private var scheduledSilenceBuffers: [AVAudioPCMBuffer] = []
    private var scheduledOverlapBuffers: [AVAudioPCMBuffer] = []
    private var scheduledFiles: [AVAudioFile] = []
    private var crossRateStreams: [CrossRateStream] = []
    private var scheduledFromIndex = 0

    // Sequential scheduler state. `pendingIndex` is the next item to enqueue;
    // `awaitingItemCompletion` is true while a chunked item is still streaming
    // its remaining chunks onto the player node. `pendingIncomingOverlapSeconds`
    // is the head already emitted into the previous join's overlap buffer.
    private var pendingIndex = 0
    private var pendingSeekSeconds: Double = 0
    private var pendingIncomingOverlapSeconds: Double = 0
    // Overlap buffers are rendered on a serial background queue in real-time
    // mode so `load()` never decodes every join on the caller thread. The
    // scheduler chain stops at a join until its buffer is ready; manual-render
    // (test) mode renders synchronously for determinism.
    private let overlapRenderQueue = DispatchQueue(label: "PlaybackEngine.OverlapRender")
    private var preparedOverlapIndex: Int?
    private var preparedOverlapBuffer: AVAudioPCMBuffer?
    private var overlapRenderIndex: Int?
    /// Body already enqueued for this item; its outgoing join is still being
    /// rendered (or waiting on a chunked body to finish) before item+1 may be
    /// scheduled.
    private var pendingJoinIndex: Int?
    // A prepared buffer held until a chunked outgoing body is fully scheduled,
    // so its join can never be appended after a later item (manual path).
    private var deferredOverlap: (buffer: AVAudioPCMBuffer, seconds: Double, incomingIndex: Int)?

    // Test seams for exercising the asynchronous join path under manual
    // rendering: force it on, optionally gate the background decode and observe
    // its main-thread completion. Production leaves all three untouched.
    var forceAsyncOverlapRendering = false
    var overlapRenderGate: (() -> Void)?
    var overlapRenderCompletionHook: (() -> Void)?
    // Test seams for the asynchronous chunked (cross-rate/positive-gain)
    // stream path under manual rendering.
    var forceAsyncChunkedStreaming = false
    var crossRateScheduleHook: (() -> Void)?

    private var awaitingItemCompletion = false
    private var scheduleGeneration: UInt64 = 0
    private var scheduleAborted = false
    private var wantsPlay = false
    private let schedulingLock = NSRecursiveLock()

    private var masterGainDB: Double = 0
    private var duckHeld = false
    private var manualRendering = false
    private var lastObservedPlayerSeconds: Double = 0
    private var needsReschedule = false
    private var interruptedIndex = 0
    private var interruptedPosition: Double = 0
    private var activityToken: NSObjectProtocol?
    private var gainTimer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []

    init(format: AVAudioFormat? = nil) {
        graphFormat = format
            ?? AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

        engine.attach(player)
        engine.attach(itemGain)
        engine.attach(masterGain)
        engine.connect(player, to: itemGain, format: graphFormat)
        engine.connect(itemGain, to: masterGain, format: graphFormat)
        engine.connect(masterGain, to: engine.mainMixerNode, format: graphFormat)

        itemGain.outputVolume = 1
        masterGain.outputVolume = 1
        observeInterruptions()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        gainTimer?.cancel()
        endActivity()
    }

    // MARK: - PlaybackControlling

    func load(program: [ResolvedItem], startAt index: Int) {
        stopGainTimer()
        endActivity()
        wantsPlay = false
        programItems = program
        guard !program.isEmpty else {
            stopAndCancelScheduling()
            timeline.removeAll()
            scheduledSilenceBuffers.removeAll()
            scheduledOverlapBuffers.removeAll()
            scheduledFiles.removeAll()
            scheduledFromIndex = 0
            pendingIncomingOverlapSeconds = 0
            resetOverlapPreparation()
            lastObservedPlayerSeconds = 0
            return
        }
        schedule(from: min(max(index, 0), program.count - 1), offsetSeconds: 0)
    }

    func play() {
        guard !programItems.isEmpty else { return }
        // Explicit play press only. If the outgoing body is already queued this
        // starts immediately; if the program is still waiting on the first join
        // render, the intent is honoured when buffers land (never autoplay:
        // interruption/restore/launch paths do not set this).
        wantsPlay = true
        if needsReschedule {
            // The engine stops and loses scheduled audio on a configuration
            // change; rebuild the queue from the captured hold point only when
            // the caller explicitly presses play.
            schedule(from: interruptedIndex, offsetSeconds: interruptedPosition)
        }
        startPlaybackIfWanted()
    }

    private func startPlaybackIfWanted() {
        guard wantsPlay, !timeline.isEmpty, !programItems.isEmpty, !player.isPlaying else { return }

        if !manualRendering, engine.outputNode.outputFormat(forBus: 0).sampleRate == 0 {
            wantsPlay = false
            onInterruption?(.outputUnavailable)
            return
        }

        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                wantsPlay = false
                onInterruption?(.engineStopped)
                return
            }
        }

        beginActivity()
        updateGains(at: playbackSeconds())
        player.play()
        startGainTimer()
    }

    func pause() {
        wantsPlay = false
        lastObservedPlayerSeconds = playbackSeconds()
        player.pause()
        stopGainTimer()
        endActivity()
    }

    func duck(_ on: Bool) {
        setDuckHeld(on)
    }

    func jumpToItem(_ index: Int) {
        guard !programItems.isEmpty else { return }
        let wasPlaying = player.isPlaying
        let clamped = min(max(index, 0), programItems.count - 1)
        schedule(from: clamped, offsetSeconds: 0)
        if wasPlaying { play() }
    }

    func restartCurrentItem() {
        jumpToItem(currentItemIndex)
    }

    // MARK: - Transport extensions

    /// Sum of every node's latency in the connected graph. Frame-exact cuts
    /// require this to be zero; the test harness asserts it.
    var graphLatencySeconds: TimeInterval {
        player.latency
            + itemGain.latency
            + masterGain.latency
            + engine.mainMixerNode.latency
            + engine.outputNode.latency
    }

    /// True while the player node is actively producing audio. Live uses this
    /// (with the position at the last item's end) for its stop-and-hold.
    var isPlaying: Bool { player.isPlaying }

    /// Paused-position and item progression consumed by Task 4 and the Live UI.
    var currentPositionSeconds: Double {
        guard let entry = entry(at: playbackSeconds()) ?? timeline.last else { return 0 }
        let elapsed = max(0, playbackSeconds() - entry.startSeconds)
        return min(entry.seekSeconds + elapsed, entry.seekSeconds + entry.durationSeconds)
    }

    var currentItemIndex: Int {
        guard !timeline.isEmpty else {
            return min(max(scheduledFromIndex, 0), max(programItems.count - 1, 0))
        }
        return (entry(at: playbackSeconds()) ?? timeline.last!).index
    }

    /// Audible length of the loaded program: the sum of item durations minus
    /// every overlapped transition. A zero-transition program is the plain sum.
    var programDurationSeconds: Double {
        guard !programItems.isEmpty else { return 0 }
        var total = 0.0
        for index in programItems.indices {
            total += programItems[index].durationSeconds
            if index + 1 < programItems.count {
                total -= outgoingOverlapSeconds(at: index)
            }
        }
        return max(total, 0)
    }

    /// Restore path: schedule `itemIndex` paused at `positionSeconds` into that
    /// item, honoring the item's cut `inFrame`. The offset frame is derived at
    /// the file's sample rate.
    func startAt(itemIndex: Int, positionSeconds: Double) {
        guard !programItems.isEmpty else { return }
        wantsPlay = false
        player.pause()
        stopGainTimer()
        endActivity()
        let clamped = min(max(itemIndex, 0), programItems.count - 1)
        schedule(from: clamped, offsetSeconds: max(positionSeconds, 0))
    }

    /// Master volume in dB. Composes additively with the duck offset.
    ///
    /// ⚠️ Applied through a mixer whose `outputVolume` is 0.0...1.0, so
    /// positive values clamp to unity. Master is an attenuation control; only
    /// per-item positive gain is PCM-scaled (see the class doc).
    func setMasterGainDB(_ db: Double) {
        masterGainDB = db
        applyMasterGain()
    }

    /// Duck = -12 dB while held, restored on release.
    func setDuckHeld(_ held: Bool) {
        duckHeld = held
        applyMasterGain()
    }

    // MARK: - Manual (offline) rendering for tests

    func enableManualRendering(
        format: AVAudioFormat,
        maximumFrameCount: AVAudioFrameCount
    ) throws {
        guard format.sampleRate == graphFormat.sampleRate,
              format.channelCount == graphFormat.channelCount else {
            throw PlaybackEngineError.renderFormatMismatch
        }
        manualRendering = true
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maximumFrameCount)
    }

    @discardableResult
    func renderOffline(
        _ frameCount: AVAudioFrameCount,
        to buffer: AVAudioPCMBuffer
    ) throws -> AVAudioEngineManualRenderingStatus {
        updateGains(at: playbackSeconds())
        return try engine.renderOffline(frameCount, to: buffer)
    }

    // MARK: - Sequential scheduler
    //
    // Invariant: the player node queue is always in program order. Item N+1 is
    // not enqueued until item N is FULLY enqueued:
    //   • fast path (scheduleSegment) and silence buffer are atomic -> the loop
    //     immediately enqueues item N+1, preserving sample-contiguous joins;
    //   • chunked items (rate conversion and/or positive gain) refill from
    //     `.dataRendered`, so their `onFullyScheduled` callback resumes the same
    //     loop only after the end-of-stream chunk has been enqueued. Refill
    //     chunks can therefore never append after a later item.
    // All reschedule paths (load/startAt/jump/restart/interruption rebuild) use
    // this one scheduler, guarded by `scheduleGeneration` so stale callbacks are
    // ignored.

    private func schedule(from startIndex: Int, offsetSeconds: Double) {
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        player.stop()
        cancelScheduling()
        timeline.removeAll()
        scheduledSilenceBuffers.removeAll()
        scheduledOverlapBuffers.removeAll()
        scheduledFiles.removeAll()
        lastObservedPlayerSeconds = 0
        needsReschedule = false
        scheduleAborted = false
        awaitingItemCompletion = false
        resetOverlapPreparation()
        pendingIncomingOverlapSeconds = 0
        scheduleGeneration &+= 1
        scheduledFromIndex = startIndex
        pendingIndex = startIndex
        pendingSeekSeconds = offsetSeconds
        guard startIndex < programItems.count else { return }
        scheduleNextItem()
        updateGains(at: 0)
    }

    private func stopAndCancelScheduling() {
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        player.stop()
        cancelScheduling()
    }

    private func cancelScheduling() {
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        for stream in crossRateStreams { stream.cancel() }
        crossRateStreams.removeAll()
        scheduleGeneration &+= 1
        awaitingItemCompletion = false
        pendingJoinIndex = nil
        overlapRenderIndex = nil
        preparedOverlapIndex = nil
        preparedOverlapBuffer = nil
    }

    private func resetOverlapPreparation() {
        preparedOverlapIndex = nil
        preparedOverlapBuffer = nil
        overlapRenderIndex = nil
        pendingJoinIndex = nil
        deferredOverlap = nil
    }

    private func scheduleNextItem() {
        // An explicit play press may have arrived while the first join was still
        // rendering; start as soon as anything is queued.
        defer { startPlaybackIfWanted() }
        while pendingIndex < programItems.count, !scheduleAborted {
            let index = pendingIndex
            let requestedOverlap = outgoingOverlapSeconds(at: index)

            if requestedOverlap > 0,
               !manualRendering || forceAsyncOverlapRendering,
               preparedOverlapIndex != index {
                // Enqueue the outgoing body FIRST so item 0 always puts audio on
                // the queue; only item+1 is deferred until the join lands. The
                // body omits the tail the join will supply.
                let seekSeconds = pendingSeekSeconds
                let incomingOverlapSeconds = pendingIncomingOverlapSeconds
                pendingSeekSeconds = 0
                pendingIncomingOverlapSeconds = 0
                pendingIndex += 1
                pendingJoinIndex = index
                if enqueueItem(
                    at: index,
                    seekSeconds: seekSeconds,
                    incomingOverlapSeconds: incomingOverlapSeconds,
                    overlapBuffer: nil,
                    outgoingOverlapSeconds: requestedOverlap
                ) == .deferred {
                    awaitingItemCompletion = true
                }
                if !scheduleAborted, overlapRenderIndex != index {
                    startOverlapRender(at: index, seconds: requestedOverlap)
                }
                advancePendingJoinIfReady()
                return
            }

            var overlapBuffer: AVAudioPCMBuffer?
            if requestedOverlap > 0 {
                if preparedOverlapIndex == index {
                    overlapBuffer = preparedOverlapBuffer
                    preparedOverlapIndex = nil
                    preparedOverlapBuffer = nil
                } else if manualRendering {
                    // Deterministic harness path: no async join is ever pending.
                    overlapBuffer = renderOverlapBuffer(
                        outgoing: programItems[index],
                        incoming: programItems[index + 1],
                        seconds: requestedOverlap
                    )
                }
            }
            let appliedOutgoingOverlap = overlapBuffer == nil ? 0 : requestedOverlap
            let seekSeconds = pendingSeekSeconds
            let incomingOverlapSeconds = pendingIncomingOverlapSeconds
            pendingSeekSeconds = 0
            pendingIncomingOverlapSeconds = 0
            pendingIndex += 1
            if enqueueItem(
                at: index,
                seekSeconds: seekSeconds,
                incomingOverlapSeconds: incomingOverlapSeconds,
                overlapBuffer: overlapBuffer,
                outgoingOverlapSeconds: appliedOutgoingOverlap
            ) == .deferred {
                awaitingItemCompletion = true
                return
            }
        }
    }

    /// Schedules item N's join and resumes the chain once BOTH its body is fully
    /// enqueued and its join render has completed. A failed render becomes a
    /// butt join (the omitted tail is appended without a ramp) and the incoming
    /// item still reports a genuinely missing file through its own enqueue.
    private func advancePendingJoinIfReady() {
        guard !scheduleAborted,
              let joinIndex = pendingJoinIndex,
              !awaitingItemCompletion,
              preparedOverlapIndex == joinIndex else { return }
        let requested = outgoingOverlapSeconds(at: joinIndex)
        let buffer = preparedOverlapBuffer
        preparedOverlapIndex = nil
        preparedOverlapBuffer = nil
        pendingJoinIndex = nil
        if let buffer {
            let actual = scheduleOverlapBuffer(buffer, seconds: requested, incomingIndex: joinIndex + 1)
            pendingIncomingOverlapSeconds = actual
        } else {
            scheduleButtJoinTailFallback(at: joinIndex, seconds: requested)
            pendingIncomingOverlapSeconds = 0
        }
        scheduleNextItem()
    }

    /// Renders one join off the scheduling path. The two resolved items are
    /// snapshotted on main first, so the background pass never reads mutable
    /// engine state; a stale result is discarded by the generation guard.
    private func startOverlapRender(at index: Int, seconds: Double) {
        guard index + 1 < programItems.count else { return }
        let outgoing = programItems[index]
        let incoming = programItems[index + 1]
        let generation = scheduleGeneration
        overlapRenderIndex = index
        overlapRenderQueue.async { [weak self] in
            self?.overlapRenderGate?()
            let buffer = self?.renderOverlapBuffer(outgoing: outgoing, incoming: incoming, seconds: seconds)
            DispatchQueue.main.async {
                guard let self, self.scheduleGeneration == generation else { return }
                self.overlapRenderIndex = nil
                self.preparedOverlapIndex = index
                self.preparedOverlapBuffer = buffer
                self.overlapRenderCompletionHook?()
                self.advancePendingJoinIfReady()
            }
        }
    }

    /// Butt-join fallback when a join render fails: append the outgoing tail
    /// that the body omitted (no ramp), preserving program order and gain.
    private func scheduleButtJoinTailFallback(at index: Int, seconds: Double) {
        guard index < programItems.count, seconds > 0 else { return }
        let item = programItems[index]
        guard !item.isSilence,
              let url = item.url,
              let file = try? AVAudioFile(forReading: url) else { return }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return }
        let tailFrames = Int64((seconds * rate).rounded())
        let tailEnd = min(item.outFrame, file.length)
        let tailStart = max(tailEnd - tailFrames, item.inFrame)
        guard tailStart < tailEnd else { return }
        let graphFrames = Int((seconds * graphFormat.sampleRate).rounded())
        guard graphFrames > 0,
              let buffer = readGraphBuffer(
                file: file,
                startFrame: tailStart,
                frameCount: Int64(tailFrames),
                graphFrames: graphFrames
              ),
              let channels = buffer.floatChannelData else { return }

        let bakesGain = item.gainDB > 0
        if bakesGain {
            let gain = Float(pow(10, item.gainDB / 20))
            let frames = Int(buffer.frameLength)
            for channel in 0..<Int(graphFormat.channelCount) {
                for frame in 0..<frames {
                    channels[channel][frame] *= gain
                }
            }
        }
        scheduledOverlapBuffers.append(buffer)
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        let duration = Double(buffer.frameLength) / graphFormat.sampleRate
        let start = timeline.last.map { $0.startSeconds + $0.durationSeconds } ?? 0
        timeline.append(TimelineEntry(
            index: index,
            startSeconds: start,
            seekSeconds: max(item.durationSeconds - seconds, 0),
            durationSeconds: duration,
            gainDB: item.gainDB,
            bakedGain: bakesGain,
            fadeInSeconds: 0,
            fadeOutSeconds: item.fadeOutSeconds,
            fadeOutEndGain: 0,
            appliesFades: true
        ))
    }

    private func enqueueItem(
        at index: Int,
        seekSeconds: Double,
        incomingOverlapSeconds: Double,
        overlapBuffer: AVAudioPCMBuffer?,
        outgoingOverlapSeconds: Double
    ) -> EnqueueOutcome {
        let item = programItems[index]
        let appliedOutgoingOverlap = outgoingOverlapSeconds

        if item.isSilence {
            let seek = min(max(seekSeconds, 0), item.durationSeconds)
            let remaining = max(item.durationSeconds - seek, 0)
            let frames = AVAudioFrameCount((remaining * graphFormat.sampleRate).rounded())
            guard frames > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: graphFormat, frameCapacity: frames) else {
                return .fullyQueued
            }
            buffer.frameLength = frames
            if let channels = buffer.floatChannelData {
                for channel in 0..<Int(graphFormat.channelCount) {
                    memset(channels[channel], 0, Int(frames) * MemoryLayout<Float>.size)
                }
            }
            scheduledSilenceBuffers.append(buffer)
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            appendTimeline(
                index: index,
                durationSeconds: Double(frames) / graphFormat.sampleRate,
                seekSeconds: seek,
                item: item,
                bakedGain: false,
                incomingOverlapSeconds: 0,
                outgoingOverlapSeconds: 0
            )
            return .fullyQueued
        }

        guard let url = item.url else {
            handleMissing(trackID: item.trackID)
            return .fullyQueued
        }
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            handleMissing(trackID: item.trackID)
            return .fullyQueued
        }

        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else {
            handleMissing(trackID: item.trackID)
            return .fullyQueued
        }

        var startFrame = item.inFrame
        var spanFrames = item.outFrame > item.inFrame
            ? item.outFrame - item.inFrame
            : Int64((item.durationSeconds * sampleRate).rounded())
        spanFrames = min(spanFrames, max(file.length - startFrame, 0))

        // The head was already emitted into the previous join's overlap buffer.
        let incomingSkip = min(Int64((incomingOverlapSeconds * sampleRate).rounded()), spanFrames)
        startFrame += incomingSkip
        spanFrames -= incomingSkip
        // The tail is emitted by this item's overlap buffer into the next item.
        let outgoingSkip = min(Int64((appliedOutgoingOverlap * sampleRate).rounded()), spanFrames)
        spanFrames -= outgoingSkip

        var offsetSeconds: Double = 0
        if seekSeconds > 0 {
            let offsetFrames = min(Int64((seekSeconds * sampleRate).rounded()), spanFrames)
            startFrame += offsetFrames
            spanFrames -= offsetFrames
            offsetSeconds = Double(offsetFrames) / sampleRate
        }
        guard spanFrames > 0 else {
            return scheduleOverlapIfNeeded(
                overlapBuffer,
                seconds: appliedOutgoingOverlap,
                incomingIndex: index + 1,
                outcome: .fullyQueued
            ).0
        }

        let localSeek = incomingOverlapSeconds + offsetSeconds
        scheduledFiles.append(file)
        let frameCount = AVAudioFrameCount(min(spanFrames, Int64(AVAudioFrameCount.max)))
        let needsConversion = file.processingFormat.sampleRate != graphFormat.sampleRate
            || file.processingFormat.channelCount != graphFormat.channelCount
        let bakesPositiveGain = item.gainDB > 0

        if needsConversion || bakesPositiveGain {
            var converter: AVAudioConverter?
            if needsConversion {
                guard let made = AVAudioConverter(
                    from: file.processingFormat,
                    to: graphFormat
                ) else {
                    handleMissing(trackID: item.trackID)
                    return .fullyQueued
                }
                // .none avoids extra priming frames so the item's frame span and
                // journaled position stay aligned; the tail is flushed with an
                // explicit end-of-stream call in CrossRateStream.
                made.primeMethod = .none
                converter = made
            }
            let gain = bakesPositiveGain ? pow(10, item.gainDB / 20) : 1.0
            let generation = scheduleGeneration
            let stream = CrossRateStream(
                player: player,
                file: file,
                converter: converter,
                sourceFormat: file.processingFormat,
                outputFormat: graphFormat,
                schedulingLock: schedulingLock,
                startFrame: startFrame,
                frameCount: Int64(frameCount),
                gain: Float(gain),
                wholeItemPreload: manualRendering && !forceAsyncChunkedStreaming,
                scheduleHook: crossRateScheduleHook,
                onFullyScheduled: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self,
                              self.scheduleGeneration == generation,
                              self.awaitingItemCompletion else { return }
                        self.awaitingItemCompletion = false
                        if self.pendingJoinIndex != nil {
                            self.advancePendingJoinIfReady()
                            return
                        }
                        if let deferred = self.deferredOverlap {
                            self.deferredOverlap = nil
                            let actual = self.scheduleOverlapBuffer(
                                deferred.buffer,
                                seconds: deferred.seconds,
                                incomingIndex: deferred.incomingIndex
                            )
                            self.pendingIncomingOverlapSeconds = actual
                        }
                        self.scheduleNextItem()
                    }
                },
                onError: { [weak self] in self?.handleStreamError(trackID: item.trackID) }
            )
            crossRateStreams.append(stream)
            appendTimeline(
                index: index,
                durationSeconds: Double(frameCount) / sampleRate,
                seekSeconds: localSeek,
                item: item,
                bakedGain: bakesPositiveGain,
                incomingOverlapSeconds: incomingOverlapSeconds,
                outgoingOverlapSeconds: appliedOutgoingOverlap
            )
            stream.start()
            let outcome: EnqueueOutcome = stream.isFullyScheduled ? .fullyQueued : .deferred
            return scheduleOverlapIfNeeded(
                overlapBuffer,
                seconds: appliedOutgoingOverlap,
                incomingIndex: index + 1,
                outcome: outcome
            ).0
        }

        player.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: frameCount,
            at: nil,
            completionHandler: nil
        )
        appendTimeline(
            index: index,
            durationSeconds: Double(frameCount) / sampleRate,
            seekSeconds: localSeek,
            item: item,
            bakedGain: false,
            incomingOverlapSeconds: incomingOverlapSeconds,
            outgoingOverlapSeconds: appliedOutgoingOverlap
        )
        return scheduleOverlapIfNeeded(
            overlapBuffer,
            seconds: appliedOutgoingOverlap,
            incomingIndex: index + 1,
            outcome: .fullyQueued
        ).0
    }

    /// Schedules the overlap buffer in program order. Atomic bodies append it
    /// immediately; chunked bodies defer it until their final chunk is
    /// enqueued, so refills can never append after a later item.
    private func scheduleOverlapIfNeeded(
        _ buffer: AVAudioPCMBuffer?,
        seconds: Double,
        incomingIndex: Int,
        outcome: EnqueueOutcome
    ) -> (EnqueueOutcome, Double) {
        guard let buffer, seconds > 0 else { return (outcome, 0) }
        if outcome == .fullyQueued {
            let actual = scheduleOverlapBuffer(buffer, seconds: seconds, incomingIndex: incomingIndex)
            pendingIncomingOverlapSeconds = actual
            return (.fullyQueued, actual)
        }
        deferredOverlap = (buffer, seconds, incomingIndex)
        return (.deferred, seconds)
    }

    @discardableResult
    private func scheduleOverlapBuffer(
        _ buffer: AVAudioPCMBuffer,
        seconds: Double,
        incomingIndex: Int
    ) -> Double {
        scheduledOverlapBuffers.append(buffer)
        player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        let actual = Double(buffer.frameLength) / graphFormat.sampleRate
        let start = timeline.last.map { $0.startSeconds + $0.durationSeconds } ?? 0
        timeline.append(TimelineEntry(
            index: incomingIndex,
            startSeconds: start,
            seekSeconds: 0,
            durationSeconds: actual,
            gainDB: 0,
            bakedGain: true,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            fadeOutEndGain: 0,
            appliesFades: false
        ))
        return actual
    }

    private static func clampTransition(
        _ seconds: Double,
        outgoingDuration: Double,
        incomingDuration: Double
    ) -> Double {
        guard seconds > 0 else { return 0 }
        return min(seconds, max(outgoingDuration, 0), max(incomingDuration, 0))
    }

    /// Overlap length for item `index` -> `index+1`: track-to-track only, never
    /// negative, and re-clamped to both audible durations (the scheduler already
    /// applies the same rule; this is defence in depth).
    private func outgoingOverlapSeconds(at index: Int) -> Double {
        guard index + 1 < programItems.count else { return 0 }
        let outgoing = programItems[index]
        let incoming = programItems[index + 1]
        guard !outgoing.isSilence, !incoming.isSilence,
              outgoing.segmentID == nil, incoming.segmentID == nil,
              outgoing.url != nil, incoming.url != nil,
              outgoing.transitionOutSeconds > 0 else { return 0 }
        let clamped = Self.clampTransition(
            outgoing.transitionOutSeconds,
            outgoingDuration: outgoing.durationSeconds,
            incomingDuration: incoming.durationSeconds
        )
        let frames = (clamped * graphFormat.sampleRate).rounded()
        return max(frames, 0) / graphFormat.sampleRate
    }

    /// Renders one join into a graph-format buffer. Gain law is
    /// `ramp × stored-fade` composed, not replaced:
    /// - outgoing `(1 - t/T) × fadeOutGain(remaining = T - t)`
    /// - incoming `(t/T) × fadeInGain(local = t)`
    /// where a stored fade gain is `min(remaining / fadeDuration, 1)`. The
    /// corresponding body entries use the same envelope (incoming through its
    /// local seek, outgoing through the fade span/end-gain pair), so the stored
    /// fades stay continuous across the join. Linear complementary ramps;
    /// positive per-item gain is baked here as on the body path.
    private func renderOverlapBuffer(
        outgoing: ResolvedItem,
        incoming: ResolvedItem,
        seconds: Double
    ) -> AVAudioPCMBuffer? {
        guard !outgoing.isSilence, !incoming.isSilence,
              let outgoingURL = outgoing.url, let incomingURL = incoming.url else { return nil }
        guard let outgoingFile = try? AVAudioFile(forReading: outgoingURL),
              let incomingFile = try? AVAudioFile(forReading: incomingURL) else { return nil }

        let graphFrames = AVAudioFrameCount(max((seconds * graphFormat.sampleRate).rounded(), 1))
        let outgoingRate = outgoingFile.processingFormat.sampleRate
        let incomingRate = incomingFile.processingFormat.sampleRate
        guard outgoingRate > 0, incomingRate > 0, seconds > 0 else { return nil }
        let tailFrames = Int64(max((seconds * outgoingRate).rounded(), 1))
        let headFrames = Int64(max((seconds * incomingRate).rounded(), 1))
        let tailStart = max(min(outgoing.outFrame, outgoingFile.length) - tailFrames, outgoing.inFrame)
        let headStart = max(incoming.inFrame, 0)

        guard let tail = readGraphBuffer(
                file: outgoingFile,
                startFrame: tailStart,
                frameCount: tailFrames,
                graphFrames: Int(graphFrames)
            ),
            let head = readGraphBuffer(
                file: incomingFile,
                startFrame: headStart,
                frameCount: headFrames,
                graphFrames: Int(graphFrames)
            ),
            let output = AVAudioPCMBuffer(pcmFormat: graphFormat, frameCapacity: graphFrames),
            let outputChannels = output.floatChannelData,
            let tailChannels = tail.floatChannelData,
            let headChannels = head.floatChannelData else { return nil }

        output.frameLength = graphFrames
        let count = Int(graphFrames)
        let outgoingGain = Float(pow(10, outgoing.gainDB / 20))
        let incomingGain = Float(pow(10, incoming.gainDB / 20))
        let transition = seconds
        let outgoingFade = outgoing.fadeOutSeconds
        let incomingFade = incoming.fadeInSeconds
        for channel in 0..<Int(graphFormat.channelCount) {
            for frame in 0..<count {
                let local = Double(frame) / graphFormat.sampleRate
                let rampOut = min(max(1 - local / transition, 0), 1)
                let rampIn = min(max(local / transition, 0), 1)
                let fadeOutGain = outgoingFade > 0
                    ? min(max((transition - local) / outgoingFade, 0), 1)
                    : 1
                let fadeInGain = incomingFade > 0
                    ? min(max(local / incomingFade, 0), 1)
                    : 1
                let value = tailChannels[channel][frame] * outgoingGain
                        * Float(rampOut * fadeOutGain)
                    + headChannels[channel][frame] * incomingGain
                        * Float(rampIn * fadeInGain)
                outputChannels[channel][frame] = value
            }
        }
        return output
    }

    /// Reads `frameCount` source frames into a graph-format buffer of exactly
    /// `graphFrames` frames, converting rate/channels when needed and zero-
    /// padding any shortfall. Synchronous and bounded by one transition.
    private func readGraphBuffer(
        file: AVAudioFile,
        startFrame: Int64,
        frameCount: Int64,
        graphFrames: Int
    ) -> AVAudioPCMBuffer? {
        guard frameCount > 0, graphFrames > 0 else { return nil }
        let sourceFormat = file.processingFormat
        file.framePosition = AVAudioFramePosition(max(startFrame, 0))
        let readFrames = AVAudioFrameCount(min(frameCount, Int64(AVAudioFrameCount.max)))
        guard let input = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: readFrames
        ) else { return nil }
        do {
            try file.read(into: input, frameCount: readFrames)
        } catch {
            return nil
        }
        guard input.frameLength > 0 else { return nil }

        guard let graph = AVAudioPCMBuffer(
            pcmFormat: graphFormat,
            frameCapacity: AVAudioFrameCount(graphFrames)
        ), let destination = graph.floatChannelData else { return nil }

        let source: AVAudioPCMBuffer?
        if sourceFormat.sampleRate == graphFormat.sampleRate,
           sourceFormat.channelCount == graphFormat.channelCount {
            source = input
        } else {
            guard let converter = AVAudioConverter(from: sourceFormat, to: graphFormat) else {
                return nil
            }
            converter.primeMethod = .none
            let capacity = AVAudioFrameCount(
                (Double(input.frameLength) * graphFormat.sampleRate / sourceFormat.sampleRate).rounded(.up)
            ) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: graphFormat, frameCapacity: capacity) else {
                return nil
            }
            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
                if supplied {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                inputStatus.pointee = .haveData
                return input
            }
            if conversionError != nil || status == .error { return nil }
            source = converted
        }
        guard let source, let sourceChannels = source.floatChannelData else { return nil }

        let frames = min(Int(source.frameLength), graphFrames)
        guard frames > 0 else { return nil }
        for channel in 0..<Int(graphFormat.channelCount) {
            memcpy(destination[channel], sourceChannels[channel], frames * MemoryLayout<Float>.size)
            if frames < graphFrames {
                memset(
                    destination[channel].advanced(by: frames),
                    0,
                    (graphFrames - frames) * MemoryLayout<Float>.size
                )
            }
        }
        graph.frameLength = AVAudioFrameCount(graphFrames)
        return graph
    }

    private func appendTimeline(
        index: Int,
        durationSeconds: Double,
        seekSeconds: Double,
        item: ResolvedItem,
        bakedGain: Bool,
        incomingOverlapSeconds: Double,
        outgoingOverlapSeconds: Double
    ) {
        let start = timeline.last.map { $0.startSeconds + $0.durationSeconds } ?? 0
        let appliesFades = !item.isSilence
        // Incoming stored fade-in is evaluated against item-local time, which
        // the body seek already advances past the overlap, so it continues the
        // overlap's composed envelope instead of restarting.
        let fadeIn = appliesFades ? item.fadeInSeconds : 0
        // Outgoing stored fade-out continues through the body up to the
        // overlap's start; if it is longer than the overlap, the remainder
        // ramps to `overlap/fadeOut` instead of dipping to silence.
        let fadeOut: Double
        let fadeOutEndGain: Double
        if appliesFades, outgoingOverlapSeconds > 0 {
            if item.fadeOutSeconds > outgoingOverlapSeconds {
                fadeOut = item.fadeOutSeconds - outgoingOverlapSeconds
                fadeOutEndGain = outgoingOverlapSeconds / item.fadeOutSeconds
            } else {
                fadeOut = 0
                fadeOutEndGain = 0
            }
        } else {
            fadeOut = appliesFades ? item.fadeOutSeconds : 0
            fadeOutEndGain = 0
        }
        timeline.append(TimelineEntry(
            index: index,
            startSeconds: start,
            seekSeconds: seekSeconds,
            durationSeconds: durationSeconds,
            gainDB: item.gainDB,
            bakedGain: bakedGain,
            fadeInSeconds: fadeIn,
            fadeOutSeconds: fadeOut,
            fadeOutEndGain: fadeOutEndGain,
            appliesFades: appliesFades
        ))
    }

    // MARK: - Failures

    private func handleMissing(trackID: UUID?) {
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        scheduleAborted = true
        wantsPlay = false
        scheduleGeneration &+= 1
        awaitingItemCompletion = false
        resetOverlapPreparation()
        pendingIncomingOverlapSeconds = 0
        for stream in crossRateStreams { stream.cancel() }
        player.stop()
        if engine.isRunning { engine.pause() }
        stopGainTimer()
        endActivity()
        onInterruption?(trackID.map { .fileMissing(trackID: $0) } ?? .engineStopped)
    }

    private func handleStreamError(trackID: UUID?) {
        handleMissing(trackID: trackID)
    }

    // MARK: - Clock

    private func playbackSeconds() -> Double {
        guard player.isPlaying,
              let nodeTime = player.lastRenderTime,
              nodeTime.isSampleTimeValid || nodeTime.isHostTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else {
            return lastObservedPlayerSeconds
        }
        let seconds = Double(playerTime.sampleTime) / playerTime.sampleRate
        if seconds >= 0 { lastObservedPlayerSeconds = seconds }
        return lastObservedPlayerSeconds
    }

    private func entry(at seconds: Double) -> TimelineEntry? {
        guard !timeline.isEmpty else { return nil }
        var result = timeline[0]
        for entry in timeline {
            if entry.startSeconds <= seconds + Self.joinEpsilonSeconds {
                result = entry
            } else {
                break
            }
        }
        return result
    }

    // MARK: - Gains

    private func updateGains(at seconds: Double) {
        guard let entry = entry(at: seconds) else {
            itemGain.outputVolume = 1
            applyMasterGain()
            return
        }

        var fadeAmplitude = 1.0
        if entry.appliesFades {
            let elapsed = max(0, seconds - entry.startSeconds)
            let elapsedInItem = entry.seekSeconds + elapsed
            let remaining = max(entry.durationSeconds - elapsed, 0)
            if entry.fadeInSeconds > 0, elapsedInItem < entry.fadeInSeconds {
                fadeAmplitude *= max(elapsedInItem / entry.fadeInSeconds, 0)
            }
            if entry.fadeOutSeconds > 0 {
                let progress = min(max(remaining / entry.fadeOutSeconds, 0), 1)
                fadeAmplitude *= entry.fadeOutEndGain
                    + (1 - entry.fadeOutEndGain) * progress
            }
        }

        // Positive gain is already baked into the PCM; the mixer only carries
        // the fade envelope for those items.
        let baseVolume = entry.bakedGain ? 1.0 : Double(Self.dbToLinear(entry.gainDB))
        itemGain.outputVolume = Float(baseVolume * fadeAmplitude)
        applyMasterGain()
    }

    private func applyMasterGain() {
        let db = masterGainDB + (duckHeld ? Self.duckGainDB : 0)
        masterGain.outputVolume = Self.dbToLinear(db)
    }

    /// Linear mixer gain for an attenuation dB value. `AVAudioMixerNode`'s
    /// `outputVolume` is documented 0.0...1.0, so positive dB clamps to unity.
    /// Per-item positive gain never goes through this (it is PCM-scaled);
    /// positive master dB is intentionally unsupported here (documented ⚠️).
    private static func dbToLinear(_ db: Double) -> Float {
        Float(min(1.0, max(0.0, pow(10, db / 20))))
    }

    private func startGainTimer() {
        stopGainTimer()
        guard !manualRendering else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.02, repeating: 0.02, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.updateGains(at: self.playbackSeconds())
        }
        timer.resume()
        gainTimer = timer
    }

    private func stopGainTimer() {
        gainTimer?.cancel()
        gainTimer = nil
    }

    // MARK: - App Nap defense

    private func beginActivity() {
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Fitness playlist playback"
        )
    }

    private func endActivity() {
        guard let token = activityToken else { return }
        ProcessInfo.processInfo.endActivity(token)
        activityToken = nil
    }

    // MARK: - Interruption notifications

    private func observeInterruptions() {
        let center = NotificationCenter.default
        let engineObserver = center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let unavailable = self.engine.outputNode.outputFormat(forBus: 0).sampleRate == 0
            self.handleInterruption(unavailable ? .outputUnavailable : .deviceChanged)
        }
        observers.append(engineObserver)

        // macOS has no AVAudioSession, but the media-services reset notification
        // is still posted by the audio stack under this name.
        let mediaServicesObserver = center.addObserver(
            forName: Notification.Name("AVAudioSessionMediaServicesWereResetNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleInterruption(.engineStopped)
        }
        observers.append(mediaServicesObserver)
    }

    private func handleInterruption(_ interruption: Interruption) {
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        interruptedIndex = currentItemIndex
        interruptedPosition = currentPositionSeconds
        wantsPlay = false
        cancelScheduling()
        player.pause()
        if engine.isRunning { engine.pause() }
        needsReschedule = true
        stopGainTimer()
        endActivity()
        onInterruption?(interruption)
    }
}

/// Streams one item in bounded source chunks and schedules each graph-format
/// buffer back-to-back on the player. Handles three jobs in the same loop:
/// sample-rate/channel conversion (`AVAudioConverter`), positive per-item gain
/// (PCM scaling), or both.
///
/// Real-time mode keeps at most `maxQueuedChunks` chunks queued and refills on
/// `.dataRendered`; `onFullyScheduled` fires once the end-of-stream chunk has
/// been enqueued, which is the signal the sequential scheduler uses to enqueue
/// the next item. Test/manual mode preloads the item's chunks synchronously so
/// offline rendering does not depend on real-time completion callbacks.
///
/// ⚠️ Converter delay: the resampler's internal filter latency is not zero.
/// `primeMethod = .none` avoids extra leading frames and the tail is flushed
/// with `.endOfStream`, but the total converted length can differ from the
/// source frame count by a few samples, so cross-rate boundary exactness is
/// approximate (asserted with tolerance). Item advancement stays
/// timeline-based (source frames / source rate), not completion-counted, so a
/// converter delay cannot stall progression.
private final class CrossRateStream {
    private let player: AVAudioPlayerNode
    private let file: AVAudioFile
    private let converter: AVAudioConverter?
    private let sourceFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let schedulingLock: NSRecursiveLock
    private let gain: Float
    private let startFrame: Int64
    private let wholeItemPreload: Bool
    private let scheduleHook: (() -> Void)?
    private let onFullyScheduled: (() -> Void)?
    private let onError: (() -> Void)?

    private let sourceChunkFrames: AVAudioFrameCount = 8192
    private let maxQueuedChunks = 4
    private let queue = DispatchQueue(label: "PlaybackEngine.CrossRateStream")

    private var remainingSourceFrames: Int64
    private var remainingOutputFrames: Int64
    private var finishedReading = false
    private var flushed = false
    private var queuedChunks = 0
    private var cancelled = false
    private var reportedError = false
    private(set) var isFullyScheduled = false

    init(
        player: AVAudioPlayerNode,
        file: AVAudioFile,
        converter: AVAudioConverter?,
        sourceFormat: AVAudioFormat,
        outputFormat: AVAudioFormat,
        schedulingLock: NSRecursiveLock,
        startFrame: Int64,
        frameCount: Int64,
        gain: Float,
        wholeItemPreload: Bool,
        scheduleHook: (() -> Void)? = nil,
        onFullyScheduled: (() -> Void)?,
        onError: (() -> Void)?
    ) {
        self.player = player
        self.file = file
        self.converter = converter
        self.sourceFormat = sourceFormat
        self.outputFormat = outputFormat
        self.schedulingLock = schedulingLock
        self.startFrame = startFrame
        self.gain = gain
        self.wholeItemPreload = wholeItemPreload
        self.scheduleHook = scheduleHook
        self.onFullyScheduled = onFullyScheduled
        self.onError = onError
        self.remainingSourceFrames = frameCount
        if converter != nil {
            let ratio = outputFormat.sampleRate / sourceFormat.sampleRate
            self.remainingOutputFrames = Int64((Double(frameCount) * ratio).rounded())
        } else {
            self.remainingOutputFrames = frameCount
        }
        if converter == nil {
            assert(
                sourceFormat.sampleRate == outputFormat.sampleRate
                    && sourceFormat.channelCount == outputFormat.channelCount,
                "CrossRateStream without a converter requires identical formats"
            )
        }
    }

    /// Synchronously queues the first bounded chunks; the rest stream from
    /// `.dataRendered` completions (or all of them in manual-render mode).
    func start() {
        queue.sync {
            guard !isCancelled else { return }
            file.framePosition = AVAudioFramePosition(startFrame)
            if wholeItemPreload {
                fillAll()
            } else {
                fill()
            }
        }
    }

    func cancel() {
        schedulingLock.lock()
        cancelled = true
        schedulingLock.unlock()
    }

    private var isCancelled: Bool {
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        return cancelled
    }

    private func markCancelled() {
        schedulingLock.lock()
        cancelled = true
        schedulingLock.unlock()
    }

    private func fill() {
        guard !isCancelled, !isFullyScheduled else { return }
        while queuedChunks < maxQueuedChunks, !isCancelled, !isFullyScheduled {
            guard let buffer = nextOutputBuffer() else {
                if !isCancelled { markFullyScheduled() }
                return
            }
            enqueue(buffer)
        }
    }

    private func fillAll() {
        guard !isCancelled, !isFullyScheduled else { return }
        while !isCancelled, !isFullyScheduled {
            guard let buffer = nextOutputBuffer() else {
                if !isCancelled { markFullyScheduled() }
                return
            }
            enqueue(buffer)
        }
    }

    private func enqueue(_ buffer: AVAudioPCMBuffer) {
        scheduleHook?()
        schedulingLock.lock()
        defer { schedulingLock.unlock() }
        guard !cancelled else { return }
        queuedChunks += 1
        player.scheduleBuffer(
            buffer,
            at: nil,
            options: [],
            completionCallbackType: .dataRendered
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.queuedChunks -= 1
                self.fill()
            }
        }
    }

    private func markFullyScheduled() {
        guard !isFullyScheduled else { return }
        isFullyScheduled = true
        onFullyScheduled?()
    }

    private func nextOutputBuffer() -> AVAudioPCMBuffer? {
        // Trim converter tail/overrun to the item's nominal graph length so an
        // item can never push the next item out by resampler latency frames.
        guard remainingOutputFrames > 0 else {
            finishedReading = true
            return nil
        }
        while !finishedReading {
            guard let input = readInputChunk() else {
                if isCancelled { return nil }
                break
            }
            if let output = trimToNominalLength(process(input: input)) { return output }
        }
        return trimToNominalLength(flushOutput())
    }

    private func trimToNominalLength(_ buffer: AVAudioPCMBuffer?) -> AVAudioPCMBuffer? {
        guard let buffer, buffer.frameLength > 0, remainingOutputFrames > 0 else { return nil }
        if Int64(buffer.frameLength) > remainingOutputFrames {
            buffer.frameLength = AVAudioFrameCount(remainingOutputFrames)
        }
        remainingOutputFrames -= Int64(buffer.frameLength)
        return buffer.frameLength > 0 ? buffer : nil
    }

    private func readInputChunk() -> AVAudioPCMBuffer? {
        let toRead = min(Int64(sourceChunkFrames), remainingSourceFrames)
        guard toRead > 0 else {
            finishedReading = true
            return nil
        }
        guard let input = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: sourceChunkFrames
        ) else {
            reportError()
            return nil
        }
        do {
            try file.read(into: input, frameCount: AVAudioFrameCount(toRead))
        } catch {
            reportError()
            return nil
        }
        guard input.frameLength > 0 else {
            finishedReading = true
            return nil
        }
        remainingSourceFrames -= Int64(input.frameLength)
        if remainingSourceFrames <= 0 { finishedReading = true }
        return input
    }

    private func process(input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if let converter = converter {
            return convert(input: input, using: converter)
        }
        // Equal-rate positive-gain path: copy into a graph-format buffer so the
        // scheduled buffer's format is exactly the player's output format.
        guard let output = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: input.frameLength
        ), let sourceChannels = input.floatChannelData,
           let destinationChannels = output.floatChannelData else {
            reportError()
            return nil
        }
        output.frameLength = input.frameLength
        let byteCount = Int(input.frameLength) * MemoryLayout<Float>.size
        for channel in 0..<Int(outputFormat.channelCount) {
            memcpy(destinationChannels[channel], sourceChannels[channel], byteCount)
        }
        applyGain(output)
        return output
    }

    private func convert(input: AVAudioPCMBuffer, using converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up))
            + sourceChunkFrames
            + 64
        guard let output = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: capacity
        ) else {
            reportError()
            return nil
        }

        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if suppliedInput {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return input
        }
        if conversionError != nil || status == .error {
            reportError()
            return nil
        }
        guard output.frameLength > 0 else { return nil }
        applyGain(output)
        return output
    }

    private func flushOutput() -> AVAudioPCMBuffer? {
        guard !flushed else { return nil }
        flushed = true
        guard let converter = converter else { return nil }
        guard let output = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: sourceChunkFrames
        ) else {
            reportError()
            return nil
        }

        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            inputStatus.pointee = .endOfStream
            return nil
        }
        if conversionError != nil || status == .error {
            reportError()
            return nil
        }
        guard output.frameLength > 0 else { return nil }
        applyGain(output)
        return output
    }

    private func applyGain(_ buffer: AVAudioPCMBuffer) {
        guard gain != 1, let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = channels[channel]
            for frame in 0..<frames {
                samples[frame] *= gain
            }
        }
    }

    private func reportError() {
        guard !reportedError else { return }
        reportedError = true
        markCancelled()
        let handler = onError
        DispatchQueue.main.async { handler?() }
    }
}
