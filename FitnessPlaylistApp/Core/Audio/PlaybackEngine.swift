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
    func load(program: [ResolvedItem], startAt index: Int)
    func play()
    func pause()
    func duck(_ on: Bool)
    func jumpToItem(_ index: Int)
    func restartCurrentItem()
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
/// Graph: player node -> per-item gain (EQ globalGain) -> master gain (EQ
/// globalGain) -> main mixer. Item gain, master gain, and the -12 dB duck are
/// all dB values, so they compose additively in dB (multiplicatively in linear
/// gain) without double-normalizing: itemGainDB + masterDB + (duck ? -12 : 0).
///
/// Track items schedule `scheduleSegment` against the file's frame domain, so
/// cuts and back-to-back joins stay frame-exact; AVAudioPlayerNode converts each
/// file's format/sample rate into the graph format. Silence items schedule a
/// zero-filled buffer of the requested duration, keeping the player timeline
/// continuous so `currentItemIndex` advances through them.
///
/// Fades are applied as gain envelopes on the per-item gain node, updated per
/// render block (or by a 20 ms timer in real time). `transitionOutSeconds` is
/// currently folded into the item's fade-out: a dip to silence at the join.
/// honey: true overlapped two-node crossfades wait for Task 8's pre-rendered
/// transition buffers; switch to a second player node then.
final class PlaybackEngine: PlaybackControlling {
    var onInterruption: ((Interruption) -> Void)?

    private static let duckGainDB: Double = -12
    private static let minGainDB: Double = -96
    private static let maxGainDB: Double = 24
    private static let joinEpsilonSeconds: Double = 0.000_001

    private struct TimelineEntry {
        let index: Int
        let startSeconds: Double
        let seekSeconds: Double
        let durationSeconds: Double
        let gainDB: Double
        let fadeInSeconds: Double
        let fadeOutSeconds: Double
        let appliesFades: Bool
    }

    private let graphFormat: AVAudioFormat
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let itemGain = AVAudioUnitEQ(numberOfBands: 1)
    private let masterGain = AVAudioUnitEQ(numberOfBands: 1)

    private var programItems: [ResolvedItem] = []
    private var timeline: [TimelineEntry] = []
    private var scheduledSilenceBuffers: [AVAudioPCMBuffer] = []
    private var scheduledFiles: [AVAudioFile] = []
    private var scheduledFromIndex = 0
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

