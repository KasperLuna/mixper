import Foundation
import Combine

/// Edit-mode preview transport for one Playlist Entry. Loads only the selected
/// entry's chunks (built as a single-entry program with no join) so gains and
/// fades match the PlaybackProgramBuilder, maps engine chunk positions back to
/// Effective/Source Time, and never advances into the next entry or autoplays.
@MainActor
final class EditPreviewController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var effectivePosition: Double = 0
    @Published private(set) var sourcePosition: Double = 0
    @Published private(set) var duration: Double = 0

    private static let endEpsilon = 1e-9

    private let engine: PlaybackControlling
    private var loadedEntry: ProgramEntry?
    private var mapping: TimeMapping?
    private var chunks: [ResolvedItem] = []
    private var chunkStarts: [Double] = []
    private var reachedEnd = false

    init(engine: PlaybackControlling = PlaybackEngine()) {
        self.engine = engine
    }

    // MARK: - Loading

    /// Primary preview API: slices the selected entry's chunks out of `program`
    /// (normally a single-entry program built with no join).
    func load(
        program: PlaybackProgram,
        entryID: UUID,
        atEffectiveTime: Double = 0
    ) {
        guard let entry = program.entries.first(where: { $0.id == entryID }) else {
            reset()
            return
        }
        let selectedChunks = entry.programItemIndices.compactMap { index -> ResolvedItem? in
            guard program.items.indices.contains(index) else { return nil }
            var item = program.items[index]
            item.fadeInSeconds = 0
            item.fadeOutSeconds = 0
            item.transitionOutSeconds = 0
            return item
        }
        configure(entry: entry, chunks: selectedChunks, atEffectiveTime: atEffectiveTime)
    }

    /// Adapter for callers that already hold a ProgramEntry and its chunks.
    func load(
        entry: ProgramEntry,
        items: [ResolvedItem],
        atEffectiveTime: Double = 0
    ) {
        configure(entry: entry, chunks: items, atEffectiveTime: atEffectiveTime)
    }

    func reset() {
        if isPlaying {
            engine.pause()
        }
        isPlaying = false
        loadedEntry = nil
        mapping = nil
        chunks = []
        chunkStarts = []
        reachedEnd = false
        duration = 0
        effectivePosition = 0
        sourcePosition = 0
        engine.load(program: [], startAt: 0)
    }

    private func configure(
        entry: ProgramEntry,
        chunks newChunks: [ResolvedItem],
        atEffectiveTime: Double
    ) {
        if isPlaying {
            engine.pause()
        }
        isPlaying = false
        loadedEntry = entry
        mapping = entry.sourceMapping
        chunks = newChunks
        buildChunkStarts()
        duration = max(entry.effectiveDuration, 0)
        reachedEnd = false
        effectivePosition = 0
        sourcePosition = sourceTime(forEffective: 0)

        guard !chunks.isEmpty, duration > 0 else {
            engine.load(program: [], startAt: 0)
            return
        }

        engine.load(program: chunks, startAt: 0)
        let target = sanitizedEffective(atEffectiveTime)
        if target <= 0 {
            effectivePosition = 0
            sourcePosition = sourceTime(forEffective: 0)
            reachedEnd = false
        } else if target >= duration - Self.endEpsilon {
            effectivePosition = duration
            sourcePosition = sourceTime(forEffective: duration)
            reachedEnd = true
        } else {
            positionPaused(at: target)
        }
    }

    // MARK: - Transport

    func togglePlay() {
        guard loadedEntry != nil, duration > 0, !chunks.isEmpty else {
            isPlaying = false
            return
        }
        if isPlaying {
            pause()
            return
        }
        if reachedEnd || effectivePosition >= duration - Self.endEpsilon {
            seek(effectiveTime: 0)
        }
        engine.play()
        isPlaying = true
    }

    func pause() {
        if isPlaying {
            syncPositionFromEngine()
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
        guard loadedEntry != nil, !chunks.isEmpty, duration > 0 else {
            effectivePosition = 0
            sourcePosition = sourceTime(forEffective: 0)
            return
        }
        let wasPlaying = isPlaying
        let target = sanitizedEffective(effectiveTime)
        if target >= duration - Self.endEpsilon {
            if wasPlaying {
                engine.pause()
            }
            isPlaying = false
            reachedEnd = true
            effectivePosition = duration
            sourcePosition = sourceTime(forEffective: duration)
            return
        }
        reachedEnd = false
        effectivePosition = target
        sourcePosition = sourceTime(forEffective: target)
        guard let location = chunkLocation(forEffective: target) else { return }
        engine.startAt(itemIndex: location.index, positionSeconds: location.offset)
        if wasPlaying {
            engine.play()
            isPlaying = true
        } else {
            isPlaying = false
        }
    }

    /// Source-Time scrub helper: snaps inside a Hard Cut to the nearest
    /// playable edge, then seeks by Effective Time.
    @discardableResult
    func seek(toSourceTime sourceTime: Double) -> Double {
        guard let mapping else { return 0 }
        let safe = sourceTime.isFinite ? sourceTime : 0
        let snapped = mapping.nearestPlayableSourceTime(to: safe) ?? 0
        let effective = mapping.effectiveTime(forSourceTime: snapped) ?? 0
        seek(effectiveTime: effective)
        return sourcePosition
    }

    func tickPosition() {
        guard loadedEntry != nil else { return }
        if reachedEnd && !isPlaying { return }
        syncPositionFromEngine()
    }

    // MARK: - Position mapping

    private func buildChunkStarts() {
        var starts: [Double] = []
        var cursor = 0.0
        for chunk in chunks {
            starts.append(cursor)
            cursor += max(chunk.durationSeconds, 0)
        }
        chunkStarts = starts
    }

    private var chunkTotalDuration: Double {
        guard let last = chunks.last, let lastStart = chunkStarts.last else { return 0 }
        return lastStart + max(last.durationSeconds, 0)
    }

    private func sanitizedEffective(_ value: Double) -> Double {
        if value.isNaN { return 0 }
        if !value.isFinite { return value > 0 ? duration : 0 }
        return min(max(value, 0), duration)
    }

    private func sourceTime(forEffective effective: Double) -> Double {
        guard let mapping else { return 0 }
        let safe = effective.isFinite ? min(max(effective, 0), duration) : 0
        if let source = mapping.sourceTime(forEffectiveTime: safe) {
            return source
        }
        if let nearest = mapping.nearestPlayableSourceTime(to: safe) {
            return nearest
        }
        return 0
    }

    private func chunkLocation(forEffective effective: Double) -> (index: Int, offset: Double)? {
        guard !chunks.isEmpty else { return nil }
        let target = min(max(effective, 0), chunkTotalDuration)
        var index = 0
        for candidate in chunks.indices {
            if chunkStarts[candidate] <= target + 1e-12 {
                index = candidate
            } else {
                break
            }
        }
        let offset = min(
            max(target - chunkStarts[index], 0),
            max(chunks[index].durationSeconds, 0)
        )
        return (index, offset)
    }

    private func positionPaused(at effective: Double) {
        effectivePosition = effective
        sourcePosition = sourceTime(forEffective: effective)
        reachedEnd = false
        guard let location = chunkLocation(forEffective: effective) else { return }
        engine.startAt(itemIndex: location.index, positionSeconds: location.offset)
        isPlaying = false
    }

    private func syncPositionFromEngine() {
        guard !chunks.isEmpty, duration > 0 else { return }
        let index = engine.currentItemIndex
        if index < 0 {
            effectivePosition = 0
            sourcePosition = sourceTime(forEffective: 0)
            return
        }
        if index >= chunks.count {
            finishAtEnd()
            return
        }
        let chunk = chunks[index]
        let local = min(max(engine.currentPositionSeconds, 0), max(chunk.durationSeconds, 0))
        if index == chunks.count - 1 && local >= max(chunk.durationSeconds, 0) - Self.endEpsilon {
            finishAtEnd()
            return
        }
        let effective = min(max(chunkStarts[index] + local, 0), duration)
        if effective >= duration - Self.endEpsilon {
            finishAtEnd()
            return
        }
        effectivePosition = effective
        sourcePosition = sourceTime(forEffective: effective)
    }

    private func finishAtEnd() {
        if isPlaying {
            engine.pause()
        }
        isPlaying = false
        reachedEnd = true
        effectivePosition = duration
        sourcePosition = sourceTime(forEffective: duration)
    }
}
