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
        case .wired: return "wired — low latency"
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
            reason: "mixper Live session"
        )
    }

    func end() {
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}

// MARK: - Program metadata

/// Logical Live position: a Playlist Entry ID plus Effective Time inside it.
struct LivePosition: Equatable {
    var entryID: UUID
    var effectivePosition: Double
}

struct LiveProgramInfo: Equatable {
    var playlistName: String = "Class"
    var notes: String = ""
    var traversal: LiveTraversal = .empty
}

// MARK: - View-state presentation

enum LiveHoldKind: Equatable {
    case ready
    case userPaused
    case interruption
    case relaunchRestored
}

enum LiveBannerKind: Equatable {
    case none
    case readyPaused
    case paused
    case interruption
    case restoredHold
    case complete
}

struct LiveBannerState: Equatable {
    let kind: LiveBannerKind
    let message: String?
    let isAlarm: Bool
    let canResume: Bool
}

struct LiveCueRow: Identifiable, Equatable {
    let id: UUID
    let timeText: String
    let text: String
    let tag: AnnotationTag?
    let isActive: Bool
    let isPoint: Bool

    var displayText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return tag?.label ?? "Cue"
    }
}

struct LiveTracklistRow: Identifiable, Equatable {
    let id: UUID
    let title: String
    let subtitle: String
    let role: PlaylistEntryRole
    let roleLabel: String
    let effectiveDuration: Double
    let effectiveDurationText: String
    let isCurrent: Bool
    let isUnavailable: Bool
    let isSkipped: Bool
    let cautionText: String?
    let autoGainDB: Double?
}

struct LiveCueSheetEntry: Identifiable, Equatable {
    let id: UUID
    let role: PlaylistEntryRole
    let title: String
    let subtitle: String
    let brief: String
    let roleLabel: String
    let isCurrent: Bool
    let isUnavailable: Bool
    let isSkipped: Bool
    let cautionText: String?
    let autoGainDB: Double?
    let cues: [LiveCueRow]
    let heroText: String
    let activeCueText: String?
    let activeCueRemainingSeconds: Double?
    let activeCueTag: AnnotationTag?
    let nextCueText: String?
    let nextCueInSeconds: Double?
    let nextSongTitle: String?
    let nextSongInSeconds: Double?
    let remainingSeconds: Double
}

struct LiveViewState: Equatable {
    let playlistName: String
    let entries: [LiveTracklistRow]
    let cueSheet: [LiveCueSheetEntry]
    let currentEntryID: UUID?
    let currentTitle: String
    let activeCueText: String?
    let activeCueRemainingSeconds: Double?
    let activeCueTag: AnnotationTag?
    let heroText: String
    let nextLineText: String?
    let cautionText: String?
    let skippedUnavailableCount: Int
    let classRemaining: Double
    let classRemainingText: String
    let currentSourceSeconds: Double
    let currentEffectivePosition: Double
    let currentEffectiveDuration: Double
    let currentSourceText: String
    let isScrubUnlocked: Bool
    let autoFollowActive: Bool
    let banner: LiveBannerState
    let isWireless: Bool
    let outputName: String
    let outputLatencyClass: String
    let isPlaying: Bool
    let canToggleTransport: Bool
    let canNext: Bool
    let canRestart: Bool
    let canDuck: Bool
    let canChangeVolume: Bool
    let heldReason: String?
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
    private static let boundaryEpsilon: Double = 0.000_001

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
    @Published private(set) var isScrubUnlocked: Bool = false
    @Published private(set) var currentEntryIndex: Int = 0
    @Published private(set) var currentProgramEntryID: UUID?
    @Published private(set) var currentEffectivePosition: Double = 0
    @Published private(set) var currentPosition: Double = 0
    @Published private(set) var currentSourceSeconds: Double = 0
    @Published private(set) var activeCueID: UUID?
    @Published private(set) var nextCue: LiveCue?
    @Published private(set) var nextSongTitle: String?
    @Published private(set) var autoFollowActive: Bool = true
    @Published private(set) var cautionUnavailableCount: Int = 0
    @Published private(set) var holdKind: LiveHoldKind = .ready

