import Foundation

struct PlaybackProgram: Equatable {
    var items: [ResolvedItem]
    var entries: [ProgramEntry]
    var mainDuration: Double
    var programDuration: Double
}

struct ProgramEntry: Identifiable, Equatable {
    let id: UUID
    let entry: PlaylistEntry
    let track: Track
    let effectiveDuration: Double
    let sourceMapping: TimeMapping
    let cues: [ProgramCue]
    let segments: [TrackSegment]
    let programItemIndices: [Int]
    let join: Join
    let autoGainDB: Double
    let levelOffsets: [Range<Double>: Double]
}

struct ProgramCue: Identifiable, Equatable {
    let id: UUID
    let sourceStart: Double
    let sourceEnd: Double?
    let audibleRanges: [Range<Double>]
    let text: String
    let tag: AnnotationTag?
    var isInCut: Bool
}

enum PlaybackProgramBuilder {
    static func build(
        playlist: Playlist,
        entries: [PlaylistEntry],
        tracks: [UUID: Track],
        segments: [UUID: [TrackSegment]],
        cues: [PlaylistCue],
        edits: [PlaylistEdit],
        analyses: [UUID: AudioAnalysis],
        beatsByTrack: [UUID: [Beat]] = [:],
        skipUnavailable: Bool
    ) -> PlaybackProgram {
        let ordered = entries.sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        var items: [ResolvedItem] = []
        var programEntries: [ProgramEntry] = []

        for entry in ordered {
            guard let track = tracks[entry.trackID] else { continue }
            let available = track.status == .present
            if !available && skipUnavailable { continue }

            let trackDuration = duration(of: track)
            let entryEdits = edits.filter { $0.entryID == entry.id }
            let normalizedEdits = AnnotationRules.normalizedEdits(
                entryEdits,
                entryDuration: trackDuration
            )
            let mapping = PlaylistTiming.mapping(trackDuration: trackDuration, edits: entryEdits)
            let analysis = analyses[track.id]
            let autoGainDB = autoGain(for: track, playlist: playlist, analyses: analyses)
            let resolvedJoin = PlaylistTiming.resolvedJoin(
                entry.join,
                beats: beatsByTrack[track.id] ?? []
            )

            var levelOffsets: [Range<Double>: Double] = [:]
            var levelRanges: [(range: Range<Double>, gainDB: Double)] = []
            for edit in normalizedEdits where edit.kind == .level {
                let range: Range<Double>
                if let end = edit.endSeconds {
                    range = edit.startSeconds..<end
                } else {
                    range = 0..<trackDuration
                }
                guard range.upperBound > range.lowerBound else { continue }
                levelOffsets[range] = edit.gainDB
                levelRanges.append((range, edit.gainDB))
            }

            var itemIndices: [Int] = []
            if available {
                let url = TrackFileAccess.location(for: track).url
                for audible in mapping.audibleRanges {
                    let slices = split(range: audible, by: levelRanges.map(\.range))
                    for slice in slices {
                        let offset = levelOffset(for: slice, in: levelRanges)
                        guard let chunk = makeChunk(
                            entry: entry,
                            track: track,
                            url: url,
                            slice: slice,
                            autoGainDB: autoGainDB,
                            levelOffset: offset,
                            analysis: analysis
                        ) else { continue }
                        itemIndices.append(items.count)
                        items.append(chunk)
                    }
                }
            }

            let entryCues = projectCues(
                entryID: entry.id,
                cues: cues,
                trackDuration: trackDuration,
                mapping: mapping
            )
            let entrySegments = AnnotationRules.normalizedSegments(
                segments[track.id]?.filter { $0.trackID == track.id } ?? [],
                trackDuration: trackDuration
            )

            programEntries.append(ProgramEntry(
                id: entry.id,
                entry: entry,
                track: track,
                effectiveDuration: mapping.effectiveDuration,
                sourceMapping: mapping,
                cues: entryCues,
                segments: entrySegments,
                programItemIndices: itemIndices,
                join: resolvedJoin,
                autoGainDB: autoGainDB,
                levelOffsets: levelOffsets
            ))
        }

        applyJoins(&items, entries: programEntries)

        let playable = programEntries.filter { !$0.programItemIndices.isEmpty }
        let itemTotal = items.reduce(0) { $0 + $1.durationSeconds }
        var overlapTotal = 0.0
        for (index, entry) in playable.enumerated() where index + 1 < playable.count {
            guard let lastIndex = entry.programItemIndices.last else { continue }
            overlapTotal += max(items[lastIndex].transitionOutSeconds, 0)
        }
        let programDuration = max(itemTotal - overlapTotal, 0)

        var chunkDurations: [UUID: Double] = [:]
        var chunkBoundaries: [UUID: PlaylistChunkBoundaries] = [:]
        var resolvedJoins: [UUID: Join] = [:]
        for entry in playable {
            let indices = entry.programItemIndices.filter { items.indices.contains($0) }
            guard let firstIndex = indices.first, let lastIndex = indices.last else { continue }
            let duration = indices.reduce(0.0) { total, index in
                total + max(items[index].durationSeconds, 0)
            }
            chunkDurations[entry.id] = duration
            chunkBoundaries[entry.id] = PlaylistChunkBoundaries(
                firstChunkDuration: max(items[firstIndex].durationSeconds, 0),
                lastChunkDuration: max(items[lastIndex].durationSeconds, 0)
            )
            resolvedJoins[entry.id] = entry.join
        }
        let mainDuration = PlaylistTiming.mainWallClockDuration(
            entries: playable.map(\.entry),
            effectiveDurations: chunkDurations,
            chunkBoundaries: chunkBoundaries,
            resolvedJoins: resolvedJoins
        )

        return PlaybackProgram(
            items: items,
            entries: programEntries,
            mainDuration: mainDuration,
            programDuration: programDuration
        )
    }

