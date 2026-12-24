import Foundation
import Combine
#if canImport(CoreAudio)
import CoreAudio
#endif

/// Side protocols the Live surface needs beyond the shared `PlaybackControlling`
/// surface. They are separate so Task 3/4 fakes and the engine contract stay
/// unchanged; `PlaybackEngine` conforms to both.
protocol PlaybackActivityReporting: AnyObject {
    /// True while the player node is producing audio. Live uses it for the
    /// end-of-program hold: position at the last item's end is not enough on its
    /// own, because the final render block may still be playing.
    var isPlaying: Bool { get }
}

/// Master attenuation control. Positive values clamp to unity on the engine
/// (a mixer `outputVolume` cannot boost), so Live's slider is capped at 0 dB.
protocol VolumeControlling: AnyObject {
    func setMasterGainDB(_ db: Double)
}

extension PlaybackEngine: PlaybackActivityReporting {}
extension PlaybackEngine: VolumeControlling {}

// MARK: - Output device / sleep seams

struct LiveOutputInfo: Equatable {
    enum Kind: Equatable {
        case wired
        case bluetooth
        case airplay
        case unknown
    }

    var name: String = "System output"
    var kind: Kind = .unknown

    var isWireless: Bool { kind == .bluetooth || kind == .airplay }

    /// Human-readable latency class. Never blocks; it only warns.
    var latencyClass: String {
        switch kind {
        case .bluetooth: return "wireless — latency"
        case .airplay: return "wireless — high latency"
        case .wired: return "wired"
        case .unknown: return "unknown latency"
        }
    }
}

protocol LiveOutputProviding {
    func currentOutput() -> LiveOutputInfo
}

/// Best-effort CoreAudio query for the default output device. Any failure falls
/// back to the generic "System output" label: the warning is a convenience, not
/// a playback gate.
struct SystemOutputDeviceProvider: LiveOutputProviding {
    func currentOutput() -> LiveOutputInfo {
        #if canImport(CoreAudio)
        guard let device = Self.defaultOutputDeviceID() else {
            return LiveOutputInfo()
        }
        return LiveOutputInfo(
            name: Self.deviceName(device) ?? "System output",
            kind: Self.transportKind(device)
        )
        #else
        return LiveOutputInfo()
        #endif
    }

    #if canImport(CoreAudio)
    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &device
        )
        return status == noErr ? device : nil
    }

    private static func deviceName(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name)
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func transportKind(_ device: AudioDeviceID) -> LiveOutputInfo.Kind {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport)
        guard status == noErr else { return .unknown }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth: return .bluetooth
        case kAudioDeviceTransportTypeAirPlay: return .airplay
        default: return .wired
        }
    }
    #endif
}

protocol LiveSleepAsserting {
    func begin()
    func end()
}

/// One idle-sleep assertion for the whole Live session. Idempotent so the view
/// model can call it defensively; it is released exactly once on exit.
final class ProcessInfoSleepAssertion: LiveSleepAsserting {
    private var token: NSObjectProtocol?

    func begin() {
        guard token == nil else { return }
        token = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Fitness Live session"
        )
    }

    func end() {
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}

// MARK: - Timeline math

/// Program-relative time math for the Live countdowns.
///
/// The Task 8 scheduler shrinks the program by every overlapped transition: an
/// incoming top-level track starts `transitionOutSeconds` before the outgoing
/// one ends, and `PlaybackEngine.currentItemIndex` names the incoming item for
/// the whole overlap (with `currentPositionSeconds` local to it, 0 at the
/// overlap start). So:
///
///     itemStart[0] = 0
///     itemStart[i] = itemStart[i-1] + duration[i-1] - overlap(i-1)
///     elapsed     = itemStart[index] + localPosition
///
/// where `overlap(i)` is the engine's own rule: a positive, sample-clamped
/// transition between two adjacent non-silence, non-segment track items. This
/// makes the overlap elapsed `prevStart + (prevDuration − transition) + local`,
/// exactly the ruling's definition.
enum LiveTime {
    /// Same rule as the engine's `outgoingOverlapSeconds(at:)`.
    static func outgoingOverlapSeconds(resolved: [ResolvedItem], at index: Int) -> Double {
        guard index >= 0, index + 1 < resolved.count else { return 0 }
        let outgoing = resolved[index]
        let incoming = resolved[index + 1]
        guard !outgoing.isSilence, !incoming.isSilence,
              outgoing.segmentID == nil, incoming.segmentID == nil,
              outgoing.url != nil, incoming.url != nil,
              outgoing.transitionOutSeconds > 0 else { return 0 }
        return CutGeometry.clampTransition(
            outgoing.transitionOutSeconds,
            outgoingDuration: outgoing.durationSeconds,
            incomingDuration: incoming.durationSeconds
        )
    }

