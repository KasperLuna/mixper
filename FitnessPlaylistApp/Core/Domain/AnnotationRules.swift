import Foundation

enum AnnotationRuleError: Error, Equatable {
    case invalidRange
}

enum AnnotationRules {
    static let minLevelGainDB = -12.0
    static let maxLevelGainDB = 12.0

    // MARK: - Cues

    /// Clamps cues to the entry duration, drops empty or reversed ranges, and
    /// sorts by start then identity. Point cues can sit anywhere in the entry.
    static func normalizedCues(_ cues: [PlaylistCue], entryDuration: Double) -> [PlaylistCue] {
        guard entryDuration > 0 else { return [] }
        return cues.compactMap { cue in
            let start = min(max(cue.startSeconds, 0), entryDuration)
            guard let rawEnd = cue.endSeconds else {
                var point = cue
                point.startSeconds = start
                return point
            }
            let end = min(max(rawEnd, 0), entryDuration)
            guard end > start else { return nil }
            var range = cue
            range.startSeconds = start
            range.endSeconds = end
            return range
        }
        .sorted(by: cueOrder)
    }

    /// Adds `candidate` without letting range cues overlap existing ranges:
    /// overlapping existing ranges are trimmed or split (the left piece keeps
    /// its identity, the right piece gets a new one). Point cues are never
    /// modified by a cue insertion.
    static func insertingCue(
        _ candidate: PlaylistCue,
        into existing: [PlaylistCue],
        entryDuration: Double
    ) throws -> [PlaylistCue] {
        guard entryDuration > 0 else { throw AnnotationRuleError.invalidRange }
        let base = normalizedCues(existing, entryDuration: entryDuration)
        guard let safeCandidate = normalizedCues([candidate], entryDuration: entryDuration).first else {
            throw AnnotationRuleError.invalidRange
        }
        guard let candidateEnd = safeCandidate.endSeconds else {
            return (base + [safeCandidate]).sorted(by: cueOrder)
        }
        let candidateStart = safeCandidate.startSeconds

        var result: [PlaylistCue] = []
        for cue in base {
            guard let end = cue.endSeconds else {
                result.append(cue)
                continue
            }
            let start = cue.startSeconds
            guard start < candidateEnd, end > candidateStart else {
                result.append(cue)
                continue
            }
            if start < candidateStart {
                var left = cue
                left.endSeconds = candidateStart
                result.append(left)
            }
            if end > candidateEnd {
                result.append(
                    PlaylistCue(
                        id: UUID(),
                        playlistID: cue.playlistID,
                        entryID: cue.entryID,
                        startSeconds: candidateEnd,
                        endSeconds: end,
                        text: cue.text,
                        tag: cue.tag
                    )
                )
            }
        }
        result.append(safeCandidate)
        return result.sorted(by: cueOrder)
    }

    // MARK: - Segments

    static func normalizedSegments(_ segments: [TrackSegment], trackDuration: Double) -> [TrackSegment] {
        guard trackDuration > 0 else { return [] }
        return segments.compactMap { segment in
            let start = min(max(segment.startSeconds, 0), trackDuration)
            let end = min(max(segment.endSeconds, 0), trackDuration)
            guard end > start else { return nil }
            var normalized = segment
            normalized.startSeconds = start
            normalized.endSeconds = end
            return normalized
        }
        .sorted(by: segmentOrder)
    }

