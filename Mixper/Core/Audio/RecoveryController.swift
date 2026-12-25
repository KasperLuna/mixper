import Foundation

/// What the Live surface should render. There is deliberately no `.stopped`
/// case: before a session (and after any interruption) the app is held paused
/// with a named reason, so the only path back to audio is `resumeFromHold()`.
enum RecoveryState: Equatable {
    case playing
    case heldPaused(reason: String, snapshot: PlaybackSnapshot)
}

/// Injectable cadence for journaling. Production uses a main-queue dispatch
/// timer; tests drive a fake clock so no wall-clock sleeps are needed.
protocol RecoveryClock: AnyObject {
    var now: Date { get }
    func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void)
    func stopTicking()
}

final class DispatchRecoveryClock: RecoveryClock {
    private var timer: DispatchSourceTimer?

    var now: Date { Date() }

    func startTicking(every interval: TimeInterval, _ tick: @escaping () -> Void) {
        stopTicking()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(20)
        )
        timer.setEventHandler { tick() }
        timer.resume()
        self.timer = timer
    }

    func stopTicking() {
        timer?.cancel()
        timer = nil
    }
}

/// The interruption contract's state machine ("the acceptance heart").
///
/// Owns the only writes to `PlaybackJournal`. While `.playing` it journals
/// `(itemIndex, positionSeconds, inCrossfade)` every 250 ms, which bounds
/// position loss to 250 ms on a crash. Any `Interruption` pauses the engine,
/// journals the hold point synchronously, and publishes `.heldPaused` with a
/// plain-language reason. It never calls `play()` from `handle` or a restore
/// path; `resumeFromHold()` is the single explicit-play door.
///
/// Crossfade derivation (from the engine's item-local position semantics):
/// `currentItemIndex` names the item currently producing audio, and
/// `currentPositionSeconds` is local to that item (`0` at its cut start, or at
/// the seek point). During an overlapped transition the incoming item is
/// current for the overlap's length, which equals the *outgoing* item's
/// `transitionOutSeconds`. So a snapshot is mid-crossfade when the current item
/// has a predecessor with `transitionOutSeconds > 0` and the local position is
/// still inside that overlap. The restore point is then the outgoing item at
/// `outgoing.durationSeconds - outgoing.transitionOutSeconds` (its
/// crossfade-start position), or item 0 at 0 when the very first join is
/// still in flight.
final class RecoveryController {
    private static let journalInterval: TimeInterval = 0.25

    private(set) var state: RecoveryState = .heldPaused(
        reason: "Nothing is playing.",
        snapshot: PlaybackSnapshot(
            playlistID: UUID(),
            itemIndex: 0,
            positionSeconds: 0,
            inCrossfade: false,
            savedAt: .distantPast
        )
    )

    private let engine: PlaybackControlling
    private let journal: PlaybackJournal
    private let clock: RecoveryClock
    private let trackName: (UUID) -> String?
    private let outputName: () -> String

    /// True when the current held state is an alarm (journal save/read
    /// failure or unavailable journaled entry), not a normal user pause.
    private(set) var holdAlarm = false

    private var playlistID = UUID()
    private var program: [ResolvedItem] = []
    /// The journal read failure from the most recent `restoreHeldStateOnLaunch`,
    /// if any. A typed surface for callers (Task 10 shell) that surface the
    /// failure without parsing the plain-language reason string.
    private(set) var lastLaunchJournalError: Error?
    /// Bumped by every `handle`. Callers that drive the engine check it so a
    /// synchronously-reported interruption (e.g. `startAt` hitting a missing
    /// file) cannot be overwritten by the caller's next state assignment.
    private var interruptionGeneration = 0

    init(
        engine: PlaybackControlling,
        journal: PlaybackJournal,
        clock: RecoveryClock = DispatchRecoveryClock(),
        trackName: @escaping (UUID) -> String? = { _ in nil },
        outputName: @escaping () -> String = { "System output" }
    ) {
        self.engine = engine
        self.journal = journal
        self.clock = clock
        self.trackName = trackName
        self.outputName = outputName
        engine.onInterruption = { [weak self] interruption in
            self?.handle(interruption)
        }
    }

    // MARK: - Transport

