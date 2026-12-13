import Foundation

/// A playlist row joined with the track it points at. `PlaylistItem` stores
/// only a `trackID`; resolving needs the track's frame domain and file URL, so
/// Task 9 hands the scheduler these joined entries (one join query).
struct PlaylistEntry: Equatable {
    var item: PlaylistItem
    var track: Track
}

/// Pure program resolution for the playback engine.
///
/// `resolve` performs no I/O and writes nothing: persistence and append-only
/// `edit_event` rows are the caller's job (Task 9). The engine consumes the
/// returned `[ResolvedItem]` verbatim.
///
/// Semantics (spec "Playlist semantics" + "Cuts and transitions"):
/// - Top-level items are ordered by `position`; items referenced by any
///   segment's `childIDs` are children, not top-level.
/// - A segment is a fixed-duration container of tracks. Children are expanded in
///   `childIDs` order; each item contributes its own duration (cut span ÷ track
///   sample rate, or the whole track when cutless). The sum fills the segment;
///   any shortfall becomes one explicit `isSilence` remainder item so Live
///   countdowns stay honest. Nested segments are rejected by construction.
/// - An overrunning child is truncated **ephemerally** at the segment end: only
///   the returned `ResolvedItem` is shortened; the stored `Cut` is never
///   mutated, so extending the segment restores the audio.
/// - Segment children are butt-joined. The container's duration is
///   authoritative, and the brief's fill rule sums item durations, so an
///   overlap inside a segment would shorten real time below the declared
///   duration. Transitions therefore apply only between adjacent top-level
///   tracks (see below).
/// - `transitionOutSeconds` = stored value, or 4.0 s when nil, clamped by
///   `CutGeometry.clampTransition` to `min(outgoing duration, incoming
///   duration)` and never negative. A transition applies only between adjacent
///   non-silence top-level track items; into/out of silence, across a segment
///   boundary, and after the last item it is 0 (butt join).
/// - `gainDB` = analysis `appliedGainDB` for the track's content hash, else 0.
/// - `url` comes from `Track.storageMode`, the same resolved absolute URL the
///   importer stored (`managedCopy` inside the library, `reference` in place);
///   the scheduler does not invent a second resolver.
enum PlaylistScheduler {
    static let defaultTransitionOutSeconds: Double = 4.0
    private static let epsilon = 0.000_001

    // MARK: - Resolution

