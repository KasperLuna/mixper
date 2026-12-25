import Foundation

/// Source-time to effective-time mapping after Hard Cuts. The waveform and
/// annotations remain in Source Time; playback, Live, and class clocks use
/// Effective Time (audible spans compressed together).
struct TimeMapping: Equatable {
    let sourceDuration: Double
    let audibleRanges: [Range<Double>]
    let effectiveDuration: Double

    init(trackDuration: Double, hardCuts: [Range<Double>]) {
        let duration = trackDuration.isFinite ? max(trackDuration, 0) : 0
        sourceDuration = duration

        var ranges: [Range<Double>] = []
        var cursor = 0.0
        if duration > 0 {
            for cut in hardCuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                let start = min(max(cut.lowerBound, 0), duration)
                let end = min(max(cut.upperBound, 0), duration)
                guard end > start else { continue }
                if start > cursor {
                    ranges.append(cursor..<start)
                }
                cursor = max(cursor, end)
            }
            if cursor < duration {
                ranges.append(cursor..<duration)
            }
        }
        audibleRanges = ranges
        effectiveDuration = ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    func effectiveTime(forSourceTime sourceTime: Double) -> Double? {
        guard sourceTime >= 0, sourceTime <= sourceDuration else { return nil }
        if sourceTime == sourceDuration { return effectiveDuration }
        var cumulative = 0.0
        for range in audibleRanges {
            let length = range.upperBound - range.lowerBound
            if sourceTime >= range.lowerBound && sourceTime < range.upperBound {
                return cumulative + (sourceTime - range.lowerBound)
            }
            cumulative += length
        }
        return nil
    }

    func sourceTime(forEffectiveTime effectiveTime: Double) -> Double? {
        guard effectiveTime >= 0, effectiveTime <= effectiveDuration,
              !audibleRanges.isEmpty else { return nil }
        if effectiveTime == effectiveDuration, let last = audibleRanges.last {
            return last.upperBound
        }
        var cumulative = 0.0
        for range in audibleRanges {
            let length = range.upperBound - range.lowerBound
            if effectiveTime >= cumulative && effectiveTime < cumulative + length {
                return range.lowerBound + (effectiveTime - cumulative)
            }
            cumulative += length
        }
        return nil
    }

    func isInCut(_ sourceTime: Double) -> Bool {
        guard sourceTime >= 0, sourceTime < sourceDuration else { return false }
        return !audibleRanges.contains { sourceTime >= $0.lowerBound && sourceTime < $0.upperBound }
    }

    /// Nearest playable source edge. Ties break toward the following (larger)
    /// edge, so a time inside an interior cut snaps forward.
    func nearestPlayableSourceTime(to sourceTime: Double) -> Double? {
        guard !audibleRanges.isEmpty else { return nil }
        let clamped = min(max(sourceTime, 0), sourceDuration)
        if audibleRanges.contains(where: { clamped >= $0.lowerBound && clamped < $0.upperBound }) {
            return clamped
        }
        var best: Double?
        var bestDistance = Double.infinity
        for range in audibleRanges {
            for edge in [range.lowerBound, range.upperBound] {
                let distance = abs(edge - clamped)
                if distance < bestDistance
                    || (distance == bestDistance && (best ?? -.infinity) < edge) {
                    bestDistance = distance
                    best = edge
                }
            }
        }
        return best
    }
}

struct PlaylistClassClock: Equatable {
    let mainWallClockDuration: Double
    let remaining: Double
}

/// Audible chunk edge durations for one Playlist Entry. Crossfade overlap is
/// clamped to the outgoing entry's last audible chunk and the incoming entry's
/// first audible chunk, matching the actual PlaybackProgram items.
struct PlaylistChunkBoundaries: Equatable {
    let firstChunkDuration: Double
    let lastChunkDuration: Double
}

struct CueTimestampLabel: Equatable {
    let sourceText: String
    let effectiveText: String?
    let isInCut: Bool
    let editText: String
    let liveText: String
}

enum PlaylistTiming {
    static func mapping(trackDuration: Double, edits: [PlaylistEdit]) -> TimeMapping {
        let duration = trackDuration.isFinite ? max(trackDuration, 0) : 0
        let cuts = AnnotationRules.normalizedEdits(edits, entryDuration: duration)
            .compactMap { edit -> Range<Double>? in
                guard edit.kind == .hardCut, let end = edit.endSeconds else { return nil }
                return edit.startSeconds..<end
            }
        return TimeMapping(trackDuration: duration, hardCuts: cuts)
    }

    static func effectiveDuration(trackDuration: Double, edits: [PlaylistEdit]) -> Double {
        mapping(trackDuration: trackDuration, edits: edits).effectiveDuration
    }