    static func itemStartSeconds(resolved: [ResolvedItem], index: Int) -> Double {
        guard !resolved.isEmpty else { return 0 }
        let clamped = min(max(index, 0), resolved.count - 1)
        var start = 0.0
        var cursor = 0
        while cursor < clamped {
            start += resolved[cursor].durationSeconds
            start -= outgoingOverlapSeconds(resolved: resolved, at: cursor)
            cursor += 1
        }
        return max(start, 0)
    }

    static func programDurationSeconds(resolved: [ResolvedItem]) -> Double {
        guard let last = resolved.indices.last else { return 0 }
        return itemStartSeconds(resolved: resolved, index: last)
            + resolved[last].durationSeconds
    }

    static func programElapsedSeconds(
        resolved: [ResolvedItem],
        currentIndex: Int,
        localPosition: Double
    ) -> Double {
        guard !resolved.isEmpty else { return 0 }
        let index = min(max(currentIndex, 0), resolved.count - 1)
        let local = min(max(localPosition, 0), resolved[index].durationSeconds)
        return itemStartSeconds(resolved: resolved, index: index) + local
    }

    /// Elapsed time inside the segment containing `currentIndex`, or nil when
    /// the current item is a top-level track.
    static func segmentElapsedSeconds(
        resolved: [ResolvedItem],
        currentIndex: Int,
        localPosition: Double
    ) -> Double? {
        guard let window = segmentWindow(resolved: resolved, currentIndex: currentIndex) else {
            return nil
        }
        let elapsed = programElapsedSeconds(
            resolved: resolved,
            currentIndex: currentIndex,
            localPosition: localPosition
        )
        return max(elapsed - window.startSeconds, 0)
    }

    /// The segment window containing `currentIndex`, grouped by `segmentID`.
    /// Segments are butt-joined, so their duration is the plain sum of their
    /// item spans (including the explicit silence remainder).
    static func segmentWindow(
        resolved: [ResolvedItem],
        currentIndex: Int
    ) -> (segmentID: UUID, startSeconds: Double, durationSeconds: Double)? {
        guard !resolved.isEmpty else { return nil }
        let index = min(max(currentIndex, 0), resolved.count - 1)
        guard let segmentID = resolved[index].segmentID else { return nil }
        let indices = resolved.indices.filter { resolved[$0].segmentID == segmentID }
        guard let first = indices.first, let last = indices.last else { return nil }
        let start = itemStartSeconds(resolved: resolved, index: first)
        let end = itemStartSeconds(resolved: resolved, index: last)
            + resolved[last].durationSeconds
        return (segmentID, start, max(end - start, 0))
    }
}

// MARK: - View model

/// Presentation metadata the Live view needs but `ResolvedItem` does not carry
/// (titles/segment names live in the library and playlist).
struct LiveProgramInfo {
    var playlistName: String = "Class"
    var notes: String = ""
    var trackTitle: (UUID) -> String? = { _ in nil }
    var segmentName: (UUID) -> String? = { _ in nil }
    var traversal: LiveTraversal = .empty
}

/// Live kiosk state machine. Mirrors the Task 4 recovery contract and adds the
/// two Live-only states the controller deliberately does not have: end-of-class
/// `.complete` and the transient unlock hold.
///
/// Audio never starts without an explicit action: `beginLive` is the Go Live
/// press, `resume` is the held-banner resume. A held state restored on launch
/// has no engine program until `resume`, which performs `restore` first (the
/// Task 4 carry: `resumeFromHold` without a program silently sticks `.playing`
/// with no audio).
@MainActor
final class LiveViewModel: ObservableObject {
    enum State: Equatable {
        case playing
        case heldPaused(reason: String, snapshot: PlaybackSnapshot)
        case complete
    }

    static let unlockHoldSeconds: TimeInterval = 1.2
    static let followPauseSeconds: TimeInterval = 8
    private static let pollInterval: TimeInterval = 0.2
    private static let endEpsilon: Double = 0.05

