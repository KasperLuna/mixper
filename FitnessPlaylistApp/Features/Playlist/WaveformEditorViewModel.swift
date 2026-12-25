import Foundation
import Combine

struct SelectionRequest: Identifiable, Equatable {
    let id: UUID
    let range: TimeRange
    let anchorNormalizedX: Double

    init(id: UUID = UUID(), range: TimeRange, anchorNormalizedX: Double) {
        self.id = id
        self.range = range
        self.anchorNormalizedX = anchorNormalizedX
    }

    static func == (lhs: SelectionRequest, rhs: SelectionRequest) -> Bool {
        lhs.range == rhs.range && lhs.anchorNormalizedX == rhs.anchorNormalizedX
    }
}

@MainActor
final class WaveformEditorViewModel: ObservableObject {
    enum InteractionMode: Equatable {
        case playlist
        case segmentOnly
    }

    @Published var track: Track?
    @Published var peaks: WaveformPeaks?
    @Published var segments: [TrackSegment]
    @Published var cues: [PlaylistCue]
    @Published var edits: [PlaylistEdit]
    @Published var playheadSourceSeconds: Double
    @Published var selection: TimeRange?
    /// Emitted only when a drag selection finishes (`pointerUp`), never during
    /// `pointerMove`. Segment-only consumers use this to open their draft UI
    /// after the drag completes; playlist mode also sets `selectionPopover`.
    @Published var selectionDragCompleted: SelectionRequest?
    @Published var interactionMode: InteractionMode
    @Published var selectionPopover: SelectionRequest?
    @Published var isReadOnly: Bool

    private(set) var isPointerActive = false
    private var dragAnchorNormalizedX: Double?

    init(
        track: Track? = nil,
        peaks: WaveformPeaks? = nil,
        segments: [TrackSegment] = [],
        cues: [PlaylistCue] = [],
        edits: [PlaylistEdit] = [],
        playheadSourceSeconds: Double = 0,
        selection: TimeRange? = nil,
        interactionMode: InteractionMode = .playlist,
        selectionPopover: SelectionRequest? = nil,
        isReadOnly: Bool = false
    ) {
        self.track = track
        self.peaks = peaks
        self.segments = segments
        self.cues = cues
        self.edits = edits
        self.playheadSourceSeconds = playheadSourceSeconds
        self.selection = selection
        self.interactionMode = interactionMode
        self.selectionPopover = selectionPopover
        self.isReadOnly = isReadOnly
    }

