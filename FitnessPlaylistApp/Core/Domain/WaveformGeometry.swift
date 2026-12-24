import Foundation
import CoreGraphics

struct TimeRange: Equatable {
    var start: Double
    var end: Double

    init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    var duration: Double {
        max(end - start, 0)
    }

    var isEmpty: Bool {
        end <= start
    }
}

enum WaveformHit: Equatable {
    case cuePoint(UUID)
    case cueRange(UUID)
    case edit(UUID)
    case segment(UUID)
}

struct WaveformOverlay: Equatable {
    struct CutSpan: Identifiable, Equatable {
        let id: UUID
        let range: TimeRange
    }

    struct LevelSpan: Identifiable, Equatable {
        let id: UUID
        let range: TimeRange
        let gainDB: Double
    }

    struct SegmentBand: Identifiable, Equatable {
        let id: UUID
        let range: TimeRange
        let name: String
        let tag: AnnotationTag
    }

    struct CueMarker: Identifiable, Equatable {
        let id: UUID
        let range: TimeRange
        let isRange: Bool
        let text: String
        let tag: AnnotationTag?
        let isDimmed: Bool
    }

    var cutSpans: [CutSpan]
    var levelSpans: [LevelSpan]
    var segments: [SegmentBand]
    var cues: [CueMarker]
}

struct WaveformGeometry: Equatable {
    static let selectionThresholdSeconds: Double = 2.0
    static let pointHitToleranceNormalized: Double = 0.015

    let duration: Double

    init(duration: Double) {
        self.duration = duration.isFinite ? max(duration, 0) : 0
    }

    func sourceTime(atNormalizedX normalizedX: Double) -> Double {
        guard duration > 0, normalizedX.isFinite else { return 0 }
        let clamped = min(max(normalizedX, 0), 1)
        return clamped * duration
    }

    func normalizedX(forSourceTime sourceTime: Double) -> Double {
        guard duration > 0, sourceTime.isFinite else { return 0 }
        return min(max(sourceTime / duration, 0), 1)
    }

    func selection(from startNormalizedX: Double, to endNormalizedX: Double) -> TimeRange {
        let start = sourceTime(atNormalizedX: startNormalizedX)
        let end = sourceTime(atNormalizedX: endNormalizedX)
        return TimeRange(start: min(start, end), end: max(start, end))
    }

    func hitTest(
        point: CGPoint,
        segments: [TrackSegment],
        cues: [PlaylistCue],
        edits: [PlaylistEdit]
    ) -> WaveformHit? {
        guard duration > 0, point.x.isFinite else { return nil }
        let normalizedX = min(max(Double(point.x), 0), 1)
        let time = normalizedX * duration
        let normalizedCues = AnnotationRules.normalizedCues(cues, entryDuration: duration)

        var nearestPoint: (cue: PlaylistCue, distance: Double)?
        for cue in normalizedCues where cue.endSeconds == nil {
            let distance = abs(self.normalizedX(forSourceTime: cue.startSeconds) - normalizedX)
            if nearestPoint == nil || distance < nearestPoint!.distance {
                nearestPoint = (cue, distance)
            }
        }
        if let nearestPoint, nearestPoint.distance <= Self.pointHitToleranceNormalized {
            return .cuePoint(nearestPoint.cue.id)
        }

        if let rangeCue = normalizedCues.first(where: { cue in
            guard let end = cue.endSeconds else { return false }
            return time >= cue.startSeconds && time < end
        }) {
            return .cueRange(rangeCue.id)
        }

        let normalizedEdits = AnnotationRules.normalizedEdits(edits, entryDuration: duration)
        if let edit = normalizedEdits.first(where: { edit in
            let end = edit.endSeconds ?? duration
            return time >= edit.startSeconds && time < end
        }) {
            return .edit(edit.id)
        }

        let normalizedSegments = AnnotationRules.normalizedSegments(segments, trackDuration: duration)
        if let segment = normalizedSegments.first(where: {
            time >= $0.startSeconds && time < $0.endSeconds
        }) {
            return .segment(segment.id)
        }

        return nil
    }

    static func overlay(
        duration rawDuration: Double,
        segments: [TrackSegment],
        cues: [PlaylistCue],
        edits: [PlaylistEdit]
    ) -> WaveformOverlay {
        let duration = rawDuration.isFinite ? max(rawDuration, 0) : 0
        guard duration > 0 else {
            return WaveformOverlay(cutSpans: [], levelSpans: [], segments: [], cues: [])
        }

        let normalizedEdits = AnnotationRules.normalizedEdits(edits, entryDuration: duration)
        let cutSpans = normalizedEdits.compactMap { edit -> WaveformOverlay.CutSpan? in
            guard edit.kind == .hardCut, let end = edit.endSeconds else { return nil }
            return WaveformOverlay.CutSpan(
                id: edit.id,
                range: TimeRange(start: edit.startSeconds, end: end)
            )
        }
        let levelSpans = normalizedEdits.compactMap { edit -> WaveformOverlay.LevelSpan? in
            guard edit.kind == .level else { return nil }
            let end = edit.endSeconds ?? duration
            return WaveformOverlay.LevelSpan(
                id: edit.id,
                range: TimeRange(start: edit.startSeconds, end: end),
                gainDB: edit.gainDB
            )
        }
        let normalizedSegments = AnnotationRules.normalizedSegments(segments, trackDuration: duration)
        let segmentBands = normalizedSegments.map { segment in
            WaveformOverlay.SegmentBand(
                id: segment.id,
                range: TimeRange(start: segment.startSeconds, end: segment.endSeconds),
                name: segment.name,
                tag: segment.tag
            )
        }

        let mapping = PlaylistTiming.mapping(trackDuration: duration, edits: edits)
        let normalizedCues = AnnotationRules.normalizedCues(cues, entryDuration: duration)
        let cueMarkers = normalizedCues.map { cue -> WaveformOverlay.CueMarker in
            if let end = cue.endSeconds {
                let audible = mapping.audibleRanges.contains { range in
                    max(cue.startSeconds, range.lowerBound) < min(end, range.upperBound)
                }
                return WaveformOverlay.CueMarker(
                    id: cue.id,
                    range: TimeRange(start: cue.startSeconds, end: end),
                    isRange: true,
                    text: cue.text,
                    tag: cue.tag,
                    isDimmed: !audible
                )
            }
            return WaveformOverlay.CueMarker(
                id: cue.id,
                range: TimeRange(start: cue.startSeconds, end: cue.startSeconds),
                isRange: false,
                text: cue.text,
                tag: cue.tag,
                isDimmed: mapping.isInCut(cue.startSeconds)
            )
        }

        return WaveformOverlay(
            cutSpans: cutSpans,
            levelSpans: levelSpans,
            segments: segmentBands,
            cues: cueMarkers
        )
    }
}