    var entries: [LiveEntry] { info.traversal.entries }
    var viewState: LiveViewState { LiveViewState.make(from: self) }
    var isWireless: Bool { output.isWireless }

    /// Current logical entry + Effective Time, suitable as the seed for a
    /// rebuilt program when Task 14 returns to Live after edits.
    var currentLogicalPosition: LivePosition? {
        guard let entryID = currentProgramEntryID else { return nil }
        return LivePosition(
            entryID: entryID,
            effectivePosition: currentEffectivePosition
        )
    }

    /// Fired when the hold-to-confirm unlock reaches its threshold. The shell
    /// uses it to leave Live; the Live view has no other edit affordances.
    var onUnlock: (() -> Void)?

    /// Fired once per completed Playlist Entry playback (Track ID). Skipped,
    /// jumped, restarted, and held entries never fire.
    var onTrackCompleted: ((UUID) -> Void)?

    let playlistID: UUID
    @Published private(set) var info: LiveProgramInfo

    private let controller: RecoveryController
    private let engine: PlaybackControlling
    private var program: PlaybackProgram?
    private var traversal: LiveTraversal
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
    private var observedPlayingEntryID: UUID?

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
        self.holdKind = .ready
        self.cautionUnavailableCount = resolvedInfo.traversal.unavailableCount
        refreshOutput()
        refresh()
    }

    // MARK: - Lifecycle

    /// Go Live. First call starts paused at the first sequence entry (first
    /// Walk-in else first Main, 0:00). Returning to Live within the same
    /// session preserves the last logical position, still paused, and a
    /// completed session stays terminal `.complete`. An explicit `seed` starts
    /// paused at that logical entry + Effective Time (clamped/snapped into the
    /// current program); it never autoplays.
    func beginLive(seed: LivePosition? = nil) {
        guard let program, !program.items.isEmpty,
              !traversal.playableEntries.isEmpty else { return }
        if state == .complete, seed == nil {
            if !activated { activate() }
            refresh()
            return
        }
        if activated, seed == nil {
            refresh()
            return
        }
        let requested = seed ?? (sessionStarted ? lastPosition.map {
            LivePosition(entryID: $0.entryID, effectivePosition: $0.effectivePosition)
        } : nil)
        let target = requested.flatMap(normalizedSeed) ?? defaultStartPosition()
        guard let target else { return }
        sessionStarted = true
        requiresRestoreBeforeResume = false
        guard preparePaused(at: target) else { return }
        activate()
    }

    private func defaultStartPosition() -> LivePosition? {
        guard let startID = traversal.firstSequenceEntryID(),
              let startEntry = traversal.entry(forEntryID: startID),
              !startEntry.programItemIndices.isEmpty else { return nil }
        return LivePosition(entryID: startID, effectivePosition: 0)
    }

    /// Clamps a logical seed into its entry's Effective Time and resolves it
    /// through the current chunk map, so cuts/removals cannot leave playback
    /// inside a cut or outside the program.
    private func normalizedSeed(_ seed: LivePosition) -> LivePosition? {
        guard let entry = traversal.entry(forEntryID: seed.entryID),
              !entry.isTombstone,
              !entry.programItemIndices.isEmpty else { return nil }
        let position: Double
        if seed.effectivePosition.isNaN {
            position = 0
        } else if seed.effectivePosition < 0 {
            position = 0
        } else {
            position = min(seed.effectivePosition, entry.effectiveDuration)
        }
        guard let location = traversal.chunkLocation(
            entryID: entry.id,
            effectivePosition: position
        ) else { return nil }
        guard let snapped = traversal.effectivePosition(
            forChunkIndex: location.chunkIndex,
            localPositionSeconds: location.localPosition
        ) else {
            return LivePosition(entryID: entry.id, effectivePosition: position)
        }
        return LivePosition(
            entryID: entry.id,
            effectivePosition: min(max(snapped.effectivePosition, 0), entry.effectiveDuration)
        )
    }

    /// Loads the current program paused at `target` (no `play()`). Used by
    /// `beginLive` and program replacement/seed paths.
    @discardableResult
    private func preparePaused(at target: LivePosition) -> Bool {
        guard let program, !program.items.isEmpty,
              let location = traversal.chunkLocation(
                  entryID: target.entryID,
                  effectivePosition: target.effectivePosition
              ) else { return false }
        lastEndObservation = nil
        if isEndOfLastChunk(
            chunkIndex: location.chunkIndex,
            localPosition: location.localPosition
        ) {
            lastPosition = (target.entryID, target.effectivePosition)
            state = .complete
            holdKind = .ready
            refresh()
            return true
        }
        controller.prepareLive(
            playlistID: playlistID,
            program: program.items,
            startAt: location.chunkIndex,
            positionSeconds: location.localPosition
        )
        lastPosition = (target.entryID, target.effectivePosition)
        state = Self.map(controller.state)
        holdKind = controller.holdAlarm ? .interruption : .ready
        refresh()
        return true
    }

    private func isEndOfLastChunk(chunkIndex: Int, localPosition: Double) -> Bool {
        guard let program, !program.items.isEmpty else { return false }
        guard chunkIndex == program.items.count - 1 else { return false }
        let duration = max(program.items[chunkIndex].durationSeconds, 0)
        return duration <= 0 || localPosition >= duration - Self.boundaryEpsilon
    }

    /// Replaces the Live program after edits (Task 14 rebuild path). Keeps the
    /// current logical entry + Effective Time, clamped/snapped into the new
    /// program, and leaves playback paused (never autoplays). If the session
    /// was active, the timer/sleep attachment is re-armed while remaining
    /// paused until the user explicitly resumes.
    func replaceProgram(
        _ newProgram: PlaybackProgram?,
        info newInfo: LiveProgramInfo? = nil
    ) {
        lockScrub()
        observedPlayingEntryID = nil
        let preserved = currentLogicalPosition
            ?? lastPosition.map {
                LivePosition(entryID: $0.entryID, effectivePosition: $0.effectivePosition)
            }
        let wasComplete = state == .complete
        let wasActive = activated
        if wasActive { deactivate() }
        program = newProgram
        var resolved = newInfo ?? info
        if let newInfo, !newInfo.traversal.entries.isEmpty {
            resolved = newInfo
        } else if let newProgram {
            resolved.traversal = LiveTraversal.make(
                program: newProgram,
                skipUnavailable: true
            )
        } else {
            resolved.traversal = .empty
        }
        info = resolved
        traversal = resolved.traversal
        cautionUnavailableCount = resolved.traversal.unavailableCount

        guard let newProgram, !newProgram.items.isEmpty,
              !traversal.playableEntries.isEmpty else {
            lastPosition = preserved.map { ($0.entryID, $0.effectivePosition) }
            if wasComplete {
                state = .complete
            } else {
                resetPresentation()
            }
            return
        }
        guard sessionStarted else {
            lastPosition = preserved.map { ($0.entryID, $0.effectivePosition) }
            return
        }
        if wasComplete {
            lastPosition = preserved.map { ($0.entryID, $0.effectivePosition) }
            state = .complete
            holdKind = .ready
            refresh()
            if wasActive { activate() }
            return
        }
        let target = preserved.flatMap(normalizedSeed) ?? defaultStartPosition()
        guard let target, preparePaused(at: target) else { return }
        if wasActive { activate() }
    }

    /// Wires a launch-restored hold (after `restoreHeldStateOnLaunch` returned a
    /// snapshot). No audio; the first `resume` performs `restore` then resume.
    func presentRestoredHold() {
        requiresRestoreBeforeResume = true
        sessionStarted = true
        activate()
        syncFromController()
        if case let .heldPaused(_, snapshot) = state,
           isRestoredSnapshotAtProgramEnd(snapshot) {
            requiresRestoreBeforeResume = false
            state = .complete
            holdKind = .ready
            refresh()
            return
        }
        holdKind = .relaunchRestored
        refresh()
        capturePositionFromHeldSnapshot()
    }

    private func isRestoredSnapshotAtProgramEnd(_ snapshot: PlaybackSnapshot) -> Bool {
        guard let entryID = snapshot.entryID,
              let effective = snapshot.effectivePositionSeconds,
              let entry = traversal.entry(forEntryID: entryID),
              !entry.isTombstone else { return false }
        guard traversal.playableEntries.last?.id == entry.id else { return false }
        return effective >= entry.effectiveDuration - Self.boundaryEpsilon
    }

    /// Ends the active Live attachment: timer, sleep assertion, output refresh
    /// stopped. The logical position is kept for a later `beginLive` in the same
    /// session. Idempotent so a complete banner dismissed twice cannot
    /// double-release.
    func deactivate() {
        cancelUnlockHold()
        lockScrub()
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
        lockScrub()
        switch state {
        case .playing:
            controller.pause()
            syncFromController()
            holdKind = controller.holdAlarm ? .interruption : .userPaused
            refresh()
        case .heldPaused:
            resume()
        case .complete:
            break
        }
    }

    /// The only held -> audio path. A programless hold stays held.
    func resume() {
        lockScrub()
        engine.duck(false)
        guard case let .heldPaused(_, snapshot) = state else { return }
        guard let program, !program.items.isEmpty else {
            syncFromController()
            return
        }
        if requiresRestoreBeforeResume {
            let restored = controller.restore(snapshot: snapshot, program: program.items)
            syncFromController()
            guard restored, case .heldPaused = state else {
                if !restored { holdKind = .interruption }
                refresh()
                return
            }
            requiresRestoreBeforeResume = false
        }
        controller.resumeFromHold()
        syncFromController()
        if case .heldPaused = state {
            holdKind = .interruption
        }
        refresh()
        refreshOutput()
    }

    func next() {
        lockScrub()
        observedPlayingEntryID = nil
        guard case .playing = state,
              let program,
              !program.items.isEmpty,
              let current = currentLiveEntry() else { return }
        guard let next = traversal.nextPlayableEntry(after: current.id),
              let firstChunk = next.programItemIndices.first else { return }
        engine.jumpToItem(firstChunk)
        refresh()
    }

    func canJump(to entryID: UUID) -> Bool {
        guard state != .complete,
              let program,
              !program.items.isEmpty,
              let entry = traversal.entry(forEntryID: entryID),
              !entry.isTombstone else { return false }
        return entry.programItemIndices.contains { program.items.indices.contains($0) }
    }

    /// Jumps to the first chunk of a playable entry. Playing keeps playing;
    /// any paused/held state stays paused at the entry start and never plays.
    func jump(to entryID: UUID) {
        lockScrub()
        observedPlayingEntryID = nil
        guard canJump(to: entryID),
              let program,
              !program.items.isEmpty,
              let entry = traversal.entry(forEntryID: entryID),
              let firstChunk = entry.programItemIndices.first(where: {
                  program.items.indices.contains($0)
              }) else { return }

        if case .playing = state {
            lastEndObservation = nil
            engine.jumpToItem(firstChunk)
            refresh()
            return
        }

        guard case let .heldPaused(reason, _) = state else { return }
        let previousKind = holdKind
        controller.prepareLive(
            playlistID: playlistID,
            program: program.items,
            startAt: firstChunk,
            positionSeconds: 0,
            reason: previousKind == .interruption ? reason : nil
        )
        requiresRestoreBeforeResume = false
        syncFromController()
        holdKind = controller.holdAlarm ? .interruption : previousKind
        lastPosition = (entryID, 0)
        refresh()
    }

    func restartCurrent() {
        lockScrub()
        observedPlayingEntryID = nil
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
        guard db.isFinite else { return }
        let clamped = min(max(db, -40), 0)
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

    // MARK: - Scrub (lock toggle, current entry only)

    func toggleScrubUnlock() {
        guard state != .complete, currentProgramEntryID != nil else {
            isScrubUnlocked = false
            return
        }
        isScrubUnlocked.toggle()
    }

    func lockScrub() {
        isScrubUnlocked = false
    }

    /// Seeks within the current Entry's Effective Time (0...1 of its
    /// Effective Duration). Respects Hard Cut mapping and never changes entry.
    @discardableResult
    func scrub(toEffectiveFraction fraction: Double) -> Bool {
        guard isScrubUnlocked,
              state != .complete,
              let program,
              !program.items.isEmpty,
              let entryID = currentProgramEntryID,
              let entry = traversal.entry(forEntryID: entryID),
              entry.effectiveDuration > 0 else { return false }
        let clampedFraction = min(max(fraction, 0), 1)
        let maxEffective = max(entry.effectiveDuration - 0.001, 0)
        let effective = min(clampedFraction * entry.effectiveDuration, maxEffective)
        return seekWithinCurrentEntry(
            effective,
            entryID: entryID,
            entry: entry,
            program: program
        )
    }

    /// Seeks from a waveform Source Time, snapping out of Hard Cuts to the
    /// nearest playable edge. Stays inside the current Entry.
    @discardableResult
    func scrub(toSourceTime sourceSeconds: Double) -> Bool {
        guard isScrubUnlocked,
              state != .complete,
              let program,
              !program.items.isEmpty,
              let entryID = currentProgramEntryID,
              let entry = traversal.entry(forEntryID: entryID),
              entry.effectiveDuration > 0 else { return false }
        guard let playable = entry.sourceMapping.nearestPlayableSourceTime(
            to: sourceSeconds
        ), let effective = entry.sourceMapping.effectiveTime(forSourceTime: playable) else {
            return false
        }
        let maxEffective = max(entry.effectiveDuration - 0.001, 0)
        return seekWithinCurrentEntry(
            min(max(effective, 0), maxEffective),
            entryID: entryID,
            entry: entry,
            program: program
        )
    }

    private func seekWithinCurrentEntry(
        _ effective: Double,
        entryID: UUID,
        entry: LiveEntry,
        program: PlaybackProgram
    ) -> Bool {
        guard let location = traversal.chunkLocation(
            entryID: entryID,
            effectivePosition: effective
        ), program.items.indices.contains(location.chunkIndex) else { return false }

        switch state {
        case .playing:
            lastEndObservation = nil
            engine.startAt(
                itemIndex: location.chunkIndex,
                positionSeconds: location.localPosition
            )
            engine.play()
        case let .heldPaused(_, _):
            let previousKind = holdKind
            controller.prepareLive(
                playlistID: playlistID,
                program: program.items,
                startAt: location.chunkIndex,
                positionSeconds: location.localPosition,
                reason: nil
            )
            requiresRestoreBeforeResume = false
            syncFromController()
            holdKind = controller.holdAlarm ? .interruption : previousKind
        case .complete:
            return false
        }
        refresh()
        return true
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
        recordEntryTransitionIfNeeded()
        checkForEnd()
    }

    private func recordEntryTransitionIfNeeded() {
        guard let currentID = currentProgramEntryID else { return }
        if let observed = observedPlayingEntryID, observed != currentID {
            reportCompletion(entryID: observed)
            lockScrub()
        }
        observedPlayingEntryID = currentID
    }

    private func reportCompletion(entryID: UUID) {
        guard let trackID = traversal.entry(forEntryID: entryID)?.track?.id else { return }
        onTrackCompleted?(trackID)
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
        if let completed = currentProgramEntryID {
            reportCompletion(entryID: completed)
        }
        observedPlayingEntryID = nil
        lockScrub()
        refresh()
    }

    private func syncFromController() {
        if state == .complete { return }
        let previous = state
        let mapped = Self.map(controller.state)
        state = mapped
        if case .heldPaused = mapped {
            if controller.holdAlarm {
                holdKind = .interruption
            } else if case .playing = previous {
                holdKind = .interruption
            }
            if case .playing = previous {
                refreshOutput()
            }
        }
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
        currentEffectivePosition = effective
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
        currentEffectivePosition = 0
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


extension LiveViewState {
    @MainActor
    static func make(from viewModel: LiveViewModel) -> LiveViewState {
        let entries = viewModel.entries
        let traversal = viewModel.info.traversal
        let currentID = viewModel.currentProgramEntryID
        let effective = viewModel.currentEffectivePosition
        let activeCueID = viewModel.activeCueID
        let currentEntry = currentID.flatMap { traversal.entry(forEntryID: $0) }
        let activeCue = activeCueID.flatMap { id in
            currentEntry?.cues.first { $0.id == id }
        }
        let activeCueRemaining = activeCue.flatMap { cue -> Double? in
            guard !cue.isPoint else { return nil }
            return cue.effectiveRanges
                .filter { $0.contains(effective) }
                .map { max($0.upperBound - effective, 0) }
                .max()
        }
        let nextCue = viewModel.nextCue
        let nextCueText = nextCue.map { cueText($0) }
        let nextCueInSeconds = nextCue.map {
            max($0.startEffectiveSeconds - effective, 0)
        }
        let remaining = max(viewModel.currentRemaining, 0)
        let nextLineText: String?
        if let nextCue, let nextCueText {
            nextLineText = "Next: \(nextCueText) in \(timeText(nextCueInSeconds ?? 0))"
        } else if let nextSong = viewModel.nextSongTitle {
            nextLineText = "Next song in \(timeText(remaining)): \(nextSong)"
        } else if currentID != nil {
            nextLineText = "Class ends in \(timeText(remaining))"
        } else {
            nextLineText = nil
        }
        // Focused cue: the currently active cue, otherwise the last cue whose
        // start has passed (even after its range/point ended). Never fall back
        // to the Track title/brief in the cue hero.
        let lastStartedCue = currentEntry?.cues.last {
            $0.startEffectiveSeconds <= effective + 1e-9
        }
        let focusedCue = activeCue ?? lastStartedCue
        let heroText = focusedCue.map(cueText) ?? ""
        let skippedCount = viewModel.cautionUnavailableCount
        let cautionText: String?
        if skippedCount > 0 {
            let noun = skippedCount == 1 ? "track" : "tracks"
            cautionText = "\(skippedCount) unavailable \(noun) skipped — shown in the tracklist."
        } else {
            cautionText = nil
        }

        let tracklist = entries.map { entry in
            LiveTracklistRow(
                id: entry.id,
                title: entry.title,
                subtitle: entry.subtitle,
                role: entry.role,
                roleLabel: entry.role.displayName,
                effectiveDuration: entry.effectiveDuration,
                effectiveDurationText: timeText(entry.effectiveDuration),
                isCurrent: entry.id == currentID,
                isUnavailable: entry.isTombstone,
                isSkipped: entry.isSkipped,
                cautionText: entry.isTombstone ? "Unavailable" : nil,
                autoGainDB: entry.autoGainDB
            )
        }

        let cueSheet = entries.map { entry -> LiveCueSheetEntry in
            let isCurrent = entry.id == currentID
            let rows = entry.cues.map { cue in
                LiveCueRow(
                    id: cue.id,
                    timeText: timeText(cue.startEffectiveSeconds),
                    text: cue.text,
                    tag: cue.tag,
                    isActive: isCurrent && cue.id == activeCueID,
                    isPoint: cue.isPoint
                )
            }
            let rowHero: String
            if isCurrent {
                rowHero = heroText
            } else {
                let trimmedBrief = entry.brief.trimmingCharacters(in: .whitespacesAndNewlines)
                rowHero = trimmedBrief.isEmpty ? entry.title : trimmedBrief
            }
            return LiveCueSheetEntry(
                id: entry.id,
                role: entry.role,
                title: entry.title,
                subtitle: entry.subtitle,
                brief: entry.brief,
                roleLabel: entry.role.displayName,
                isCurrent: isCurrent,
                isUnavailable: entry.isTombstone,
                isSkipped: entry.isSkipped,
                cautionText: entry.isTombstone ? "Unavailable" : nil,
                autoGainDB: entry.autoGainDB,
                cues: rows,
                heroText: rowHero,
                activeCueText: isCurrent ? activeCue.map(cueText) : nil,
                activeCueRemainingSeconds: isCurrent ? activeCueRemaining : nil,
                activeCueTag: isCurrent ? focusedCue?.tag : nil,
                nextCueText: isCurrent ? nextCueText : nil,
                nextCueInSeconds: isCurrent ? nextCueInSeconds : nil,
                nextSongTitle: isCurrent ? viewModel.nextSongTitle : nil,
                nextSongInSeconds: isCurrent ? remaining : nil,
                remainingSeconds: isCurrent ? remaining : entry.effectiveDuration
            )
        }

        let banner: LiveBannerState
        switch viewModel.state {
        case .playing:
            banner = LiveBannerState(
                kind: .none,
                message: nil,
                isAlarm: false,
                canResume: false
            )
        case .complete:
            banner = LiveBannerState(
                kind: .complete,
                message: "Class complete. Hold the lock to edit.",
                isAlarm: false,
                canResume: false
            )
        case .heldPaused:
            let reason = viewModel.heldReason ?? "Playback paused."
            switch viewModel.holdKind {
            case .ready:
                banner = LiveBannerState(
                    kind: .readyPaused,
                    message: "Paused — press Play to start.",
                    isAlarm: false,
                    canResume: true
                )
            case .userPaused:
                banner = LiveBannerState(
                    kind: .paused,
                    message: reason,
                    isAlarm: false,
                    canResume: true
                )
            case .interruption:
                banner = LiveBannerState(
                    kind: .interruption,
                    message: reason,
                    isAlarm: true,
                    canResume: true
                )
            case .relaunchRestored:
                banner = LiveBannerState(
                    kind: .restoredHold,
                    message: reason,
                    isAlarm: true,
                    canResume: true
                )
            }
        }

        return LiveViewState(
            playlistName: viewModel.info.playlistName,
            entries: tracklist,
            cueSheet: cueSheet,
            currentEntryID: currentID,
            currentTitle: viewModel.currentTitle,
            activeCueText: activeCue.map(cueText),
            activeCueRemainingSeconds: activeCueRemaining,
            activeCueTag: focusedCue?.tag,
            heroText: heroText,
            nextLineText: nextLineText,
            cautionText: cautionText,
            skippedUnavailableCount: skippedCount,
            classRemaining: viewModel.classRemaining,
            classRemainingText: timeText(viewModel.classRemaining),
            currentSourceSeconds: viewModel.currentSourceSeconds,
            currentEffectivePosition: effective,
            currentEffectiveDuration: currentEntry?.effectiveDuration ?? 0,
            currentSourceText: timeText(viewModel.currentSourceSeconds),
            isScrubUnlocked: viewModel.isScrubUnlocked,
            autoFollowActive: viewModel.autoFollowActive,
            banner: banner,
            isWireless: viewModel.isWireless,
            outputName: viewModel.output.name,
            outputLatencyClass: viewModel.output.latencyClass,
            isPlaying: {
                if case .playing = viewModel.state { return true }
                return false
            }(),
            canToggleTransport: viewModel.canToggleTransport,
            canNext: viewModel.canNext,
            canRestart: viewModel.canRestart,
            canDuck: viewModel.canDuck,
            canChangeVolume: viewModel.canChangeVolume,
            heldReason: viewModel.heldReason
        )
    }

    private static func cueText(_ cue: LiveCue) -> String {
        let trimmed = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return cue.tag?.label ?? "Cue"
    }

    private static func timeText(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(seconds, 0) : 0
        let total = Int(value.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
