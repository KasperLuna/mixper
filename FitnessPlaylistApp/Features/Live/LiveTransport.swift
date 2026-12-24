import Foundation
import Combine
#if canImport(CoreAudio)
import CoreAudio
#endif

/// Side protocols the Live surface needs beyond the shared `PlaybackControlling`
/// surface. `PlaybackEngine` conforms to both.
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

// MARK: - Program metadata

struct LiveProgramInfo: Equatable {
    var playlistName: String = "Class"
    var notes: String = ""
    var traversal: LiveTraversal = .empty
}

// MARK: - View model

/// Live kiosk state machine over the logical-entry program model. Audio never
/// starts without an explicit action: `beginLive` prepares the sequence paused
/// (first Walk-in else first Main at 0:00), `resume` is the explicit play path,
/// and `togglePlayPause` pauses or resumes. Held states restored on launch or
/// caused by output/interruption changes offer only `resume`.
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
    @Published private(set) var currentProgramEntryID: UUID?
    @Published private(set) var currentPosition: Double = 0
    @Published private(set) var currentSourceSeconds: Double = 0
    @Published private(set) var activeCueID: UUID?
    @Published private(set) var nextCue: LiveCue?
    @Published private(set) var nextSongTitle: String?
    @Published private(set) var autoFollowActive: Bool = true
    @Published private(set) var cautionUnavailableCount: Int = 0

    var entries: [LiveEntry] { info.traversal.entries }
    var isWireless: Bool { output.isWireless }

    /// Fired when the hold-to-confirm unlock reaches its threshold. The shell
    /// uses it to leave Live; the Live view has no other edit affordances.
    var onUnlock: (() -> Void)?

    let playlistID: UUID
    let info: LiveProgramInfo

    private let controller: RecoveryController
    private let engine: PlaybackControlling
    private let program: PlaybackProgram?
    private let traversal: LiveTraversal
    private let outputProvider: LiveOutputProviding
    private let sleep: LiveSleepAsserting
    private let now: () -> Date

    private var activated = false
    private var sessionStarted = false
    private var requiresRestoreBeforeResume = false
    private var timer: DispatchSourceTimer?
    private var unlockStartedAt: Date?
    private var followResumeAt: Date?
    private var lastPosition: (entryID: UUID, effectivePosition: Double)?
    private var lastEndObservation: (index: Int, position: Double)?

    init(
        controller: RecoveryController,
        engine: PlaybackControlling,
        playlistID: UUID,
        program: PlaybackProgram?,
        info: LiveProgramInfo = LiveProgramInfo(),
        outputProvider: LiveOutputProviding = SystemOutputDeviceProvider(),
        sleep: LiveSleepAsserting = ProcessInfoSleepAssertion(),
        now: @escaping () -> Date = { Date() }
    ) {
        self.controller = controller
        self.engine = engine
        self.playlistID = playlistID
        self.program = program
        var resolvedInfo = info
        if resolvedInfo.traversal.entries.isEmpty, let program {
            resolvedInfo.traversal = LiveTraversal.make(program: program, skipUnavailable: true)
        }
        self.info = resolvedInfo
        self.traversal = resolvedInfo.traversal
        self.outputProvider = outputProvider
        self.sleep = sleep
        self.now = now
        self.state = Self.map(controller.state)
        self.cautionUnavailableCount = resolvedInfo.traversal.unavailableCount
        refreshOutput()
        refresh()
    }

    // MARK: - Lifecycle

    /// Go Live. First call starts paused at the first sequence entry (first
    /// Walk-in else first Main, 0:00). Returning to Live within the same
    /// session preserves the last logical position, still paused.
    func beginLive() {
        guard let program, !program.items.isEmpty,
              !traversal.playableEntries.isEmpty else { return }
        if activated {
            refresh()
            return
        }
        if sessionStarted,
           let preserved = lastPosition,
           let location = traversal.chunkLocation(
               entryID: preserved.entryID,
               effectivePosition: preserved.effectivePosition
           ) {
            requiresRestoreBeforeResume = false
            controller.prepareLive(
                playlistID: playlistID,
                program: program.items,
                startAt: location.chunkIndex,
                positionSeconds: location.localPosition
            )
            activate()
            resetCompleteIfNeeded()
            syncFromController()
            refresh()
            return
        }
        guard let startID = traversal.firstSequenceEntryID(),
              let startEntry = traversal.entry(forEntryID: startID),
              let firstChunk = startEntry.programItemIndices.first else { return }
        sessionStarted = true
        requiresRestoreBeforeResume = false
        controller.prepareLive(
            playlistID: playlistID,
            program: program.items,
            startAt: firstChunk,
            positionSeconds: 0
        )
        lastPosition = (startID, 0)
        activate()
        resetCompleteIfNeeded()
        syncFromController()
        refresh()
    }

    private func resetCompleteIfNeeded() {
        if state == .complete {
            lastEndObservation = nil
            state = Self.map(controller.state)
        }
    }

    /// Wires a launch-restored hold (after `restoreHeldStateOnLaunch` returned a
    /// snapshot). No audio; the first `resume` performs `restore` then resume.
    func presentRestoredHold() {
        requiresRestoreBeforeResume = true
        sessionStarted = true
        activate()
        syncFromController()
        refresh()
        capturePositionFromHeldSnapshot()
    }

    /// Ends the active Live attachment: timer, sleep assertion, output refresh
    /// stopped. The logical position is kept for a later `beginLive` in the same
    /// session. Idempotent so a complete banner dismissed twice cannot
    /// double-release.
    func deactivate() {
        if activated {
            captureCurrentPosition()
            activated = false
            timer?.cancel()
            timer = nil
            sleep.end()
        }
        autoFollowActive = true
        followResumeAt = nil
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
            refresh()
        case .heldPaused:
            resume()
        case .complete:
            break
        }
    }

    /// The only held -> audio path. A programless hold stays held.
    func resume() {
        engine.duck(false)
        guard case let .heldPaused(_, snapshot) = state else { return }
        guard let program, !program.items.isEmpty else {
            syncFromController()
            return
        }
        if requiresRestoreBeforeResume {
            controller.restore(snapshot: snapshot, program: program.items)
            requiresRestoreBeforeResume = false
        }
        controller.resumeFromHold()
        syncFromController()
        refresh()
        refreshOutput()
    }

    func next() {
        guard case .playing = state,
              let program,
              !program.items.isEmpty,
              let current = currentLiveEntry() else { return }
        guard let next = traversal.nextPlayableEntry(after: current.id),
              let firstChunk = next.programItemIndices.first else { return }
        engine.jumpToItem(firstChunk)
        refresh()
    }

    func restartCurrent() {
        guard case .playing = state,
              let program,
              !program.items.isEmpty else { return }
        guard let current = currentLiveEntry(),
              let firstChunk = current.programItemIndices.first else {
            engine.restartCurrentItem()
            refresh()
            return
        }
        engine.jumpToItem(firstChunk)
        refresh()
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
        guard !traversal.entries.isEmpty else { return }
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

    // MARK: - Capability

    var canResume: Bool {
        if case .heldPaused = state { return true }
        return false
    }

    var canToggleTransport: Bool {
        if case .playing = state { return true }
        return canResume
    }

    var canNext: Bool {
        guard case .playing = state,
              let current = currentLiveEntry() else { return false }
        return traversal.nextPlayableEntry(after: current.id) != nil
    }

    var canRestart: Bool {
        guard case .playing = state,
              let current = currentLiveEntry() else { return false }
        return current.programItemIndices.first != nil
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
        if state == .complete { return }
        syncFromController()
        guard case .playing = state else {
            refresh()
            return
        }
        refresh()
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
        guard let program, !program.items.isEmpty else { return }
        let items = program.items
        let index = engine.currentItemIndex
        guard index == items.count - 1 else {
            lastEndObservation = nil
            return
        }
        let duration = max(items[index].durationSeconds, 0)
        let position = engine.currentPositionSeconds
        guard position >= duration - Self.endEpsilon else {
            lastEndObservation = nil
            return
        }
        let playing = (engine as? PlaybackActivityReporting)?.isPlaying ?? true
        if playing {
            if let last = lastEndObservation,
               last.index == index,
               abs(last.position - position) <= 0.001 {
                lastEndObservation = nil
            } else {
                lastEndObservation = (index, position)
                return
            }
        }
        // Stop-and-hold: controller.pause() journals and stops its timer before
        // the VM becomes terminal `.complete`. No loop, no next item.
        controller.pause()
        engine.pause()
        state = .complete
        refresh()
    }

    private func syncFromController() {
        if state == .complete { return }
        state = Self.map(controller.state)
    }

    private static func map(_ state: RecoveryState) -> State {
        switch state {
        case .playing: return .playing
        case let .heldPaused(reason, snapshot):
            return .heldPaused(reason: reason, snapshot: snapshot)
        }
    }

    // MARK: - Position and presentation

    private func currentLiveEntry() -> LiveEntry? {
        guard let program, !program.items.isEmpty else { return nil }
        let index = min(max(engine.currentItemIndex, 0), program.items.count - 1)
        return traversal.entry(forChunkIndex: index)
    }

    private func captureCurrentPosition() {
        guard let program, !program.items.isEmpty else { return }
        if case .heldPaused = state {
            capturePositionFromHeldSnapshot()
            return
        }
        let index = min(max(engine.currentItemIndex, 0), program.items.count - 1)
        guard let mapped = traversal.effectivePosition(
            forChunkIndex: index,
            localPositionSeconds: engine.currentPositionSeconds
        ) else { return }
        lastPosition = (mapped.entry.id, mapped.effectivePosition)
    }

    private func capturePositionFromHeldSnapshot() {
        guard case let .heldPaused(_, snapshot) = state else { return }
        if let entryID = snapshot.entryID,
           let effective = snapshot.effectivePositionSeconds {
            lastPosition = (entryID, effective)
            return
        }
        guard let program, !program.items.isEmpty else { return }
        let index = min(max(snapshot.itemIndex, 0), program.items.count - 1)
        if let mapped = traversal.effectivePosition(
            forChunkIndex: index,
            localPositionSeconds: snapshot.positionSeconds
        ) {
            lastPosition = (mapped.entry.id, mapped.effectivePosition)
        }
    }

    private func refresh() {
        cautionUnavailableCount = traversal.unavailableCount
        guard let program, !program.items.isEmpty else {
            resetPresentation()
            return
        }
        let items = program.items
        let chunkIndex: Int
        let local: Double
        switch state {
        case .complete:
            chunkIndex = items.count - 1
            local = max(items[chunkIndex].durationSeconds, 0)
        case let .heldPaused(_, snapshot):
            if let entryID = snapshot.entryID,
               let effective = snapshot.effectivePositionSeconds,
               let location = traversal.chunkLocation(
                   entryID: entryID,
                   effectivePosition: effective
               ) {
                chunkIndex = location.chunkIndex
                local = location.localPosition
            } else {
                chunkIndex = min(max(snapshot.itemIndex, 0), items.count - 1)
                local = snapshot.positionSeconds
            }
        case .playing:
            chunkIndex = min(max(engine.currentItemIndex, 0), items.count - 1)
            local = engine.currentPositionSeconds
        }

        guard let mapped = traversal.effectivePosition(
            forChunkIndex: chunkIndex,
            localPositionSeconds: local
        ) else {
            resetPresentation()
            return
        }
        let entry = mapped.entry
        let effective = mapped.effectivePosition
        currentProgramEntryID = entry.id
        currentEntryIndex = traversal.entries.firstIndex { $0.id == entry.id } ?? 0
        currentTitle = entry.title
        nextTitle = traversal.nextPlayableEntry(after: entry.id)?.title
        nextSongTitle = nextTitle
        currentRemaining = max(entry.effectiveDuration - effective, 0)
        currentSourceSeconds = traversal.sourceSeconds(
            entryID: entry.id,
            effectivePosition: effective
        )
        currentPosition = state == .complete
            ? traversal.programDuration
            : traversal.position(
                forChunkIndex: chunkIndex,
                localPositionSeconds: local
            )
        elapsedSeconds = currentPosition
        classRemaining = traversal.classRemaining(
            entryID: entry.id,
            effectivePosition: effective
        )
        activeCueID = traversal.activeCue(
            entryID: entry.id,
            effectivePosition: effective
        )?.id
        nextCue = traversal.nextCue(
            entryID: entry.id,
            effectivePosition: effective
        )

        let source = currentSourceSeconds
        if let segment = entry.segments.first(where: {
            source >= $0.startSeconds && source < $0.endSeconds
        }) {
            segmentTitle = segment.name
            segmentRemaining = max(segment.endSeconds - source, 0)
        } else {
            segmentTitle = nil
            segmentRemaining = nil
        }

        if state != .complete {
            lastPosition = (entry.id, effective)
        }
    }

    private func resetPresentation() {
        currentTitle = ""
        nextTitle = nil
        segmentTitle = nil
        currentRemaining = 0
        segmentRemaining = nil
        classRemaining = 0
        elapsedSeconds = 0
        currentEntryIndex = 0
        currentProgramEntryID = nil
        currentPosition = 0
        currentSourceSeconds = 0
        activeCueID = nil
        nextCue = nil
        nextSongTitle = nil
    }

    private func refreshOutput() {
        output = outputProvider.currentOutput()
    }
}