    var sourceDuration: Double {
        guard let track else { return 0 }
        guard track.sampleRate.isFinite, track.sampleRate > 0, track.durationFrames > 0 else {
            return 0
        }
        let seconds = Double(track.durationFrames) / track.sampleRate
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    var geometry: WaveformGeometry {
        WaveformGeometry(duration: sourceDuration)
    }

    var isWaveformReady: Bool {
        guard let peaks else { return false }
        return peaks.resolvedPeaksPerSecond > 0
            && peaks.channels > 0
            && peaks.data.count >= 4
            && peaks.data.count % 4 == 0
    }

    var canAnnotate: Bool {
        isWaveformReady && track != nil && sourceDuration > 0 && !isReadOnly
    }

    var overlays: WaveformOverlay {
        WaveformGeometry.overlay(
            duration: sourceDuration,
            segments: segments,
            cues: cues,
            edits: edits
        )
    }

    func pointerDown(atNormalizedX normalizedX: Double) {
        guard canAnnotate else { return }
        isPointerActive = true
        let x = clampedNormalizedX(normalizedX)
        dragAnchorNormalizedX = x
        selection = nil
        selectionPopover = nil
        selectionDragCompleted = nil
        playheadSourceSeconds = sourceTimeForScrub(atNormalizedX: x)
    }

    func pointerMove(toNormalizedX normalizedX: Double) {
        guard canAnnotate, let anchorX = dragAnchorNormalizedX else { return }
        let x = clampedNormalizedX(normalizedX)
        let range = geometry.selection(from: anchorX, to: x)
        if range.duration >= WaveformGeometry.selectionThresholdSeconds {
            selection = range
            selectionPopover = nil
        } else {
            selection = nil
            selectionPopover = nil
            playheadSourceSeconds = sourceTimeForScrub(atNormalizedX: x)
        }
    }

    func pointerUp(atNormalizedX normalizedX: Double) {
        guard canAnnotate else {
            isPointerActive = false
            dragAnchorNormalizedX = nil
            return
        }
        isPointerActive = false
        let x = clampedNormalizedX(normalizedX)
        guard let anchorX = dragAnchorNormalizedX else {
            selection = nil
            selectionPopover = nil
            selectionDragCompleted = nil
            playheadSourceSeconds = sourceTimeForScrub(atNormalizedX: x)
            return
        }
        let range = geometry.selection(from: anchorX, to: x)
        dragAnchorNormalizedX = nil
        if range.duration >= WaveformGeometry.selectionThresholdSeconds {
            selection = range
            let anchor = min(max((anchorX + x) / 2, 0), 1)
            let request = SelectionRequest(range: range, anchorNormalizedX: anchor)
            if interactionMode == .playlist {
                selectionPopover = request
            } else {
                selectionPopover = nil
            }
            selectionDragCompleted = request
        } else {
            selection = nil
            selectionPopover = nil
            selectionDragCompleted = nil
            playheadSourceSeconds = sourceTimeForScrub(atNormalizedX: x)
        }
    }

    func clearSelection() {
        isPointerActive = false
        dragAnchorNormalizedX = nil
        selection = nil
        selectionPopover = nil
        selectionDragCompleted = nil
    }

    /// Waveform-derived annotation actions wait for usable peaks and stay
    /// disabled in read-only playback surfaces.
    var annotationActionsEnabled: Bool {
        canAnnotate
    }

    var selectionAnchorNormalizedX: Double? {
        guard let selection else { return nil }
        return geometry.normalizedX(forSourceTime: (selection.start + selection.end) / 2)
    }

    /// Highlights an existing annotation range (or clears the highlight) without
    /// emitting a new drag popover.
    func selectSourceRange(_ range: TimeRange?) {
        dragAnchorNormalizedX = nil
        selection = range
        selectionPopover = nil
        selectionDragCompleted = nil
    }

    /// Snaps a requested Source Time to the nearest playable edge when it lands
    /// in a Hard Cut and never seeks into cut audio for preview.
    @discardableResult
    func seek(toSourceTime seconds: Double) -> Double {
        let snapped = sourceTimeForScrub(sourceTime: seconds)
        playheadSourceSeconds = snapped
        return snapped
    }

    @discardableResult
    func seek(atNormalizedX normalizedX: Double) -> Double {
        let snapped = sourceTimeForScrub(atNormalizedX: clampedNormalizedX(normalizedX))
        playheadSourceSeconds = snapped
        return snapped
    }

    @discardableResult
    func selectSegment(at normalizedX: Double) -> TrackSegment? {
        guard canAnnotate else { return nil }
        let time = geometry.sourceTime(atNormalizedX: normalizedX)
        let normalized = AnnotationRules.normalizedSegments(segments, trackDuration: sourceDuration)
        guard let segment = normalized.first(where: {
            time >= $0.startSeconds && time < $0.endSeconds
        }) else {
            return nil
        }
        selection = TimeRange(start: segment.startSeconds, end: segment.endSeconds)
        selectionPopover = nil
        selectionDragCompleted = nil
        return segment
    }

    @discardableResult
    func selectSegment(at point: CGPoint) -> TrackSegment? {
        selectSegment(at: Double(point.x))
    }

    func hitTest(at point: CGPoint) -> WaveformHit? {
        let hit = geometry.hitTest(
            point: point,
            segments: segments,
            cues: cues,
            edits: edits
        )
        if interactionMode == .playlist {
            return hit
        }
        guard sourceDuration > 0 else { return nil }
        let time = geometry.sourceTime(atNormalizedX: Double(point.x))
        let normalized = AnnotationRules.normalizedSegments(
            segments,
            trackDuration: sourceDuration
        )
        if let segment = normalized.first(where: {
            time >= $0.startSeconds && time < $0.endSeconds
        }) {
            return .segment(segment.id)
        }
        return nil
    }

    func sourceTimeForScrub(atNormalizedX normalizedX: Double) -> Double {
        let time = geometry.sourceTime(atNormalizedX: normalizedX)
        return sourceTimeForScrub(sourceTime: time)
    }

    func sourceTimeForScrub(sourceTime: Double) -> Double {
        let duration = sourceDuration
        guard duration > 0 else { return 0 }
        let clamped = min(max(sourceTime, 0), duration)
        let mapping = PlaylistTiming.mapping(trackDuration: duration, edits: edits)
        return mapping.nearestPlayableSourceTime(to: clamped) ?? clamped
    }

    var effectiveProgress: Double {
        let duration = sourceDuration
        guard duration > 0 else { return 0 }
        let mapping = PlaylistTiming.mapping(trackDuration: duration, edits: edits)
        guard mapping.effectiveDuration > 0 else { return 0 }
        let clamped = min(max(playheadSourceSeconds, 0), duration)
        let effective: Double
        if let direct = mapping.effectiveTime(forSourceTime: clamped) {
            effective = direct
        } else if let nearest = mapping.nearestPlayableSourceTime(to: clamped),
                  let snapped = mapping.effectiveTime(forSourceTime: nearest) {
            effective = snapped
        } else {
            effective = 0
        }
        return min(max(effective / mapping.effectiveDuration, 0), 1)
    }

    private func clampedNormalizedX(_ x: Double) -> Double {
        guard x.isFinite else { return 0 }
        return min(max(x, 0), 1)
    }
}
