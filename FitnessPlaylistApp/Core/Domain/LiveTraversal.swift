import Foundation

struct LiveCue: Identifiable, Equatable {
    let id: UUID
    let sourceStart: Double
    let sourceEnd: Double?
    let startEffectiveSeconds: Double
    let effectiveRanges: [Range<Double>]
    let text: String
    let tag: AnnotationTag?

    var isPoint: Bool { sourceEnd == nil }
}

struct LiveEntry: Identifiable, Equatable {
    let id: UUID
    let entry: PlaylistEntry
    let track: Track?
    let title: String
    let subtitle: String
    let brief: String
    let role: PlaylistEntryRole
    let effectiveDuration: Double
    let cues: [LiveCue]
    let sourceCues: [PlaylistCue]
    let segments: [TrackSegment]
    let edits: [PlaylistEdit]
    let sourceMapping: TimeMapping
    let programItemIndices: [Int]
    let isTombstone: Bool
    let isSkipped: Bool
    let autoGainDB: Double?
}

/// Effective-time presentation and navigation over a `PlaybackProgram`.
///
/// Chunks keep their logical `PlaylistEntry` ID in `sourceItemID`; this
/// traversal maps engine chunk indices back to logical entries, converts cues
/// to Effective Time, and defers class-clock math to `PlaylistTiming`.
struct LiveTraversal: Equatable {
    let entries: [LiveEntry]
    let items: [ResolvedItem]
    let programDuration: Double
    private let chunkEntryIndices: [Int]
    private let resolvedJoins: [UUID: Join]

    static let empty = LiveTraversal(
        entries: [],
        items: [],
        programDuration: 0,
        chunkEntryIndices: [],
        resolvedJoins: [:]
    )

    var unavailableCount: Int {
        entries.filter(\.isTombstone).count
    }

    var playableEntries: [LiveEntry] {
        entries.filter { !$0.isTombstone && !$0.programItemIndices.isEmpty }
    }