        itemGain.globalGain = 0
        masterGain.globalGain = 0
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
        programItems = program
        guard !program.isEmpty else {
            player.stop()
            timeline.removeAll()
            scheduledSilenceBuffers.removeAll()
            scheduledFiles.removeAll()
            scheduledFromIndex = 0
            lastObservedPlayerSeconds = 0
            return
        }
        schedule(from: min(max(index, 0), program.count - 1), offsetSeconds: 0)
    }

    func play() {
        guard !programItems.isEmpty else { return }
        if needsReschedule {
            // The engine stops and loses scheduled audio on a configuration
            // change; rebuild the queue from the captured hold point only when
            // the caller explicitly presses play.
            schedule(from: interruptedIndex, offsetSeconds: interruptedPosition)
        }
        guard !timeline.isEmpty else { return }

        if !manualRendering, engine.outputNode.outputFormat(forBus: 0).sampleRate == 0 {
            onInterruption?(.outputUnavailable)
            return
        }

        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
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

    /// Restore path: schedule `itemIndex` paused at `positionSeconds` into that
    /// item, honoring the item's cut `inFrame`. The offset frame is derived at
    /// the file's sample rate.
    func startAt(itemIndex: Int, positionSeconds: Double) {
        guard !programItems.isEmpty else { return }
        player.pause()
        stopGainTimer()
        endActivity()
        let clamped = min(max(itemIndex, 0), programItems.count - 1)
        schedule(from: clamped, offsetSeconds: max(positionSeconds, 0))
    }

    /// Master volume in dB. Composes additively with the duck offset.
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

    // MARK: - Scheduling

    private func schedule(from startIndex: Int, offsetSeconds: Double) {
        player.stop()
        timeline.removeAll()
        scheduledSilenceBuffers.removeAll()
        scheduledFiles.removeAll()
        lastObservedPlayerSeconds = 0
        needsReschedule = false
        scheduledFromIndex = startIndex
        guard startIndex < programItems.count else { return }

        var cursorSeconds: Double = 0
        for index in startIndex..<programItems.count {
            let item = programItems[index]

            if item.isSilence {
                let seek = index == startIndex ? min(max(offsetSeconds, 0), item.durationSeconds) : 0
                let remaining = max(item.durationSeconds - seek, 0)
                let frames = AVAudioFrameCount((remaining * graphFormat.sampleRate).rounded())
                guard frames > 0,
                      let buffer = AVAudioPCMBuffer(pcmFormat: graphFormat, frameCapacity: frames) else {
                    continue
                }
                buffer.frameLength = frames
                if let channels = buffer.floatChannelData {
                    for channel in 0..<Int(graphFormat.channelCount) {
                        memset(channels[channel], 0, Int(frames) * MemoryLayout<Float>.size)
                    }
                }
                scheduledSilenceBuffers.append(buffer)
                player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
                let duration = Double(frames) / graphFormat.sampleRate
                timeline.append(TimelineEntry(
                    index: index,
                    startSeconds: cursorSeconds,
                    seekSeconds: seek,
                    durationSeconds: duration,
                    gainDB: item.gainDB,
                    fadeInSeconds: 0,
                    fadeOutSeconds: 0,
                    appliesFades: false
                ))
                cursorSeconds += duration
                continue
            }

            guard let url = item.url else {
                handleMissing(trackID: item.trackID)
                return
            }
            let file: AVAudioFile
            do {
                file = try AVAudioFile(forReading: url)
            } catch {
                handleMissing(trackID: item.trackID)
                return
            }

            let sampleRate = file.processingFormat.sampleRate
            guard sampleRate > 0 else {
                handleMissing(trackID: item.trackID)
                return
            }

            var startFrame = item.inFrame
            var spanFrames = item.outFrame > item.inFrame
                ? item.outFrame - item.inFrame
                : Int64((item.durationSeconds * sampleRate).rounded())
            spanFrames = min(spanFrames, max(file.length - startFrame, 0))

            var seekSeconds: Double = 0
            if index == startIndex, offsetSeconds > 0 {
                let offsetFrames = min(Int64((offsetSeconds * sampleRate).rounded()), spanFrames)
                startFrame += offsetFrames
                spanFrames -= offsetFrames
                seekSeconds = Double(offsetFrames) / sampleRate
            }
            guard spanFrames > 0 else { continue }

            scheduledFiles.append(file)
            let frameCount = AVAudioFrameCount(min(spanFrames, Int64(AVAudioFrameCount.max)))
            player.scheduleSegment(
                file,
                startingFrame: startFrame,
                frameCount: frameCount,
                at: nil,
                completionHandler: nil
            )

            let duration = Double(frameCount) / sampleRate
            timeline.append(TimelineEntry(
                index: index,
                startSeconds: cursorSeconds,
                seekSeconds: seekSeconds,
                durationSeconds: duration,
                gainDB: item.gainDB,
                fadeInSeconds: item.fadeInSeconds,
                fadeOutSeconds: max(item.fadeOutSeconds, item.transitionOutSeconds),
                appliesFades: true
            ))
            cursorSeconds += duration
        }

        updateGains(at: 0)
    }

    private func handleMissing(trackID: UUID?) {
        player.stop()
        if engine.isRunning { engine.pause() }
        stopGainTimer()
        endActivity()
        onInterruption?(trackID.map { .fileMissing(trackID: $0) } ?? .engineStopped)
    }

    // MARK: - Clock

    private func playbackSeconds() -> Double {
        guard player.isPlaying,
              let nodeTime = player.lastRenderTime,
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
            itemGain.globalGain = 0
            applyMasterGain()
            return
        }

        var gainDB = entry.gainDB
        if entry.appliesFades {
            let elapsed = max(0, seconds - entry.startSeconds)
            let elapsedInItem = entry.seekSeconds + elapsed
            let remaining = max(entry.durationSeconds - elapsed, 0)
            if entry.fadeInSeconds > 0, elapsedInItem < entry.fadeInSeconds {
                gainDB += Self.linearToDB(elapsedInItem / entry.fadeInSeconds)
            }
            if entry.fadeOutSeconds > 0, remaining < entry.fadeOutSeconds {
                gainDB += Self.linearToDB(remaining / entry.fadeOutSeconds)
            }
        }
        itemGain.globalGain = Float(min(max(gainDB, Self.minGainDB), Self.maxGainDB))
        applyMasterGain()
    }

    private func applyMasterGain() {
        let db = masterGainDB + (duckHeld ? Self.duckGainDB : 0)
        masterGain.globalGain = Float(min(max(db, Self.minGainDB), Self.maxGainDB))
    }

    private static func linearToDB(_ linear: Double) -> Double {
        20 * log10(max(linear, 0.000_1))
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
        interruptedIndex = currentItemIndex
        interruptedPosition = currentPositionSeconds
        player.pause()
        if engine.isRunning { engine.pause() }
        needsReschedule = true
        stopGainTimer()
        endActivity()
        onInterruption?(interruption)
    }
}