    // MARK: - Chunks

    private static func duration(of track: Track) -> Double {
        let sampleRate = track.sampleRate
        guard sampleRate.isFinite, sampleRate > 0 else { return 0 }
        let seconds = Double(max(track.durationFrames, 0)) / sampleRate
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    private static func autoGain(
        for track: Track,
        playlist: Playlist,
        analyses: [UUID: AudioAnalysis]
    ) -> Double {
        guard playlist.autoNormalize,
              let gain = analyses[track.id]?.appliedGainDB,
              gain.isFinite else { return 0 }
        return gain
    }

    private static func makeChunk(
        entry: PlaylistEntry,
        track: Track,
        url: URL,
        slice: Range<Double>,
        autoGainDB: Double,
        levelOffset: Double,
        analysis: AudioAnalysis?
    ) -> ResolvedItem? {
        let sampleRate = track.sampleRate
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        let totalFrames = max(track.durationFrames, 0)
        let inFrame = frame(for: slice.lowerBound, sampleRate: sampleRate, totalFrames: totalFrames)
        let outFrame = frame(for: slice.upperBound, sampleRate: sampleRate, totalFrames: totalFrames)
        guard outFrame > inFrame else { return nil }
        let duration = Double(outFrame - inFrame) / sampleRate
        let gain = cappedGain(autoGainDB + levelOffset, analysis: analysis)
        return ResolvedItem(
            sourceItemID: entry.id,
            trackID: track.id,
            url: url,
            isSilence: false,
            durationSeconds: duration,
            inFrame: inFrame,
            outFrame: outFrame,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            transitionOutSeconds: 0,
            gainDB: gain,
            segmentID: nil
        )
    }

    private static func frame(for seconds: Double, sampleRate: Double, totalFrames: Int64) -> Int64 {
        guard seconds.isFinite else { return seconds > 0 ? totalFrames : 0 }
        let raw = (seconds * sampleRate).rounded()
        guard raw.isFinite else { return seconds > 0 ? totalFrames : 0 }
        let clamped = min(max(raw, 0), Double(totalFrames))
        return Int64(clamped)
    }

    private static func cappedGain(_ gainDB: Double, analysis: AudioAnalysis?) -> Double {
        guard gainDB.isFinite else { return 0 }
        guard gainDB > 0, let peak = analysis?.truePeakDBTP, peak.isFinite else { return gainDB }
        let headroom = GainPolicy.defaultCeilingDBTP - peak
        guard headroom.isFinite else { return gainDB }
        return min(gainDB, headroom)
    }

    private static func split(range: Range<Double>, by boundaries: [Range<Double>]) -> [Range<Double>] {
        var points: [Double] = [range.lowerBound, range.upperBound]
        for boundary in boundaries {
            let lower = max(boundary.lowerBound, range.lowerBound)
            let upper = min(boundary.upperBound, range.upperBound)
            guard upper > lower else { continue }
            if lower > range.lowerBound, lower < range.upperBound { points.append(lower) }
            if upper > range.lowerBound, upper < range.upperBound { points.append(upper) }
        }
        let sorted = Array(Set(points)).sorted()
        guard sorted.count > 1 else { return [] }
        var result: [Range<Double>] = []
        for index in 0..<(sorted.count - 1) {
            let lower = sorted[index]
            let upper = sorted[index + 1]
            if upper > lower { result.append(lower..<upper) }
        }
        return result
    }

    private static func levelOffset(
        for slice: Range<Double>,
        in levels: [(range: Range<Double>, gainDB: Double)]
    ) -> Double {
        let midpoint = (slice.lowerBound + slice.upperBound) / 2
        return levels.reduce(0) { total, level in
            level.range.contains(midpoint) ? total + level.gainDB : total
        }
    }

    // MARK: - Joins

    private static func applyJoins(_ items: inout [ResolvedItem], entries: [ProgramEntry]) {
        let playable = entries.filter { !$0.programItemIndices.isEmpty }
        guard !playable.isEmpty else { return }

        for (position, programEntry) in playable.enumerated() {
            let indices = programEntry.programItemIndices
            guard let lastIndex = indices.last else { continue }

            guard position + 1 < playable.count else { continue }
            let outgoingJoin = programEntry.join
            let nextIndices = playable[position + 1].programItemIndices
            guard let nextFirstIndex = nextIndices.first else { continue }

            switch outgoingJoin.mode {
            case .crossfade:
                let overlap = PlaylistTiming.joinOverlap(
                    join: outgoingJoin,
                    outgoingEffectiveDuration: items[lastIndex].durationSeconds,
                    incomingEffectiveDuration: items[nextFirstIndex].durationSeconds
                )
                items[lastIndex].fadeOutSeconds = fadeOut(
                    join: outgoingJoin,
                    duration: items[lastIndex].durationSeconds
                )
                items[lastIndex].transitionOutSeconds = overlap
                items[nextFirstIndex].fadeInSeconds = overlap
            case .fadeOutIn:
                items[lastIndex].fadeOutSeconds = fadeOut(
                    join: outgoingJoin,
                    duration: items[lastIndex].durationSeconds
                )
                items[nextFirstIndex].fadeInSeconds = fadeIn(
                    join: outgoingJoin,
                    duration: items[nextFirstIndex].durationSeconds
                )
            case .hardCut:
                break
            }
        }
    }

    private static func fadeIn(join: Join, duration: Double) -> Double {
        guard join.mode != .hardCut, join.inSeconds.isFinite else { return 0 }
        return min(max(join.inSeconds, 0), max(duration, 0))
    }

    private static func fadeOut(join: Join, duration: Double) -> Double {
        guard join.mode != .hardCut, join.outSeconds.isFinite else { return 0 }
        return min(max(join.outSeconds, 0), max(duration, 0))
    }

    // MARK: - Cues and segments

    private static func projectCues(
        entryID: UUID,
        cues: [PlaylistCue],
        trackDuration: Double,
        mapping: TimeMapping
    ) -> [ProgramCue] {
        let entryCues = AnnotationRules.normalizedCues(
            cues.filter { $0.entryID == entryID },
            entryDuration: trackDuration
        )
        return entryCues.compactMap { cue in
            if let end = cue.endSeconds {
                let audible = audibleRanges(
                    sourceStart: cue.startSeconds,
                    sourceEnd: end,
                    mapping: mapping
                )
                guard !audible.isEmpty else { return nil }
                return ProgramCue(
                    id: cue.id,
                    sourceStart: cue.startSeconds,
                    sourceEnd: end,
                    audibleRanges: audible,
                    text: cue.text,
                    tag: cue.tag,
                    isInCut: false
                )
            }
            let inCut = mapping.isInCut(cue.startSeconds)
            guard !inCut else { return nil }
            return ProgramCue(
                id: cue.id,
                sourceStart: cue.startSeconds,
                sourceEnd: nil,
                audibleRanges: [],
                text: cue.text,
                tag: cue.tag,
                isInCut: false
            )
        }
    }

    private static func audibleRanges(
        sourceStart: Double,
        sourceEnd: Double,
        mapping: TimeMapping
    ) -> [Range<Double>] {
        mapping.audibleRanges.compactMap { range in
            let lower = max(sourceStart, range.lowerBound)
            let upper = min(sourceEnd, range.upperBound)
            return upper > lower ? lower..<upper : nil
        }
    }
}