    /// Starts a Live session and immediately begins journaling.
    func beginLive(
        playlistID: UUID,
        program: [ResolvedItem],
        startAt itemIndex: Int = 0
    ) {
        stopTicking()
        self.playlistID = playlistID
        self.program = program
        let generation = interruptionGeneration
        engine.load(program: program, startAt: itemIndex)
        guard interruptionGeneration == generation else { return }
        state = .playing
        engine.play()
        // `play()` can report an interruption synchronously (e.g. no output).
        // If `handle` already held the session, do not overwrite it.
        guard interruptionGeneration == generation else { return }
        guard case .playing = state else { return }

        let snapshot = liveSnapshot()
        if let error = persist(snapshot) {
            engine.pause()
            holdAlarm = true
            state = .heldPaused(reason: journalFailureReason(error), snapshot: snapshot)
            return
        }
        holdAlarm = false
        startTicking()
    }

    /// Prepares a Live session paused at `itemIndex`/`positionSeconds` without
    /// ever calling `play()`. The explicit `resumeFromHold()` press starts
    /// audio. Journals the starting point so a relaunch restores the hold.
    func prepareLive(
        playlistID: UUID,
        program: [ResolvedItem],
        startAt itemIndex: Int = 0,
        positionSeconds: Double = 0,
        reason: String? = nil
    ) {
        stopTicking()
        self.playlistID = playlistID
        self.program = program
        let index: Int
        if program.isEmpty {
            index = 0
        } else {
            index = min(max(itemIndex, 0), program.count - 1)
        }
        let generation = interruptionGeneration
        engine.load(program: program, startAt: index)
        guard interruptionGeneration == generation else { return }
        if positionSeconds > 0 {
            engine.startAt(itemIndex: index, positionSeconds: max(positionSeconds, 0))
            guard interruptionGeneration == generation else { return }
        }
        let snapshot = liveSnapshot()
        let heldReason = reason
            ?? "Paused at \(formatted(displayPosition(for: snapshot))). Press play to resume."
        if let error = persist(snapshot) {
            holdAlarm = true
            state = .heldPaused(reason: journalFailureReason(error), snapshot: snapshot)
        } else {
            holdAlarm = false
            state = .heldPaused(reason: heldReason, snapshot: snapshot)
        }
    }

    /// Explicit user pause. Journals synchronously before publishing the hold.
    func pause() {
        guard case .playing = state else { return }
        let snapshot = liveSnapshot()
        engine.pause()
        stopTicking()
        if let error = persist(snapshot) {
            holdAlarm = true
            state = .heldPaused(reason: journalFailureReason(error), snapshot: snapshot)
        } else {
            holdAlarm = false
            state = .heldPaused(
                reason: "Paused at \(formatted(displayPosition(for: snapshot))). Press play to resume.",
                snapshot: snapshot
            )
        }
    }

    /// The only path from `.heldPaused` back to audio. It is an explicit play
    /// press; a no-op when already playing.
    func resumeFromHold() {
        guard case let .heldPaused(_, snapshot) = state else { return }
        guard let point = restorePoint(for: snapshot) else {
            holdAlarm = true
            state = .heldPaused(
                reason: unavailableEntryReason(),
                snapshot: snapshot
            )
            return
        }
        let generation = interruptionGeneration
        state = .playing
        holdAlarm = false
        engine.startAt(itemIndex: point.index, positionSeconds: point.position)
        guard interruptionGeneration == generation else { return }
        guard case .playing = state else { return }
        engine.play()
        guard interruptionGeneration == generation else { return }
        guard case .playing = state else { return }

        let live = liveSnapshot()
        if let error = persist(live) {
            engine.pause()
            holdAlarm = true
            state = .heldPaused(reason: journalFailureReason(error), snapshot: live)
            return
        }
        startTicking()
    }

    // MARK: - Interruptions

    func handle(_ interruption: Interruption) {
        interruptionGeneration &+= 1
        let snapshot = liveSnapshot()
        let base = reason(
            for: interruption,
            positionSeconds: displayPosition(for: snapshot)
        )
        engine.pause()
        stopTicking()
        if let error = persist(snapshot) {
            holdAlarm = true
            state = .heldPaused(
                reason: "\(base) The position could not be saved to the journal: \(error.localizedDescription).",
                snapshot: snapshot
            )
        } else {
            holdAlarm = false
            state = .heldPaused(reason: base, snapshot: snapshot)
        }
    }