    @Published private(set) var state: State = .complete
    @Published private(set) var currentTitle: String = ""
    @Published private(set) var nextTitle: String?
    @Published private(set) var segmentTitle: String?
    @Published private(set) var currentRemaining: Double = 0
    @Published private(set) var segmentRemaining: Double?
    @Published private(set) var classRemaining: Double = 0
    @Published private(set) var elapsedSeconds: Double = 0
    @Published private(set) var output: LiveOutputInfo = LiveOutputInfo()
    @Published private(set) var volumeDB: Double = 0
    @Published private(set) var unlockProgress: Double = 0
    @Published private(set) var isUnlocking: Bool = false
    @Published private(set) var currentEntryIndex: Int = 0
    @Published private(set) var currentSourceSeconds: Double = 0
    @Published private(set) var activeCueID: UUID?
    @Published private(set) var nextCue: LiveCue?
    @Published private(set) var nextSongTitle: String?
    @Published private(set) var autoFollowActive: Bool = true

    var entries: [LiveEntry] { info.traversal.entries }

    /// Fired when the hold-to-confirm unlock reaches its threshold. The shell
    /// uses it to leave Live; the Live view has no other edit affordances.
    var onUnlock: (() -> Void)?

    let playlistID: UUID
    let info: LiveProgramInfo

    private let controller: RecoveryController
    private let engine: PlaybackControlling
    private let outputProvider: LiveOutputProviding
    private let sleep: LiveSleepAsserting
    private let now: () -> Date

    private var program: [ResolvedItem]?
    private var requiresRestoreBeforeResume = false
    private var activated = false
    private var timer: DispatchSourceTimer?
    private var unlockStartedAt: Date?
    private var followResumeAt: Date?
    /// Position at the final item's end, sampled once. `AVAudioPlayerNode`
    /// reports `isPlaying` until it is stopped even after its queue drains, so
    /// an unchanged clamped position across one poll also means "done".
    private var lastEndObservation: (index: Int, position: Double)?

    init(
        controller: RecoveryController,
        engine: PlaybackControlling,
        playlistID: UUID,
        program: [ResolvedItem]?,
        info: LiveProgramInfo = LiveProgramInfo(),
        outputProvider: LiveOutputProviding = SystemOutputDeviceProvider(),
        sleep: LiveSleepAsserting = ProcessInfoSleepAssertion(),
        now: @escaping () -> Date = { Date() }
    ) {
        self.controller = controller
        self.engine = engine
        self.playlistID = playlistID
        self.program = program
        self.info = info
        self.outputProvider = outputProvider
        self.sleep = sleep
        self.now = now
        self.state = Self.map(controller.state)
        refreshCountdowns()
    }

    // MARK: - Lifecycle

    /// Go Live. The builder already ran the preflight; a non-nil program is the
    /// only way in. Starts audio immediately (an explicit user press).
    func beginLive() {
        guard let program, !program.isEmpty else { return }
        requiresRestoreBeforeResume = false
        controller.beginLive(playlistID: playlistID, program: program, startAt: 0)
        activate()
        syncFromController()
        refreshCountdowns()
    }

    /// Wires a launch-restored hold (after `restoreHeldStateOnLaunch` returned a
    /// snapshot). No audio; the first `resume` performs `restore` then resume.
    func presentRestoredHold() {
        requiresRestoreBeforeResume = true
        activate()
        syncFromController()
        refreshCountdowns()
    }

    /// Ends the Live session: timer, sleep assertion, output refresh stopped.
    /// Idempotent so a complete banner dismissed twice cannot double-release.
    func deactivate() {
        autoFollowActive = true
        followResumeAt = nil
        guard activated else { return }
        activated = false
        timer?.cancel()
        timer = nil
        sleep.end()
    }

    private func activate() {
        guard !activated else { return }
        activated = true
        sleep.begin()
        refreshOutput()
        startTimer()
    }

    // MARK: - Transport

    func togglePlayPause() {
        switch state {
        case .playing:
            controller.pause()
            syncFromController()
            refreshCountdowns()
        case .heldPaused:
            resume()
        case .complete:
            break
        }
    }

