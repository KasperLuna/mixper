import Foundation

/// Cut geometry validation and the pure edit helpers Task 9 uses.
///
/// The scheduler never moves a user's cut to a beat: beat snapping is an
/// editor-side suggestion (`BeatGrid.snapToDownbeat` / `quantizeCrossfade`) the
/// user confirms. Validation is the only gate, and a failed cut is a named
/// error rather than a silently clamped range.
enum CutGeometryError: Error, Equatable, CustomStringConvertible {
    case emptyRange(inFrame: Int64, outFrame: Int64)
    case inFrameOutOfBounds(inFrame: Int64, trackFrames: Int64)
    case outFrameOutOfBounds(outFrame: Int64, trackFrames: Int64)
    case negativeFadeIn(Double)
    case negativeFadeOut(Double)

    var description: String {
        switch self {
        case let .emptyRange(inFrame, outFrame):
            return "cut range is empty or reversed: inFrame \(inFrame) >= outFrame \(outFrame)"
        case let .inFrameOutOfBounds(inFrame, trackFrames):
            return "inFrame \(inFrame) is outside [0, \(trackFrames))"
        case let .outFrameOutOfBounds(outFrame, trackFrames):
            return "outFrame \(outFrame) exceeds track length \(trackFrames)"
        case let .negativeFadeIn(seconds):
            return "fade-in is negative: \(seconds) s"
        case let .negativeFadeOut(seconds):
            return "fade-out is negative: \(seconds) s"
        }
    }
}

enum CutGeometry {
    /// Validates a stored cut against its track's frame domain.
    ///
    /// Rules: `inFrame < outFrame`; both endpoints inside `[0, trackFrames]`
    /// (`inFrame` strictly inside); both fades non-negative.
    static func validate(cut: Cut, trackFrames: Int64) throws {
        guard cut.inFrame < cut.outFrame else {
            throw CutGeometryError.emptyRange(inFrame: cut.inFrame, outFrame: cut.outFrame)
        }
        guard cut.inFrame >= 0, cut.inFrame < trackFrames else {
            throw CutGeometryError.inFrameOutOfBounds(inFrame: cut.inFrame, trackFrames: trackFrames)
        }
        guard cut.outFrame <= trackFrames else {
            throw CutGeometryError.outFrameOutOfBounds(outFrame: cut.outFrame, trackFrames: trackFrames)
        }
        guard cut.fadeInSeconds >= 0 else {
            throw CutGeometryError.negativeFadeIn(cut.fadeInSeconds)
        }
        guard cut.fadeOutSeconds >= 0 else {
            throw CutGeometryError.negativeFadeOut(cut.fadeOutSeconds)
        }
    }

    /// Fork-on-edit: editing a cut in one playlist never mutates another
    /// playlist's cut row. The fork keeps every field but gets a fresh identity;
    /// Task 9 persists the fork and repoints only the edited item.
    static func forkCutForEdit(_ cut: Cut) -> Cut {
        Cut(
            id: UUID(),
            inFrame: cut.inFrame,
            outFrame: cut.outFrame,
            fadeInSeconds: cut.fadeInSeconds,
            fadeOutSeconds: cut.fadeOutSeconds
        )
    }

    /// THE CLAMP RULE (shared by the scheduler and the engine):
    /// a transition may never exceed the audible duration of either side of the
    /// join, and is never negative. `resolve()` writes the clamped value into
    /// `ResolvedItem.transitionOutSeconds`, so the engine can treat the stored
    /// value as safe; the engine re-applies the same rule defensively.
    static func clampTransition(
        _ seconds: Double,
        outgoingDuration: Double,
        incomingDuration: Double
    ) -> Double {
        guard seconds > 0 else { return 0 }
        return min(seconds, max(outgoingDuration, 0), max(incomingDuration, 0))
    }
}