    // MARK: - Relaunch

    /// Reads the journaled hold point at launch.
    ///
    /// Two distinct outcomes that must not be conflated:
    /// - `nil` with no journal error means "no saved session" (fresh launch).
    /// - `nil` with a journal error publishes `.heldPaused` naming the journal
    ///   failure; it never silently presents an empty session.
    ///
    /// Task 10 pairs this with `restore(snapshot:program:)` to rebuild the
    /// engine paused at the returned hold point.
    @discardableResult
    func restoreHeldStateOnLaunch() -> PlaybackSnapshot? {
        let snapshot = journal.load()
        if let error = journal.takeLastError() {
            lastLaunchJournalError = error
            holdAlarm = true
            state = .heldPaused(
                reason: "Could not read the saved playback position (journal error: \(error.localizedDescription)). Nothing is playing; press play when ready.",
                snapshot: idleSnapshot()
            )
            return nil
        }
        lastLaunchJournalError = nil
        guard let snapshot else { return nil }

        playlistID = snapshot.playlistID
        let point = restorePoint(for: snapshot)
        let display = snapshot.effectivePositionSeconds ?? point?.position ?? snapshot.positionSeconds
        holdAlarm = false
        state = .heldPaused(
            reason: "Session was interrupted — paused at \(formatted(display)). Press play to resume.",
            snapshot: snapshot
        )
        return snapshot
    }

    /// Rebuilds the engine paused at the snapshot's hold point. Never plays.
    /// Returns `false` when `startAt` synchronously reported an interruption;
    /// in that case the controller published the interruption hold and callers
    /// must not proceed to `resumeFromHold()`.
    @discardableResult
    func restore(snapshot: PlaybackSnapshot, program: [ResolvedItem]) -> Bool {
        stopTicking()
        self.playlistID = snapshot.playlistID
        self.program = program
        guard let point = restorePoint(for: snapshot) else {
            holdAlarm = true
            state = .heldPaused(
                reason: unavailableEntryReason(),
                snapshot: snapshot
            )
            return false
        }
        let generation = interruptionGeneration
        engine.startAt(itemIndex: point.index, positionSeconds: point.position)
        guard interruptionGeneration == generation else { return false }
        let display = snapshot.effectivePositionSeconds ?? point.position
        holdAlarm = false
        state = .heldPaused(
            reason: "Paused at \(formatted(display)). Press play to resume.",
            snapshot: snapshot
        )
        return true
    }

    // MARK: - Journaling

    private func startTicking() {
        clock.startTicking(every: Self.journalInterval) { [weak self] in
            self?.tick()
        }
    }

    private func stopTicking() {
        clock.stopTicking()
    }

    private func tick() {
        guard case .playing = state else { return }
        let snapshot = liveSnapshot()
        if let error = persist(snapshot) {
            engine.pause()
            stopTicking()
            holdAlarm = true
            state = .heldPaused(reason: journalFailureReason(error), snapshot: snapshot)
        }
    }

    private func persist(_ snapshot: PlaybackSnapshot) -> Error? {
        journal.save(snapshot)
        return journal.takeLastError()
    }

    // MARK: - Snapshot math