    static func make(
        program: PlaybackProgram,
        playlistEntries: [PlaylistEntry] = [],
        tracks: [UUID: Track] = [:],
        cues: [PlaylistCue] = [],
        segmentsByTrack: [UUID: [TrackSegment]] = [:],
        edits: [PlaylistEdit] = [],
        analyses: [UUID: AudioAnalysis] = [:],
        autoNormalize: Bool = true,
        skipUnavailable: Bool = false
    ) -> LiveTraversal {
        let programEntries = Dictionary(
            uniqueKeysWithValues: program.entries.map { ($0.id, $0) }
        )
        let orderedEntries: [PlaylistEntry]
        if playlistEntries.isEmpty {
            orderedEntries = program.entries.map(\.entry)
        } else {
            orderedEntries = playlistEntries.sorted { lhs, rhs in
                if lhs.position != rhs.position { return lhs.position < rhs.position }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }

        let entries = orderedEntries.map { entry -> LiveEntry in
            let programEntry = programEntries[entry.id]
            let track = programEntry?.track ?? tracks[entry.trackID]
            let trackDuration = track.map(Self.duration(of:)) ?? 0
            let entryEdits = edits.filter { $0.entryID == entry.id }
            let mapping = programEntry?.sourceMapping
                ?? PlaylistTiming.mapping(trackDuration: trackDuration, edits: entryEdits)
            let effectiveDuration = programEntry?.effectiveDuration
                ?? PlaylistTiming.effectiveDuration(
                    trackDuration: trackDuration,
                    edits: entryEdits
                )
            let isTombstone = programEntry == nil || track?.status != .present
            let entryCues: [LiveCue]
            if let programEntry {
                entryCues = liveCues(from: programEntry.cues, mapping: mapping)
            } else {
                entryCues = liveCues(
                    from: cues,
                    entryID: entry.id,
                    trackDuration: trackDuration,
                    mapping: mapping
                )
            }
            let entrySegments = programEntry?.segments
                ?? segmentsByTrack[entry.trackID]
                ?? []
            let autoGainDB: Double? = autoNormalize
                ? analyses[entry.trackID]?.appliedGainDB
                : nil
            let providedCues = cues.filter { $0.entryID == entry.id }
            let entrySourceCues: [PlaylistCue]
            if !providedCues.isEmpty {
                entrySourceCues = providedCues
            } else if let programEntry {
                entrySourceCues = programEntry.cues.map { cue in
                    PlaylistCue(
                        id: cue.id,
                        playlistID: entry.playlistID,
                        entryID: entry.id,
                        startSeconds: cue.sourceStart,
                        endSeconds: cue.sourceEnd,
                        text: cue.text,
                        tag: cue.tag
                    )
                }
            } else {
                entrySourceCues = []
            }
            return LiveEntry(
                id: entry.id,
                entry: entry,
                track: track,
                title: title(for: entry, track: track),
                subtitle: entry.subtitle,
                brief: entry.brief,
                role: entry.role,
                effectiveDuration: max(effectiveDuration, 0),
                cues: entryCues,
                sourceCues: entrySourceCues,
                segments: entrySegments,
                edits: entryEdits,
                sourceMapping: mapping,
                programItemIndices: programEntry?.programItemIndices ?? [],
                isTombstone: isTombstone,
                isSkipped: isTombstone && (skipUnavailable || programEntry == nil),
                autoGainDB: autoGainDB
            )
        }

        var chunkEntryIndices = Array(repeating: -1, count: program.items.count)
        for (liveIndex, liveEntry) in entries.enumerated() {
            for chunkIndex in liveEntry.programItemIndices
            where program.items.indices.contains(chunkIndex) {
                chunkEntryIndices[chunkIndex] = liveIndex
            }
        }
        // Fallback for chunks whose program entry was skipped from the map.
        for (chunkIndex, item) in program.items.enumerated()
        where chunkEntryIndices[chunkIndex] < 0 {
            if let liveIndex = entries.firstIndex(where: { $0.id == item.sourceItemID }) {
                chunkEntryIndices[chunkIndex] = liveIndex
            }
        }

        return LiveTraversal(
            entries: entries,
            items: program.items,
            programDuration: programRangeDuration(program.items),
            chunkEntryIndices: chunkEntryIndices,
            resolvedJoins: Dictionary(
                uniqueKeysWithValues: program.entries.map { ($0.id, $0.join) }
            )
        )
    }

    // MARK: - Entry lookup

    func entry(forEntryID id: UUID) -> LiveEntry? {
        entries.first { $0.id == id }
    }

    func entry(forChunkIndex chunkIndex: Int) -> LiveEntry? {
        guard chunkEntryIndices.indices.contains(chunkIndex) else { return nil }
        let index = chunkEntryIndices[chunkIndex]
        guard entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    func firstSequenceEntryID() -> UUID? {
        let playable = playableEntries
        return playable.first(where: { $0.role == .walkIn })?.id
            ?? playable.first(where: { $0.role == .main })?.id
            ?? playable.first?.id
    }

    func nextPlayableEntry(after entryID: UUID) -> LiveEntry? {
        guard let index = entries.firstIndex(where: { $0.id == entryID }) else { return nil }
        return entries[(index + 1)...].first {
            !$0.isTombstone && !$0.programItemIndices.isEmpty
        }
    }

    // MARK: - Chunk / effective mapping

    func effectivePosition(
        forChunkIndex chunkIndex: Int,
        localPositionSeconds: Double
    ) -> (entry: LiveEntry, effectivePosition: Double)? {
        guard let entry = entry(forChunkIndex: chunkIndex) else { return nil }
        guard let itemIndex = entry.programItemIndices.firstIndex(of: chunkIndex) else {
            return nil
        }
        var cursor = 0.0
        for index in entry.programItemIndices.prefix(itemIndex) where items.indices.contains(index) {
            cursor += max(items[index].durationSeconds, 0)
        }
        let duration = items.indices.contains(chunkIndex)
            ? max(items[chunkIndex].durationSeconds, 0)
            : 0
        let local = min(max(localPositionSeconds, 0), duration)
        return (entry, cursor + local)
    }

    func chunkLocation(
        entryID: UUID,
        effectivePosition: Double
    ) -> (chunkIndex: Int, localPosition: Double)? {
        guard let entry = entry(forEntryID: entryID) else { return nil }
        let chunks = entry.programItemIndices.filter { items.indices.contains($0) }
        guard !chunks.isEmpty else { return nil }
        var remaining = max(effectivePosition, 0)
        for (offset, chunkIndex) in chunks.enumerated() {
            let duration = max(items[chunkIndex].durationSeconds, 0)
            if remaining < duration || offset == chunks.count - 1 {
                return (chunkIndex, min(remaining, duration))
            }
            remaining -= duration
        }
        return nil
    }

    func position(forChunkIndex chunkIndex: Int, localPositionSeconds: Double) -> Double {
        guard items.indices.contains(chunkIndex) else { return 0 }
        var elapsed = 0.0
        for index in 0..<chunkIndex {
            elapsed += max(items[index].durationSeconds, 0)
            elapsed -= Self.outgoingOverlap(items: items, at: index)
        }
        let duration = max(items[chunkIndex].durationSeconds, 0)
        let local = min(max(localPositionSeconds, 0), duration)
        return max(elapsed + local, 0)
    }

    func sourceSeconds(entryID: UUID, effectivePosition: Double) -> Double {
        guard let entry = entry(forEntryID: entryID) else { return 0 }
        let clamped = min(max(effectivePosition, 0), entry.effectiveDuration)
        return entry.sourceMapping.sourceTime(forEffectiveTime: clamped) ?? 0
    }

    // MARK: - Cues

    func activeCue(entryID: UUID, effectivePosition: Double) -> LiveCue? {
        guard let entry = entry(forEntryID: entryID) else { return nil }
        let position = max(effectivePosition, 0)
        guard let latest = entry.cues.last(where: { $0.startEffectiveSeconds <= position }) else {
            return nil
        }
        if latest.isPoint { return latest }
        return latest.effectiveRanges.contains { $0.contains(position) } ? latest : nil
    }

    func nextCue(entryID: UUID, effectivePosition: Double) -> LiveCue? {
        guard let entry = entry(forEntryID: entryID) else { return nil }
        let position = max(effectivePosition, 0)
        return entry.cues.first { $0.startEffectiveSeconds > position }
    }

    // MARK: - Class clock

    func classRemaining(entryID: UUID, effectivePosition: Double) -> Double {
        var effectiveDurations: [UUID: Double] = [:]
        var chunkBoundaries: [UUID: PlaylistChunkBoundaries] = [:]
        for entry in entries {
            let chunks = entry.programItemIndices.filter { items.indices.contains($0) }
            if !entry.isTombstone, let first = chunks.first, let last = chunks.last {
                effectiveDurations[entry.id] = chunks.reduce(0.0) { total, index in
                    total + max(items[index].durationSeconds, 0)
                }
                chunkBoundaries[entry.id] = PlaylistChunkBoundaries(
                    firstChunkDuration: max(items[first].durationSeconds, 0),
                    lastChunkDuration: max(items[last].durationSeconds, 0)
                )
            } else {
                effectiveDurations[entry.id] = entry.isTombstone ? 0 : entry.effectiveDuration
            }
        }
        return PlaylistTiming.classClock(
            entries: entries.map(\.entry),
            effectiveDurations: effectiveDurations,
            currentEntryID: entryID,
            effectivePosition: effectivePosition,
            chunkBoundaries: chunkBoundaries,
            resolvedJoins: resolvedJoins
        ).remaining
    }

    // MARK: - Cue projection

    private static func liveCues(
        from programCues: [ProgramCue],
        mapping: TimeMapping
    ) -> [LiveCue] {
        programCues.compactMap { cue in
            guard !cue.isInCut else { return nil }
            if cue.sourceEnd != nil {
                let ranges = effectiveRanges(
                    for: cue.audibleRanges,
                    mapping: mapping
                )
                guard let first = ranges.first, let last = ranges.last else { return nil }
                return LiveCue(
                    id: cue.id,
                    sourceStart: cue.sourceStart,
                    sourceEnd: cue.sourceEnd,
                    startEffectiveSeconds: first.lowerBound,
                    effectiveRanges: ranges,
                    text: cue.text,
                    tag: cue.tag
                )
            }
            guard let effective = mapping.effectiveTime(forSourceTime: cue.sourceStart) else {
                return nil
            }
            return LiveCue(
                id: cue.id,
                sourceStart: cue.sourceStart,
                sourceEnd: nil,
                startEffectiveSeconds: effective,
                effectiveRanges: [],
                text: cue.text,
                tag: cue.tag
            )
        }
        .sorted { lhs, rhs in
            if lhs.startEffectiveSeconds != rhs.startEffectiveSeconds {
                return lhs.startEffectiveSeconds < rhs.startEffectiveSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func liveCues(
        from cues: [PlaylistCue],
        entryID: UUID,
        trackDuration: Double,
        mapping: TimeMapping
    ) -> [LiveCue] {
        let normalized = AnnotationRules.normalizedCues(
            cues.filter { $0.entryID == entryID },
            entryDuration: trackDuration
        )
        return normalized.compactMap { cue in
            if let end = cue.endSeconds {
                let audible = mapping.audibleRanges.compactMap { range -> Range<Double>? in
                    let lower = max(cue.startSeconds, range.lowerBound)
                    let upper = min(end, range.upperBound)
                    return upper > lower ? lower..<upper : nil
                }
                let ranges = effectiveRanges(for: audible, mapping: mapping)
                guard let first = ranges.first, let last = ranges.last else { return nil }
                return LiveCue(
                    id: cue.id,
                    sourceStart: cue.startSeconds,
                    sourceEnd: end,
                    startEffectiveSeconds: first.lowerBound,
                    effectiveRanges: ranges,
                    text: cue.text,
                    tag: cue.tag
                )
            }
            guard let effective = mapping.effectiveTime(forSourceTime: cue.startSeconds) else {
                return nil
            }
            return LiveCue(
                id: cue.id,
                sourceStart: cue.startSeconds,
                sourceEnd: nil,
                startEffectiveSeconds: effective,
                effectiveRanges: [],
                text: cue.text,
                tag: cue.tag
            )
        }
        .sorted { lhs, rhs in
            if lhs.startEffectiveSeconds != rhs.startEffectiveSeconds {
                return lhs.startEffectiveSeconds < rhs.startEffectiveSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func effectiveRanges(
        for sourceRanges: [Range<Double>],
        mapping: TimeMapping
    ) -> [Range<Double>] {
        guard !sourceRanges.isEmpty else { return [] }
        var result: [Range<Double>] = []
        var cumulative = 0.0
        for audible in mapping.audibleRanges {
            let length = audible.upperBound - audible.lowerBound
            for source in sourceRanges {
                let lower = max(source.lowerBound, audible.lowerBound)
                let upper = min(source.upperBound, audible.upperBound)
                if upper > lower {
                    let effectiveLower = cumulative + (lower - audible.lowerBound)
                    let effectiveUpper = cumulative + (upper - audible.lowerBound)
                    result.append(effectiveLower..<effectiveUpper)
                }
            }
            cumulative += length
        }
        return result.sorted { $0.lowerBound < $1.lowerBound }
    }

    // MARK: - Helpers

    private static func title(for entry: PlaylistEntry, track: Track?) -> String {
        if let override = trimmedNonEmpty(entry.titleOverride) {
            return override
        }
        if let trackTitle = trimmedNonEmpty(track?.title) {
            return trackTitle
        }
        return track == nil ? "Unavailable Track" : "Untitled Track"
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func duration(of track: Track) -> Double {
        guard track.sampleRate.isFinite, track.sampleRate > 0 else { return 0 }
        let seconds = Double(max(track.durationFrames, 0)) / track.sampleRate
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    private static func outgoingOverlap(items: [ResolvedItem], at index: Int) -> Double {
        guard index >= 0, index + 1 < items.count else { return 0 }
        let outgoing = items[index]
        let incoming = items[index + 1]
        guard !outgoing.isSilence, !incoming.isSilence,
              outgoing.segmentID == nil, incoming.segmentID == nil,
              outgoing.url != nil, incoming.url != nil,
              outgoing.transitionOutSeconds > 0 else { return 0 }
        let transition = outgoing.transitionOutSeconds
        guard transition.isFinite else { return 0 }
        return min(
            max(transition, 0),
            max(outgoing.durationSeconds, 0),
            max(incoming.durationSeconds, 0)
        )
    }

    private static func programRangeDuration(_ items: [ResolvedItem]) -> Double {
        guard !items.isEmpty else { return 0 }
        var total = 0.0
        for index in items.indices {
            total += max(items[index].durationSeconds, 0)
            if index + 1 < items.count {
                total -= outgoingOverlap(items: items, at: index)
            }
        }
        return max(total, 0)
    }
}