    /// The only held -> audio path. A programless hold stays held: the engine
    /// must be rebuilt with `restore(snapshot:program:)` before any play.
    func resume() {
        // A duck released during the hold may have been dropped by the
        // `.playing` guard; always unlatch it before returning to audio.
        engine.duck(false)
        guard case let .heldPaused(_, snapshot) = state else { return }
        guard let program, !program.isEmpty else {
            syncFromController()
            return
        }
        if requiresRestoreBeforeResume {
            controller.restore(snapshot: snapshot, program: program)
            requiresRestoreBeforeResume = false
        }
        controller.resumeFromHold()
        syncFromController()
        refreshCountdowns()
        refreshOutput()
    }

    func next() {
        guard case .playing = state, let program, !program.isEmpty else { return }
        let index = engine.currentItemIndex
        guard index + 1 < program.count else { return }
        engine.jumpToItem(index + 1)
        refreshCountdowns()
    }

    func restartCurrent() {
        guard case .playing = state else { return }
        engine.restartCurrentItem()
        refreshCountdowns()
    }

    func setVolume(_ db: Double) {
        guard case .playing = state else { return }
        let clamped = min(db, 0)
        volumeDB = clamped
        (engine as? VolumeControlling)?.setMasterGainDB(clamped)
    }

    func duckHeld(_ held: Bool) {
        // Press requires playback; release is ALWAYS forwarded so a hold that
        // interrupts the press can never leave the engine latched at -12 dB.
        if held {
            guard case .playing = state else { return }
        }
        engine.duck(held)
    }

    func noteManualScroll() {
        guard !entries.isEmpty else { return }
        autoFollowActive = false
        followResumeAt = now().addingTimeInterval(Self.followPauseSeconds)
    }

    // MARK: - Unlock (hold-to-confirm)

    func beginUnlockHold() {
        unlockStartedAt = now()
        unlockProgress = 0
        isUnlocking = true
    }

    @discardableResult
    func continueUnlockHold() -> Bool {
        guard let start = unlockStartedAt else { return false }
        let held = now().timeIntervalSince(start)
        if held >= Self.unlockHoldSeconds {
            unlockStartedAt = nil
            isUnlocking = false
            unlockProgress = 1
            onUnlock?()
            return true
        }
        unlockProgress = max(0, min(held / Self.unlockHoldSeconds, 1))
        return false
    }

    func cancelUnlockHold() {
        unlockStartedAt = nil
        isUnlocking = false
        unlockProgress = 0
    }

    // MARK: - Capability (held banner offers only resume)

    var canResume: Bool {
        if case .heldPaused = state { return true }
        return false
    }

    var canToggleTransport: Bool {
        if case .playing = state { return true }
        return canResume
    }

    var canNext: Bool {
        guard case .playing = state, let program else { return false }
        return engine.currentItemIndex + 1 < program.count
    }

    var canRestart: Bool {
        if case .playing = state { return true }
        return false
    }

    var canDuck: Bool {
        if case .playing = state { return true }
        return false
    }

    var canChangeVolume: Bool {
        if case .playing = state { return true }
        return false
    }

    var heldReason: String? {
        if case let .heldPaused(reason, _) = state { return reason }
        return nil
    }

    var isComplete: Bool { state == .complete }

    // MARK: - Polling

    /// Internal so tests can advance the clock deterministically; production
    /// runs it from a <=250 ms timer.
    func tick() {
        if !autoFollowActive, let followResumeAt, now() >= followResumeAt {
            autoFollowActive = true
            self.followResumeAt = nil
        }
        // `.complete` is VM-only; syncing it from the still-`.playing` controller
        // would erase the end banner.
        if state == .complete { return }
        syncFromController()
        guard case .playing = state else {
            refreshCountdowns()
            return
        }
        refreshCountdowns()
        checkForEnd()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(
            deadline: .now() + Self.pollInterval,
            repeating: Self.pollInterval,
            leeway: .milliseconds(40)
        )
        source.setEventHandler { [weak self] in
            guard let self else {
                source.cancel()
                return
            }
            Task { @MainActor in self.tick() }
        }
        source.resume()
        timer = source
    }