    private func liveSnapshot() -> PlaybackSnapshot {
        let index = engine.currentItemIndex
        let position = engine.currentPositionSeconds
        let coordinates = liveCoordinates(index: index, position: position)
        return PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: index,
            positionSeconds: position,
            inCrossfade: isMidCrossfade(index: index, position: position),
            savedAt: clock.now,
            entryID: coordinates.entryID,
            effectivePositionSeconds: coordinates.effectivePosition,
            sourcePositionSeconds: coordinates.sourcePosition
        )
    }

    /// Logical entry + Effective Time within it + Source Time for a chunk-local
    /// engine position. Chunks of one Playlist Entry share `sourceItemID`.
    private func liveCoordinates(
        index: Int,
        position: Double
    ) -> (entryID: UUID?, effectivePosition: Double?, sourcePosition: Double?) {
        guard program.indices.contains(index) else {
            return (nil, nil, nil)
        }
        let item = program[index]
        let entryID = item.sourceItemID
        let local = min(max(position, 0), max(item.durationSeconds, 0))
        var effective = 0.0
        for prior in 0..<index where program[prior].sourceItemID == entryID {
            effective += max(program[prior].durationSeconds, 0)
        }
        effective += local
        var source: Double?
        if !item.isSilence,
           item.outFrame > item.inFrame,
           item.durationSeconds > 0 {
            let rate = Double(item.outFrame - item.inFrame) / item.durationSeconds
            if rate.isFinite, rate > 0 {
                source = Double(item.inFrame) / rate + local
            }
        }
        return (entryID, effective, source)
    }

    private func displayPosition(for snapshot: PlaybackSnapshot) -> Double {
        snapshot.effectivePositionSeconds ?? snapshot.positionSeconds
    }

    private func isMidCrossfade(index: Int, position: Double) -> Bool {
        guard index > 0, index < program.count else { return false }
        let outgoing = program[index - 1]
        return outgoing.transitionOutSeconds > 0
            && position < outgoing.transitionOutSeconds
    }

    /// Maps a journaled snapshot to the point audio should resume from.
    /// Returns nil when the snapshot names a logical entry that no longer has
    /// any chunks in the program (removed/unavailable); callers show a clear
    /// unavailable state instead of remapping to an arbitrary item index.
    private func restorePoint(for snapshot: PlaybackSnapshot) -> (index: Int, position: Double)? {
        guard !program.isEmpty else {
            return (max(snapshot.itemIndex, 0), max(snapshot.positionSeconds, 0))
        }
        if snapshot.inCrossfade {
            let previousIndex = snapshot.itemIndex - 1
            guard previousIndex >= 0, previousIndex < program.count else {
                return (0, 0)
            }
            let outgoing = program[previousIndex]
            let crossfadeStart = max(
                outgoing.durationSeconds - outgoing.transitionOutSeconds,
                0
            )
            return (previousIndex, crossfadeStart)
        }
        if let entryID = snapshot.entryID,
           let effective = snapshot.effectivePositionSeconds {
            let chunks = program.indices.filter { program[$0].sourceItemID == entryID }
            guard !chunks.isEmpty else { return nil }
            var remaining = max(effective, 0)
            for (offset, index) in chunks.enumerated() {
                let duration = max(program[index].durationSeconds, 0)
                if remaining < duration || offset == chunks.count - 1 {
                    return (index, min(remaining, duration))
                }
                remaining -= duration
            }
        }
        let index = min(max(snapshot.itemIndex, 0), program.count - 1)
        return (index, max(snapshot.positionSeconds, 0))
    }

    private func idleSnapshot() -> PlaybackSnapshot {
        PlaybackSnapshot(
            playlistID: playlistID,
            itemIndex: 0,
            positionSeconds: 0,
            inCrossfade: false,
            savedAt: clock.now,
            entryID: nil,
            effectivePositionSeconds: nil,
            sourcePositionSeconds: nil
        )
    }

    // MARK: - Plain-language reasons

    private func reason(for interruption: Interruption, positionSeconds: Double) -> String {
        let at = formatted(positionSeconds)
        switch interruption {
        case .deviceChanged:
            return "Output device changed to “\(outputName())” — paused at \(at). Press play to resume."
        case .outputUnavailable:
            return "No audio output available on “\(outputName())” — paused at \(at). Press play to resume."
        case .engineStopped:
            return "Audio playback stopped — paused at \(at). Press play to resume."
        case .fileMissing(let trackID):
            let name = trackName(trackID) ?? trackID.uuidString
            return "Track \"\(name)\" is missing — paused at \(at). Restore the file, then press play to resume."
        }
    }

    private func journalFailureReason(_ error: Error) -> String {
        "Playback paused: the position could not be saved to the journal (\(error.localizedDescription)). Fix storage before relying on resume."
    }

    private func unavailableEntryReason() -> String {
        "Saved position is in an entry that is no longer available in this Playlist. Nothing is playing; press play when ready."
    }

    private func formatted(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