    /// Single clamped crossfade-overlap source. Only Crossfade overlaps;
    /// Fade out/in and Hard Cut do not. Callers pass the outgoing/incoming
    /// audible boundary durations (last/first chunk) so Program, class clock,
    /// and durations agree when a cut or level split makes an edge chunk short.
    static func clampedJoinOverlap(
        join: Join,
        outgoingBoundaryDuration: Double,
        incomingBoundaryDuration: Double
    ) -> Double {
        guard join.mode == .crossfade else { return 0 }
        let requested = join.outSeconds.isFinite ? join.outSeconds : 0
        return min(
            max(requested, 0),
            max(outgoingBoundaryDuration, 0),
            max(incomingBoundaryDuration, 0)
        )
    }

    /// Join overlap only for Crossfade; Fade out/in and Hard Cut do not overlap.
    static func joinOverlap(
        join: Join,
        outgoingEffectiveDuration: Double,
        incomingEffectiveDuration: Double
    ) -> Double {
        clampedJoinOverlap(
            join: join,
            outgoingBoundaryDuration: outgoingEffectiveDuration,
            incomingBoundaryDuration: incomingEffectiveDuration
        )
    }

    /// Applies optional beat-snap to a Join. Crossfade length and each Fade
    /// out/in duration are quantized to whole beats of the outgoing Track's
    /// stored grid; an empty/unusable grid falls back to the original values.
    static func resolvedJoin(_ join: Join, beats: [Beat]) -> Join {
        guard join.beatSnap, !beats.isEmpty else { return join }
        var resolved = join
        func quantize(_ seconds: Double) -> Double {
            guard seconds.isFinite, seconds > 0 else { return 0 }
            return BeatGrid.quantizeCrossfade(seconds: seconds, beats: beats)
        }
        switch join.mode {
        case .hardCut:
            resolved.outSeconds = 0
            resolved.inSeconds = 0
        case .crossfade:
            let quantized = quantize(join.outSeconds)
            resolved.outSeconds = quantized
            resolved.inSeconds = quantized
        case .fadeOutIn:
            resolved.outSeconds = quantize(join.outSeconds)
            resolved.inSeconds = quantize(join.inSeconds)
        }
        return resolved
    }

