import Foundation

struct LiveCue: Identifiable, Equatable {
    let id: UUID
    var startSeconds: Double
    var endSeconds: Double?
    var tag: CueTag
    var note: String
    var label: String

    /// Task 8 eligible-cut rule shared by active-cue lookup and the Live
    /// whole-class list: a range cue is eligible when it overlaps the audible
    /// window; a point cue must start inside the audible window.
    func isEligible(for entry: LiveEntry) -> Bool {
        if let end = endSeconds {
            return end > entry.audibleStartSeconds && startSeconds < entry.audibleEndSeconds
        }
        return startSeconds >= entry.audibleStartSeconds
            && startSeconds < entry.audibleEndSeconds
    }
}

struct LiveEntry: Identifiable, Equatable {
    var id: Int { resolvedIndex }
    let resolvedIndex: Int
    let sourceItemID: UUID?
    let trackID: UUID?
    let title: String
    let subtitle: String
    let brief: String
    let isSilence: Bool
    let segmentID: UUID?
    let segmentName: String?
    let durationSeconds: Double
    let inFrame: Int64
    let outFrame: Int64
    let sampleRate: Double
    let cues: [LiveCue]
    var audibleStartSeconds: Double
    var audibleEndSeconds: Double
}

struct LiveTraversal: Equatable {
    var entries: [LiveEntry]

    static let empty = LiveTraversal(entries: [])

    static func make(
        program: [ResolvedItem],
        tracks: [UUID: Track],
        details: [UUID: SongDetail],
        sections: [UUID: [SongSection]],
        segmentNames: [UUID: String]
    ) -> LiveTraversal {
        let entries = program.enumerated().map { index, item in
            makeEntry(
                index: index,
                item: item,
                tracks: tracks,
                details: details,
                sections: sections,
                segmentNames: segmentNames
            )
        }
        return LiveTraversal(entries: entries)
    }

    func entry(at index: Int) -> LiveEntry? {
        guard entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    func sourceSeconds(entryIndex: Int, localPositionSeconds: Double) -> Double {
        guard let entry = entry(at: entryIndex), entry.sampleRate > 0 else { return 0 }
        let offset = Double(entry.inFrame) / entry.sampleRate
        let local = min(max(localPositionSeconds, 0), entry.durationSeconds)
        return offset + local
    }

    func activeCue(entryIndex: Int, sourceSeconds: Double) -> LiveCue? {
        guard let entry = entry(at: entryIndex) else { return nil }
        let cues = entry.cues.sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds {
                return lhs.startSeconds < rhs.startSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let eligible = cues.filter { $0.isEligible(for: entry) }
        guard let candidate = eligible.last(where: { $0.startSeconds <= sourceSeconds }) else {
            return nil
        }
        if let end = candidate.endSeconds {
            return sourceSeconds < end ? candidate : nil
        }
        return candidate
    }

    func nextCue(entryIndex: Int, sourceSeconds: Double) -> LiveCue? {
        guard let entry = entry(at: entryIndex) else { return nil }
        return entry.cues.first { cue in
            cue.startSeconds > sourceSeconds
                && cue.startSeconds >= entry.audibleStartSeconds
                && cue.startSeconds < entry.audibleEndSeconds
        }
    }

    func nextPlayableEntry(after index: Int) -> LiveEntry? {
        entries.first { $0.resolvedIndex > index && !$0.isSilence }
    }

    private static func makeEntry(
        index: Int,
        item: ResolvedItem,
        tracks: [UUID: Track],
        details: [UUID: SongDetail],
        sections: [UUID: [SongSection]],
        segmentNames: [UUID: String]
    ) -> LiveEntry {
        let segmentName = item.segmentID.flatMap { segmentNames[$0] }
        if item.isSilence {
            return LiveEntry(
                resolvedIndex: index,
                sourceItemID: item.sourceItemID,
                trackID: nil,
                title: "Silence",
                subtitle: segmentName ?? "",
                brief: "",
                isSilence: true,
                segmentID: item.segmentID,
                segmentName: segmentName,
                durationSeconds: item.durationSeconds,
                inFrame: item.inFrame,
                outFrame: item.outFrame,
                sampleRate: 0,
                cues: [],
                audibleStartSeconds: 0,
                audibleEndSeconds: item.durationSeconds
            )
        }

        let detail = details[item.sourceItemID]
        let track = item.trackID.flatMap { tracks[$0] }

        let title: String
        if let override = trimmedNonEmpty(detail?.titleOverride) {
            title = override
        } else if let trackTitle = trimmedNonEmpty(track?.title) {
            title = trackTitle
        } else if track == nil {
            title = "Track"
        } else {
            title = "Untitled"
        }

        let subtitle: String
        if let detailSubtitle = trimmedNonEmpty(detail?.subtitle) {
            subtitle = detailSubtitle
        } else {
            subtitle = track?.artist ?? ""
        }

        let cues = (sections[item.sourceItemID] ?? [])
            .map { section in
                LiveCue(
                    id: section.id,
                    startSeconds: section.startSeconds,
                    endSeconds: section.endSeconds,
                    tag: section.tag,
                    note: section.note,
                    label: cueLabel(note: section.note, tag: section.tag)
                )
            }
            .sorted { lhs, rhs in
                if lhs.startSeconds != rhs.startSeconds {
                    return lhs.startSeconds < rhs.startSeconds
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let sampleRate = track?.sampleRate ?? 0
        let audibleStart = sampleRate > 0 ? Double(item.inFrame) / sampleRate : 0
        let audibleEnd: Double
        if sampleRate > 0, item.outFrame > item.inFrame {
            audibleEnd = Double(item.outFrame) / sampleRate
        } else {
            audibleEnd = audibleStart + item.durationSeconds
        }

        return LiveEntry(
            resolvedIndex: index,
            sourceItemID: item.sourceItemID,
            trackID: item.trackID,
            title: title,
            subtitle: subtitle,
            brief: detail?.brief ?? "",
            isSilence: false,
            segmentID: item.segmentID,
            segmentName: segmentName,
            durationSeconds: item.durationSeconds,
            inFrame: item.inFrame,
            outFrame: item.outFrame,
            sampleRate: sampleRate,
            cues: cues,
            audibleStartSeconds: audibleStart,
            audibleEndSeconds: audibleEnd
        )
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func cueLabel(note: String, tag: CueTag) -> String {
        for line in note.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return tag.label.isEmpty ? "Cue" : tag.label
    }
}
