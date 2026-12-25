import Foundation
import Combine

/// Edit-mode preview transport over the full Playlist program. Loads the real
/// item sequence (including Joins/fades/gains) starting at the selected Entry,
/// maps the engine's chunk position back to the current Entry's
/// Effective/Source Time, and follows playback into following Entries.
@MainActor
final class EditPreviewController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentEntryID: UUID?
    @Published private(set) var effectivePosition: Double = 0
    @Published private(set) var sourcePosition: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var volumeDB: Double = 0

    private static let endEpsilon = 1e-9

    private let engine: PlaybackControlling
    private var program: PlaybackProgram?
    private var entriesByID: [UUID: ProgramEntry] = [:]
    private var loadedEntryID: UUID?
    private var reachedEnd = false

    init(engine: PlaybackControlling = PlaybackEngine()) {
        self.engine = engine
    }

    // MARK: - Loading

    /// Primary API: loads the full program and starts paused at `entryID`.
    func load(
        program: PlaybackProgram,
        entryID: UUID,
        atEffectiveTime: Double = 0
    ) {
        guard let entry = program.entries.first(where: { $0.id == entryID }),
              let firstChunk = entry.programItemIndices.first,
              program.items.indices.contains(firstChunk) else {
            reset()
            return
        }
        if isPlaying {
            engine.pause()
        }
        self.program = program
        entriesByID = Dictionary(uniqueKeysWithValues: program.entries.map { ($0.id, $0) })
        loadedEntryID = entry.id
        reachedEnd = false
        isPlaying = false
        currentEntryID = entry.id
        duration = max(entry.effectiveDuration, 0)

        engine.load(program: program.items, startAt: firstChunk)
        let target = sanitizedEffective(atEffectiveTime, entry: entry)
        effectivePosition = target
        sourcePosition = sourceTime(forEffective: target, entry: entry)
        if target > 0 {
            seekEngine(toEffective: target, entry: entry)
        }
        reachedEnd = isAtProgramEnd(entryID: entry.id, effective: target)
    }

    /// Adapter for callers that already hold a ProgramEntry and its chunks.
    func load(
        entry: ProgramEntry,
        items: [ResolvedItem],
        atEffectiveTime: Double = 0
    ) {
        let synthetic = PlaybackProgram(
            items: items,
            entries: [entry],
            mainDuration: entry.effectiveDuration,
            programDuration: items.reduce(0) { $0 + $1.durationSeconds }
        )
        load(program: synthetic, entryID: entry.id, atEffectiveTime: atEffectiveTime)
    }

    func reset() {
        if isPlaying {
            engine.pause()
        }
        isPlaying = false
        program = nil
        entriesByID = [:]
        loadedEntryID = nil
        reachedEnd = false
        currentEntryID = nil
        duration = 0
        effectivePosition = 0
        sourcePosition = 0
        engine.load(program: [], startAt: 0)
    }

    // MARK: - Transport

    func togglePlay() {
        guard let entryID = currentEntryID ?? loadedEntryID,
              entriesByID[entryID] != nil,
              duration > 0,
              program != nil else {
            isPlaying = false
            return
        }
        if isPlaying {
            pause()
            return
        }
        if reachedEnd || (currentEntryID == lastProgramEntryID && effectivePosition >= duration - Self.endEpsilon) {
            seek(effectiveTime: 0)
        }
        engine.play()
        isPlaying = true
    }

    func pause() {
        if isPlaying {
            syncPositionsFromEngine()
            if isPlaying {
                engine.pause()
                isPlaying = false
            }
        } else {
            engine.pause()
            isPlaying = false
        }
    }

    func seek(effectiveTime: Double) {
        guard let entryID = currentEntryID ?? loadedEntryID,
              let entry = entriesByID[entryID],
              entry.effectiveDuration > 0 else {
            effectivePosition = 0
            sourcePosition = 0
            return
        }
        let wasPlaying = isPlaying
        let target = sanitizedEffective(effectiveTime, entry: entry)
        effectivePosition = target
        sourcePosition = sourceTime(forEffective: target, entry: entry)
        reachedEnd = false

        if isAtProgramEnd(entryID: entryID, effective: target) {
            if wasPlaying { engine.pause() }
            isPlaying = false
            reachedEnd = true
            return
        }
        seekEngine(toEffective: target, entry: entry)
        if wasPlaying {
            engine.play()
            isPlaying = true
        } else {
            isPlaying = false
        }
    }

    /// Source-Time scrub helper: snaps inside a Hard Cut to the nearest
    /// playable edge, then seeks by Effective Time in the current Entry.
    @discardableResult
    func seek(toSourceTime sourceTime: Double) -> Double {
        guard let entryID = currentEntryID ?? loadedEntryID,
              let entry = entriesByID[entryID] else { return 0 }
        let safe = sourceTime.isFinite ? sourceTime : 0
        let snapped = entry.sourceMapping.nearestPlayableSourceTime(to: safe) ?? 0
        let effective = entry.sourceMapping.effectiveTime(forSourceTime: snapped) ?? 0
        seek(effectiveTime: effective)
        return sourcePosition
    }

    func setVolume(_ db: Double) {
        guard db.isFinite else { return }
        let clamped = min(max(db, -40), 0)
        volumeDB = clamped
        (engine as? VolumeControlling)?.setMasterGainDB(clamped)
    }

    func tickPosition() {
        guard program != nil, !entriesByID.isEmpty else { return }
        if reachedEnd && !isPlaying { return }
        syncPositionsFromEngine()
    }

    // MARK: - Position mapping

    private func sanitizedEffective(_ value: Double, entry: ProgramEntry) -> Double {
        let maxDuration = max(entry.effectiveDuration, 0)
        if value.isNaN { return 0 }
        if !value.isFinite { return value > 0 ? maxDuration : 0 }
        return min(max(value, 0), maxDuration)
    }

    private func sourceTime(forEffective effective: Double, entry: ProgramEntry) -> Double {
        let safe = min(max(effective, 0), max(entry.effectiveDuration, 0))
        if let source = entry.sourceMapping.sourceTime(forEffectiveTime: safe) {
            return source
        }
        return 0
    }

    private func chunkLocation(
        forEffective effective: Double,
        entry: ProgramEntry
    ) -> (programIndex: Int, offset: Double)? {
        guard let program else { return nil }
        let chunks = entry.programItemIndices.filter { program.items.indices.contains($0) }
        guard !chunks.isEmpty else { return nil }
        var remaining = max(effective, 0)
        for (offset, chunkIndex) in chunks.enumerated() {
            let chunkDuration = max(program.items[chunkIndex].durationSeconds, 0)
            if remaining < chunkDuration || offset == chunks.count - 1 {
                return (chunkIndex, min(remaining, chunkDuration))
            }
            remaining -= chunkDuration
        }
        return nil
    }

    private func seekEngine(toEffective effective: Double, entry: ProgramEntry) {
        guard let location = chunkLocation(forEffective: effective, entry: entry) else { return }
        engine.startAt(itemIndex: location.programIndex, positionSeconds: location.offset)
    }

    private var lastProgramEntryID: UUID? {
        guard let program else { return nil }
        return program.entries.last?.id
    }

    private func isAtProgramEnd(entryID: UUID, effective: Double) -> Bool {
        guard entryID == lastProgramEntryID,
              let entry = entriesByID[entryID] else { return false }
        return effective >= max(entry.effectiveDuration, 0) - Self.endEpsilon
    }

    private func syncPositionsFromEngine() {
        guard let program, !program.items.isEmpty else { return }
        if isPlaying, let activity = engine as? PlaybackActivityReporting,
           activity.isPlaying == false {
            finishAtEnd()
            return
        }
        let index = engine.currentItemIndex
        guard index >= 0, index < program.items.count,
              let mapped = map(programIndex: index, localPosition: engine.currentPositionSeconds) else {
            finishAtEnd()
            return
        }
        reachedEnd = false
        currentEntryID = mapped.entry.id
        duration = max(mapped.entry.effectiveDuration, 0)
        effectivePosition = mapped.effective
        sourcePosition = mapped.source
        if mapped.isProgramEnd {
            finishAtEnd()
        }
    }

    private func map(
        programIndex: Int,
        localPosition: Double
    ) -> (entry: ProgramEntry, effective: Double, source: Double, isProgramEnd: Bool)? {
        guard let program,
              program.items.indices.contains(programIndex) else { return nil }
        for entry in program.entries.reversed() {
            guard let offset = entry.programItemIndices.firstIndex(of: programIndex) else { continue }
            var cursor = 0.0
            for priorIndex in entry.programItemIndices.prefix(offset) where program.items.indices.contains(priorIndex) {
                cursor += max(program.items[priorIndex].durationSeconds, 0)
            }
            let chunkDuration = max(program.items[programIndex].durationSeconds, 0)
            let local = min(max(localPosition, 0), chunkDuration)
            let effective = min(max(cursor + local, 0), max(entry.effectiveDuration, 0))
            let isLastChunk = programIndex == program.items.count - 1
            let isProgramEnd = isLastChunk && entry.id == lastProgramEntryID
                && (local >= chunkDuration - Self.endEpsilon || effective >= entry.effectiveDuration - Self.endEpsilon)
            return (
                entry,
                effective,
                sourceTime(forEffective: effective, entry: entry),
                isProgramEnd
            )
        }
        return nil
    }

    private func finishAtEnd() {
        if isPlaying {
            engine.pause()
        }
        isPlaying = false
        reachedEnd = true
        if let lastID = lastProgramEntryID, let last = entriesByID[lastID] {
            currentEntryID = lastID
            duration = max(last.effectiveDuration, 0)
            effectivePosition = duration
            sourcePosition = sourceTime(forEffective: duration, entry: last)
        }
    }
}