    /// Scheduled wall-clock duration for the Main section: sum of effective
    /// Main durations minus Main→Main crossfade overlaps only. Walk-in and
    /// Walk-out entries and their boundary joins are excluded. When chunk
    /// boundaries/resolved joins are supplied, overlap uses the same clamped
    /// source as PlaybackProgram.
    static func mainWallClockDuration(
        entries: [PlaylistEntry],
        effectiveDurations: [UUID: Double],
        chunkBoundaries: [UUID: PlaylistChunkBoundaries] = [:],
        resolvedJoins: [UUID: Join] = [:]
    ) -> Double {
        let mains = entries
            .filter { entry in
                guard entry.role == .main else { return false }
                let duration = effectiveDurations[entry.id] ?? 0
                return duration.isFinite && duration > 0
            }
            .sorted { lhs, rhs in
                if lhs.position != rhs.position { return lhs.position < rhs.position }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        guard !mains.isEmpty else { return 0 }
        let durations = mains.map { max(effectiveDurations[$0.id] ?? 0, 0) }
        var total = durations.reduce(0, +)
        if mains.count > 1 {
            for index in 0..<(mains.count - 1) {
                let outgoing = mains[index]
                let incoming = mains[index + 1]
                total -= clampedJoinOverlap(
                    join: resolvedJoins[outgoing.id] ?? outgoing.join,
                    outgoingBoundaryDuration: chunkBoundaries[outgoing.id]?.lastChunkDuration
                        ?? durations[index],
                    incomingBoundaryDuration: chunkBoundaries[incoming.id]?.firstChunkDuration
                        ?? durations[index + 1]
                )
            }
        }
        return max(total, 0)
    }

    /// Class clock over a playable sequence. Main wall clock counts playable
    /// Main effective durations minus Main→Main crossfade overlaps. Walk-in
    /// shows the upcoming Main time; Walk-out shows zero. For a Main entry at
    /// effective position `p`, remaining is the scheduled Main wall clock from
    /// that Main's start through the last Main minus `p`, clamped at zero.
    static func classClock(
        entries: [PlaylistEntry],
        effectiveDurations: [UUID: Double],
        currentEntryID: UUID?,
        effectivePosition: Double,
        chunkBoundaries: [UUID: PlaylistChunkBoundaries] = [:],
        resolvedJoins: [UUID: Join] = [:]
    ) -> PlaylistClassClock {
        let clamp: (Double) -> Double = { value in
            guard value.isFinite else { return 0 }
            return max(value, 0)
        }
        let ordered = entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let mains = ordered.filter { entry in
            guard entry.role == .main else { return false }
            return clamp(effectiveDurations[entry.id] ?? 0) > 0
        }
        let durations = Dictionary(
            uniqueKeysWithValues: mains.map { ($0.id, clamp(effectiveDurations[$0.id] ?? 0)) }
        )
        let total = mainWallClockDuration(
            entries: mains,
            effectiveDurations: durations,
            chunkBoundaries: chunkBoundaries,
            resolvedJoins: resolvedJoins
        )

        var offsets: [UUID: Double] = [:]
        var cursor = 0.0
        for (index, main) in mains.enumerated() {
            offsets[main.id] = cursor
            guard index + 1 < mains.count else { continue }
            let duration = durations[main.id] ?? 0
            let next = mains[index + 1]
            let overlap = clampedJoinOverlap(
                join: resolvedJoins[main.id] ?? main.join,
                outgoingBoundaryDuration: chunkBoundaries[main.id]?.lastChunkDuration
                    ?? duration,
                incomingBoundaryDuration: chunkBoundaries[next.id]?.firstChunkDuration
                    ?? (durations[next.id] ?? 0)
            )
            cursor += max(duration - overlap, 0)
        }

        guard let currentEntryID,
              let current = ordered.first(where: { $0.id == currentEntryID }) else {
            return PlaylistClassClock(mainWallClockDuration: total, remaining: total)
        }

        let position = clamp(effectivePosition)
        let remaining: Double
        switch current.role {
        case .walkIn:
            remaining = total
        case .walkOut:
            remaining = 0
        case .main:
            if let start = offsets[current.id] {
                remaining = max(total - start - position, 0)
            } else if let currentIndex = ordered.firstIndex(where: { $0.id == current.id }) {
                let nextStart = ordered.enumerated().first { index, entry in
                    index > currentIndex && entry.role == .main && offsets[entry.id] != nil
                }.flatMap { offsets[$0.element.id] } ?? total
                remaining = max(total - nextStart - position, 0)
            } else {
                remaining = total
            }
        }
        return PlaylistClassClock(mainWallClockDuration: total, remaining: remaining)
    }

    static func timeText(_ seconds: Double) -> String {
        format(seconds)
    }

    static func cueLabel(_ cue: PlaylistCue, mapping: TimeMapping) -> CueTimestampLabel {
        let sourceText: String
        let effectiveText: String?
        let isInCut: Bool

        if let end = cue.endSeconds {
            sourceText = "\(format(cue.startSeconds))–\(format(end))"
            let spans = audibleEffectiveSpans(
                sourceStart: cue.startSeconds,
                sourceEnd: end,
                mapping: mapping
            )
            if spans.isEmpty {
                isInCut = true
                effectiveText = nil
            } else {
                isInCut = false
                let start = spans.first?.lowerBound ?? 0
                let end = spans.last?.upperBound ?? start
                effectiveText = "\(format(start))–\(format(end))"
            }
        } else {
            sourceText = format(cue.startSeconds)
            if let effective = mapping.effectiveTime(forSourceTime: cue.startSeconds) {
                isInCut = false
                effectiveText = format(effective)
            } else {
                isInCut = true
                effectiveText = nil
            }
        }

        let editText: String
        if isInCut {
            editText = "\(sourceText) · Inside a Hard Cut"
        } else if let effectiveText, effectiveText != sourceText {
            editText = "\(sourceText) → effective \(effectiveText)"
        } else {
            editText = sourceText
        }

        return CueTimestampLabel(
            sourceText: sourceText,
            effectiveText: effectiveText,
            isInCut: isInCut,
            editText: editText,
            liveText: effectiveText ?? "Inside a Hard Cut"
        )
    }

    // MARK: - Private

    private static func audibleEffectiveSpans(
        sourceStart: Double,
        sourceEnd: Double,
        mapping: TimeMapping
    ) -> [Range<Double>] {
        guard sourceEnd > sourceStart else { return [] }
        var spans: [Range<Double>] = []
        var cumulative = 0.0
        for range in mapping.audibleRanges {
            let length = range.upperBound - range.lowerBound
            let lower = max(sourceStart, range.lowerBound)
            let upper = min(sourceEnd, range.upperBound)
            if upper > lower {
                let effectiveLower = cumulative + (lower - range.lowerBound)
                let effectiveUpper = cumulative + (upper - range.lowerBound)
                spans.append(effectiveLower..<effectiveUpper)
            }
            cumulative += length
        }
        return spans
    }

    private static func format(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