    static func resolve(
        playlist: Playlist,
        items: [PlaylistEntry],
        cuts: [UUID: Cut],
        analyses: [String: AudioAnalysis]
    ) -> [ResolvedItem] {
        let entriesByID = Dictionary(items.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        let childIDs = Set(items.flatMap { entry -> [UUID] in
            guard case let .segment(_, _, _, ids) = entry.item.kind else { return [] }
            return ids
        })
        let topLevel = items
            .filter { !childIDs.contains($0.item.id) }
            .sorted { $0.item.position < $1.item.position }

        var resolved: [ResolvedItem] = []
        for entry in topLevel {
            switch entry.item.kind {
            case .track:
                if let item = resolveTrack(
                    entry: entry,
                    cutID: cutID(of: entry.item),
                    transitionOut: transitionOut(of: entry.item),
                    cuts: cuts,
                    analyses: analyses,
                    segmentID: nil
                ) {
                    resolved.append(item)
                }
            case let .segment(id, _, durationSeconds, segmentChildIDs):
                resolved.append(contentsOf: resolveSegment(
                    id: id,
                    durationSeconds: durationSeconds,
                    childIDs: segmentChildIDs,
                    entriesByID: entriesByID,
                    cuts: cuts,
                    analyses: analyses
                ))
            }
        }

        normalizeTransitions(&resolved)
        return resolved
    }

    private static func resolveSegment(
        id: UUID,
        durationSeconds: Double,
        childIDs: [UUID],
        entriesByID: [UUID: PlaylistEntry],
        cuts: [UUID: Cut],
        analyses: [String: AudioAnalysis]
    ) -> [ResolvedItem] {
        guard durationSeconds > 0 else { return [] }
        var result: [ResolvedItem] = []
        var filled = 0.0

        for childID in childIDs {
            guard let entry = entriesByID[childID],
                  case .track = entry.item.kind else {
                // Missing child references and nested segments are invalid by
                // construction; skip rather than silently turning them into
                // audio of the wrong kind.
                continue
            }
            let remaining = durationSeconds - filled
            guard remaining > epsilon else { break }
            guard let item = resolveTrack(
                entry: entry,
                cutID: cutID(of: entry.item),
                transitionOut: transitionOut(of: entry.item),
                cuts: cuts,
                analyses: analyses,
                segmentID: id
            ) else { continue }

            if item.durationSeconds <= remaining + epsilon {
                result.append(item)
                filled += item.durationSeconds
            } else {
                let frames = Int64((remaining * entry.track.sampleRate).rounded())
                let truncatedOut = min(item.outFrame, item.inFrame + frames)
                guard truncatedOut > item.inFrame else { break }
                var truncated = item
                truncated.outFrame = truncatedOut
                truncated.durationSeconds = Double(truncatedOut - item.inFrame) / entry.track.sampleRate
                truncated.transitionOutSeconds = 0
                result.append(truncated)
                filled = durationSeconds
                break
            }
        }

        let remainder = durationSeconds - filled
        if remainder > epsilon {
            result.append(ResolvedItem(
                sourceItemID: id,
                trackID: nil,
                url: nil,
                isSilence: true,
                durationSeconds: remainder,
                inFrame: 0,
                outFrame: 0,
                fadeInSeconds: 0,
                fadeOutSeconds: 0,
                transitionOutSeconds: 0,
                gainDB: 0,
                segmentID: id
            ))
        }
        return result
    }

    private static func resolveTrack(
        entry: PlaylistEntry,
        cutID: UUID?,
        transitionOut: Double?,
        cuts: [UUID: Cut],
        analyses: [String: AudioAnalysis],
        segmentID: UUID?
    ) -> ResolvedItem? {
        let track = entry.track
        guard track.durationFrames > 0, track.sampleRate > 0 else { return nil }
        let cut = cutID.flatMap { cuts[$0] }
        let range = frames(for: cut, track: track)
        let duration = Double(range.out - range.in) / track.sampleRate
        guard duration > 0 else { return nil }

        return ResolvedItem(
            sourceItemID: entry.item.id,
            trackID: track.id,
            url: url(for: track),
            isSilence: false,
            durationSeconds: duration,
            inFrame: range.in,
            outFrame: range.out,
            fadeInSeconds: max(cut?.fadeInSeconds ?? 0, 0),
            fadeOutSeconds: max(cut?.fadeOutSeconds ?? 0, 0),
            transitionOutSeconds: max(transitionOut ?? defaultTransitionOutSeconds, 0),
            gainDB: analyses[track.contentSHA256]?.appliedGainDB ?? 0,
            segmentID: segmentID
        )
    }

    /// Defensive sanitisation for stored rows; `CutGeometry.validate` is the
    /// editor gate. A cutless item is the whole track; an invalid stored range
    /// falls back to the whole track rather than yielding silence.
    private static func frames(for cut: Cut?, track: Track) -> (in: Int64, out: Int64) {
        let total = track.durationFrames
        guard let cut else { return (0, total) }
        let start = min(max(cut.inFrame, 0), max(total - 1, 0))
        let end = min(max(cut.outFrame, 0), total)
        guard end > start else { return (0, total) }
        return (start, end)
    }

    private static func url(for track: Track) -> URL {
        switch track.storageMode {
        case let .managedCopy(url), let .reference(url):
            return url
        }
    }

    private static func cutID(of item: PlaylistItem) -> UUID? {
        guard case let .track(_, cutID, _) = item.kind else { return nil }
        return cutID
    }

    private static func transitionOut(of item: PlaylistItem) -> Double? {
        guard case let .track(_, _, transitionOut) = item.kind else { return nil }
        return transitionOut
    }

    /// Applies the clamp rule after all neighbours are known, including the
    /// incoming item's possibly truncated duration.
    private static func normalizeTransitions(_ items: inout [ResolvedItem]) {
        guard !items.isEmpty else { return }
        for index in items.indices {
            guard index + 1 < items.count else {
                items[index].transitionOutSeconds = 0
                continue
            }
            let current = items[index]
            let next = items[index + 1]
            guard !current.isSilence, !next.isSilence,
                  current.segmentID == nil, next.segmentID == nil else {
                items[index].transitionOutSeconds = 0
                continue
            }
            items[index].transitionOutSeconds = CutGeometry.clampTransition(
                current.transitionOutSeconds,
                outgoingDuration: current.durationSeconds,
                incomingDuration: next.durationSeconds
            )
        }
    }

    // MARK: - Ordering (pure; callers persist + write edit_event)

    /// Inserts `item` at `index` and reassigns `position` to `0..<n`.
    static func insert(_ item: PlaylistItem, at index: Int, into items: [PlaylistItem]) -> [PlaylistItem] {
        var result = items
        let clamped = min(max(index, 0), result.count)
        result.insert(item, at: clamped)
        return reassignPositions(result)
    }

    /// Removes the item with `itemID` and reassigns `position` to `0..<n`.
    static func remove(itemID: UUID, from items: [PlaylistItem]) -> [PlaylistItem] {
        reassignPositions(items.filter { $0.id != itemID })
    }

    /// Moves the item with `itemID` to `index`, then reassigns `position` to
    /// `0..<n`. No-op (positions still normalised) when the id is absent.
    static func move(itemID: UUID, to index: Int, in items: [PlaylistItem]) -> [PlaylistItem] {
        guard let currentIndex = items.firstIndex(where: { $0.id == itemID }) else {
            return reassignPositions(items)
        }
        var result = items
        let item = result.remove(at: currentIndex)
        let clamped = min(max(index, 0), result.count)
        result.insert(item, at: clamped)
        return reassignPositions(result)
    }

    private static func reassignPositions(_ items: [PlaylistItem]) -> [PlaylistItem] {
        items.enumerated().map { offset, item in
            var copy = item
            copy.position = offset
            return copy
        }
    }
}
