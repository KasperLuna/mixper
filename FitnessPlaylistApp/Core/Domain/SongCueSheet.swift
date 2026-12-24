import Foundation

enum CueTag: String, Codable, CaseIterable, Equatable {
    case none
    case low
    case steady
    case build
    case drop
    case `break`

    var label: String {
        switch self {
        case .none: return ""
        case .low: return "Low"
        case .steady: return "Steady"
        case .build: return "Build"
        case .drop: return "Drop"
        case .break: return "Break"
        }
    }

    var menuTitle: String {
        self == .none ? "Note only" : label
    }
}

struct SongDetail: Equatable {
    var playlistItemID: UUID
    var titleOverride: String?
    var subtitle: String
    var brief: String
}

struct SongSection: Identifiable, Equatable {
    let id: UUID
    var playlistItemID: UUID
    var startSeconds: Double
    var endSeconds: Double?
    var tag: CueTag
    var note: String
}

enum SongCueError: Error, Equatable {
    case invalidRange
}

enum SongCueSheet {
    /// Clamps stored/incoming cues to the track duration, drops empty or
    /// reversed ranges, and returns them sorted by start then identity.
    static func normalized(_ sections: [SongSection], trackDuration: Double) -> [SongSection] {
        guard trackDuration > 0 else { return [] }
        return sections
            .compactMap { sanitized($0, trackDuration: trackDuration) }
            .sorted(by: order)
    }

    /// Adds `candidate` without letting a range overlap existing ranges:
    /// overlapping existing ranges are trimmed or split (the left piece keeps
    /// the existing identity, the right piece gets a new one). Point cues are
    /// never modified by a range insertion.
    static func inserting(
        _ candidate: SongSection,
        into existing: [SongSection],
        trackDuration: Double
    ) throws -> [SongSection] {
        guard trackDuration > 0 else { throw SongCueError.invalidRange }
        let base = normalized(existing, trackDuration: trackDuration)
        let safeCandidate = try sanitizedCandidate(candidate, trackDuration: trackDuration)

        guard let candidateEnd = safeCandidate.endSeconds else {
            return (base + [safeCandidate]).sorted(by: order)
        }
        let candidateStart = safeCandidate.startSeconds

        var result: [SongSection] = []
        for section in base {
            guard let end = section.endSeconds else {
                result.append(section)
                continue
            }
            let start = section.startSeconds
            guard start < candidateEnd, end > candidateStart else {
                result.append(section)
                continue
            }
            if start < candidateStart {
                var left = section
                left.endSeconds = candidateStart
                result.append(left)
            }
            if end > candidateEnd {
                result.append(
                    SongSection(
                        id: UUID(),
                        playlistItemID: section.playlistItemID,
                        startSeconds: candidateEnd,
                        endSeconds: end,
                        tag: section.tag,
                        note: section.note
                    )
                )
            }
        }
        result.append(safeCandidate)
        return result.sorted(by: order)
    }

    private static func sanitized(_ section: SongSection, trackDuration: Double) -> SongSection? {
        let start = min(max(section.startSeconds, 0), trackDuration)
        guard let rawEnd = section.endSeconds else {
            var point = section
            point.startSeconds = start
            return point
        }
        let end = min(max(rawEnd, 0), trackDuration)
        guard end > start else { return nil }
        var range = section
        range.startSeconds = start
        range.endSeconds = end
        return range
    }

    private static func sanitizedCandidate(
        _ candidate: SongSection,
        trackDuration: Double
    ) throws -> SongSection {
        guard let safe = sanitized(candidate, trackDuration: trackDuration) else {
            throw SongCueError.invalidRange
        }
        return safe
    }

    private static func order(_ lhs: SongSection, _ rhs: SongSection) -> Bool {
        if lhs.startSeconds != rhs.startSeconds {
            return lhs.startSeconds < rhs.startSeconds
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