    static func insertingSegment(
        _ candidate: TrackSegment,
        into existing: [TrackSegment],
        trackDuration: Double
    ) throws -> [TrackSegment] {
        guard trackDuration > 0 else { throw AnnotationRuleError.invalidRange }
        let base = normalizedSegments(existing, trackDuration: trackDuration)
        guard let safeCandidate = normalizedSegments([candidate], trackDuration: trackDuration).first else {
            throw AnnotationRuleError.invalidRange
        }
        let candidateStart = safeCandidate.startSeconds
        let candidateEnd = safeCandidate.endSeconds

        var result: [TrackSegment] = []
        for segment in base {
            let start = segment.startSeconds
            let end = segment.endSeconds
            guard start < candidateEnd, end > candidateStart else {
                result.append(segment)
                continue
            }
            if start < candidateStart {
                var left = segment
                left.endSeconds = candidateStart
                result.append(left)
            }
            if end > candidateEnd {
                result.append(
                    TrackSegment(
                        id: UUID(),
                        trackID: segment.trackID,
                        startSeconds: candidateEnd,
                        endSeconds: end,
                        name: segment.name,
                        tag: segment.tag
                    )
                )
            }
        }
        result.append(safeCandidate)
        return result.sorted(by: segmentOrder)
    }

    // MARK: - Edits

    /// Hard cuts require a positive end and are clamped to the entry; levels
    /// use `endSeconds == nil` for the whole entry, clamp ranged levels, and
    /// round/clamp gain to the fixed half-step scale.
    static func normalizedEdits(_ edits: [PlaylistEdit], entryDuration: Double) -> [PlaylistEdit] {
        guard entryDuration > 0 else { return [] }
        return edits.compactMap { edit in
            switch edit.kind {
            case .hardCut:
                guard let rawEnd = edit.endSeconds else { return nil }
                let start = min(max(edit.startSeconds, 0), entryDuration)
                let end = min(max(rawEnd, 0), entryDuration)
                guard end > start else { return nil }
                var normalized = edit
                normalized.startSeconds = start
                normalized.endSeconds = end
                normalized.gainDB = 0
                return normalized
            case .level:
                var normalized = edit
                normalized.gainDB = clampedLevelGain(edit.gainDB)
                if let rawEnd = edit.endSeconds {
                    let start = min(max(edit.startSeconds, 0), entryDuration)
                    let end = min(max(rawEnd, 0), entryDuration)
                    guard end > start else { return nil }
                    normalized.startSeconds = start
                    normalized.endSeconds = end
                } else {
                    normalized.startSeconds = 0
                    normalized.endSeconds = nil
                }
                return normalized
            }
        }
        .sorted(by: editOrder)
    }

    /// Inserts a hard cut, rejecting any overlap with already-cut spans. Levels
    /// are preserved untouched; touching cut edges are allowed (half-open).
    static func insertingHardCut(
        _ candidate: PlaylistEdit,
        into existing: [PlaylistEdit],
        entryDuration: Double
    ) throws -> [PlaylistEdit] {
        guard candidate.kind == .hardCut, entryDuration > 0 else {
            throw AnnotationRuleError.invalidRange
        }
        let base = normalizedEdits(existing, entryDuration: entryDuration)
        guard let safeCandidate = normalizedEdits([candidate], entryDuration: entryDuration).first,
              let candidateEnd = safeCandidate.endSeconds else {
            throw AnnotationRuleError.invalidRange
        }
        let candidateStart = safeCandidate.startSeconds
        for edit in base where edit.kind == .hardCut {
            guard let end = edit.endSeconds else { continue }
            if edit.startSeconds < candidateEnd, end > candidateStart {
                throw AnnotationRuleError.invalidRange
            }
        }
        return (base + [safeCandidate]).sorted(by: editOrder)
    }

    /// Rounds to the nearest 0.5 dB step and clamps to the fixed −12…+12 dB range.
    static func clampedLevelGain(_ gainDB: Double) -> Double {
        guard gainDB.isFinite else { return 0 }
        let rounded = (gainDB * 2).rounded() / 2
        return min(max(rounded, minLevelGainDB), maxLevelGainDB)
    }

    // MARK: - Ordering

    private static func cueOrder(_ lhs: PlaylistCue, _ rhs: PlaylistCue) -> Bool {
        if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func segmentOrder(_ lhs: TrackSegment, _ rhs: TrackSegment) -> Bool {
        if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func editOrder(_ lhs: PlaylistEdit, _ rhs: PlaylistEdit) -> Bool {
        if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