    private func checkForEnd() {
        guard let program, !program.isEmpty else { return }
        let index = engine.currentItemIndex
        guard index == program.count - 1 else {
            lastEndObservation = nil
            return
        }
        let duration = program[index].durationSeconds
        let position = engine.currentPositionSeconds
        guard position >= duration - Self.endEpsilon else {
            lastEndObservation = nil
            return
        }
        let playing = (engine as? PlaybackActivityReporting)?.isPlaying ?? true
        if playing {
            // The node can still claim to be playing after its last buffer.
            // Require the clamped end position to stay put across one poll.
            if let last = lastEndObservation,
               last.index == index,
               abs(last.position - position) <= 0.001 {
                lastEndObservation = nil
            } else {
                lastEndObservation = (index, position)
                return
            }
        }
        // Stop-and-hold: controller.pause() journals and stops its 250 ms timer
        // before the VM becomes terminal `.complete`. No loop, no next item.
        controller.pause()
        engine.pause()
        state = .complete
    }

    private func syncFromController() {
        // `.complete` is terminal: the controller is left paused but its state
        // must not overwrite the end banner on later syncs.
        if state == .complete { return }
        state = Self.map(controller.state)
    }

    private static func map(_ state: RecoveryState) -> State {
        switch state {
        case .playing: return .playing
        case let .heldPaused(reason, snapshot): return .heldPaused(reason: reason, snapshot: snapshot)
        }
    }

    // MARK: - Countdowns

    private func refreshCountdowns() {
        guard let program, !program.isEmpty else {
            currentTitle = ""
            nextTitle = nil
            segmentTitle = nil
            currentRemaining = 0
            segmentRemaining = nil
            classRemaining = 0
            elapsedSeconds = 0
            currentEntryIndex = 0
            currentSourceSeconds = 0
            activeCueID = nil
            nextCue = nil
            nextSongTitle = nil
            return
        }
        // A launch-held session has no engine timeline yet; use the journaled
        // snapshot so the displayed position matches the banner's resume point
        // instead of looking like the class is at 0:00.
        let index: Int
        let local: Double
        if case let .heldPaused(_, snapshot) = state {
            index = min(max(snapshot.itemIndex, 0), program.count - 1)
            local = snapshot.positionSeconds
        } else {
            index = min(max(engine.currentItemIndex, 0), program.count - 1)
            local = engine.currentPositionSeconds
        }
        let elapsed = LiveTime.programElapsedSeconds(
            resolved: program,
            currentIndex: index,
            localPosition: local
        )
        let computedTotal = LiveTime.programDurationSeconds(resolved: program)
        let engineTotal = engine.programDurationSeconds
        let total = engineTotal > 0 ? engineTotal : computedTotal

        elapsedSeconds = elapsed
        classRemaining = max(total - elapsed, 0)
        currentRemaining = max(program[index].durationSeconds - min(max(local, 0), program[index].durationSeconds), 0)
        currentTitle = title(for: index)
        nextTitle = index + 1 < program.count ? title(for: index + 1) : nil
        currentEntryIndex = index
        let sourceSeconds = info.traversal.sourceSeconds(
            entryIndex: index,
            localPositionSeconds: local
        )
        currentSourceSeconds = sourceSeconds
        activeCueID = info.traversal.activeCue(
            entryIndex: index,
            sourceSeconds: sourceSeconds
        )?.id
        nextCue = info.traversal.nextCue(
            entryIndex: index,
            sourceSeconds: sourceSeconds
        )
        if info.traversal.entries.isEmpty {
            nextSongTitle = nextTitle
        } else {
            nextSongTitle = info.traversal.nextPlayableEntry(after: index)?.title
        }

        if let window = LiveTime.segmentWindow(resolved: program, currentIndex: index) {
            segmentRemaining = max(window.startSeconds + window.durationSeconds - elapsed, 0)
            segmentTitle = info.segmentName(window.segmentID) ?? "Segment"
        } else {
            segmentRemaining = nil
            segmentTitle = nil
        }
    }

    private func title(for index: Int) -> String {
        guard let program, index >= 0, index < program.count else { return "" }
        let item = program[index]
        if item.isSilence {
            if let segmentID = item.segmentID, let name = info.segmentName(segmentID) {
                return "\(name) — silence"
            }
            return "Silence"
        }
        if let trackID = item.trackID, let title = info.trackTitle(trackID), !title.isEmpty {
            return title
        }
        return item.url?.deletingPathExtension().lastPathComponent ?? "Track"
    }

    private func refreshOutput() {
        output = outputProvider.currentOutput()
    }
}
