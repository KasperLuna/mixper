import SwiftUI
import AppKit

/// Cue tag palette shared by the waveform overlays and cue lists. Tags are
/// always paired with their text label; color is never the only differentiator.
extension CueTag {
    var displayColor: NSColor {
        switch self {
        case .none: return .systemGray
        case .low: return .systemBlue
        case .steady: return .systemGreen
        case .build: return .systemOrange
        case .drop: return .systemPink
        case .break: return .systemPurple
        }
    }

    var swiftUIColor: Color {
        Color(nsColor: displayColor)
    }

    var displayName: String {
        label.isEmpty ? "Note" : label
    }
}

/// Song waveform editor surface. AppKit (`NSView` + `NSBezierPath`) draws the
/// peak buckets, cue ranges/point markers, pending range, playhead, cut dimming
/// and trim handles; SwiftUI owns the surrounding editor.
struct SongWaveformView: NSViewRepresentable {
    struct Input: Equatable {
        var peaks: WaveformPeaks?
        var duration: Double
        var sections: [SongSection]
        var pendingRange: SongEditorViewModel.PendingRange?
        var playhead: Double
        var mode: SongEditorViewModel.Mode
        var cutInSeconds: Double?
        var cutOutSeconds: Double?
    }

    var input: Input
    var onSeek: (Double) -> Void = { _ in }
    var onDragBegan: (Double) -> Void = { _ in }
    var onDragMoved: (Double) -> Void = { _ in }
    var onDragEnded: () -> Void = {}
    var onTrimInChanged: (Double) -> Void = { _ in }
    var onTrimOutChanged: (Double) -> Void = { _ in }

    func makeNSView(context: Context) -> WaveformCanvasView {
        let view = WaveformCanvasView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: WaveformCanvasView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: WaveformCanvasView) {
        if view.input.peaks != input.peaks {
            view.buckets = input.peaks?.bucketValues() ?? []
        }
        view.input = input
        view.onSeek = onSeek
        view.onDragBegan = onDragBegan
        view.onDragMoved = onDragMoved
        view.onDragEnded = onDragEnded
        view.onTrimInChanged = onTrimInChanged
        view.onTrimOutChanged = onTrimOutChanged
        view.needsDisplay = true
        view.refreshAccessibility()
    }
}

final class WaveformCanvasView: NSView {
    var input = SongWaveformView.Input(
        peaks: nil,
        duration: 0,
        sections: [],
        pendingRange: nil,
        playhead: 0,
        mode: .cues,
        cutInSeconds: nil,
        cutOutSeconds: nil
    )
    var onSeek: (Double) -> Void = { _ in }
    var onDragBegan: (Double) -> Void = { _ in }
    var onDragMoved: (Double) -> Void = { _ in }
    var onDragEnded: () -> Void = {}
    var onTrimInChanged: (Double) -> Void = { _ in }
    var onTrimOutChanged: (Double) -> Void = { _ in }

    private enum DragTarget {
        case none
        case markerRange
        case trimIn
        case trimOut
    }

    private var dragTarget: DragTarget = .none
    private let trimHitZone: CGFloat = 10
    /// Decoded once per peak payload change; drawing and dragging reuse it.
    var buckets: [WaveformPeaks.Bucket] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Song waveform")
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Song waveform")
    }

    override var isFlipped: Bool { false }

    func refreshAccessibility() {
        let modeText = input.mode == .cues ? "Cues" : "Trim & Fades"
        setAccessibilityLabel(
            String(format: "Song waveform, %@ mode, %.1f of %.1f seconds", modeText, input.playhead, input.duration)
        )
        setAccessibilityHelp("Click to move the playhead. Drag across the waveform to mark a cue range.")
    }

    // MARK: - Geometry

    private var duration: Double { max(input.duration, 0) }

    private func x(forSeconds seconds: Double) -> CGFloat {
        guard duration > 0, bounds.width > 0 else { return 0 }
        let clamped = min(max(seconds, 0), duration)
        return CGFloat(clamped / duration) * bounds.width
    }

    private func seconds(forX x: CGFloat) -> Double {
        guard bounds.width > 0, duration > 0 else { return 0 }
        let ratio = min(max(x / bounds.width, 0), 1)
        return Double(ratio) * duration
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(rect: bounds).fill()

        let mid = bounds.midY
        NSColor.separatorColor.setStroke()
        let center = NSBezierPath()
        center.move(to: NSPoint(x: 0, y: mid))
        center.line(to: NSPoint(x: bounds.width, y: mid))
        center.lineWidth = 1
        center.stroke()

        drawPeaks(mid: mid)
        drawCutRegionAndDimming()
        drawSections()
        drawPendingRange()
        drawPlayhead()
        if input.mode == .trim {
            drawTrimHandles()
        }
    }

    private func drawPeaks(mid: CGFloat) {
        guard !buckets.isEmpty, bounds.width > 0 else { return }
        let width = bounds.width / CGFloat(buckets.count)
        NSColor.systemTeal.withAlphaComponent(0.8).setFill()
        for (index, bucket) in buckets.enumerated() {
            let x = CGFloat(index) * width
            let top = mid + CGFloat(bucket.maximum) * mid
            let bottom = mid + CGFloat(bucket.minimum) * mid
            let rect = NSRect(
                x: x,
                y: min(top, bottom),
                width: max(width - 0.5, 0.5),
                height: max(abs(top - bottom), 0.5)
            )
            NSBezierPath(rect: rect).fill()
        }
    }

    private func drawCutRegionAndDimming() {
        guard duration > 0, bounds.width > 0 else { return }
        let hasCut = input.cutInSeconds != nil || input.cutOutSeconds != nil
        guard hasCut else { return }
        let inSeconds = min(max(input.cutInSeconds ?? 0, 0), duration)
        let outSeconds = min(max(input.cutOutSeconds ?? duration, 0), duration)
        let inX = x(forSeconds: inSeconds)
        let outX = x(forSeconds: outSeconds)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let dim = dark ? NSColor.black.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.25)
        dim.setFill()
        if inX > 0 {
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: inX, height: bounds.height)).fill()
        }
        if outX < bounds.width {
            NSBezierPath(rect: NSRect(x: outX, y: 0, width: bounds.width - outX, height: bounds.height)).fill()
        }
        if input.mode == .cues, outX > inX {
            NSColor.systemTeal.withAlphaComponent(0.08).setFill()
            NSBezierPath(rect: NSRect(x: inX, y: 0, width: outX - inX, height: bounds.height)).fill()
        }
    }

    private func drawSections() {
        guard duration > 0, bounds.width > 0 else { return }
        for section in input.sections {
            let color = section.tag.displayColor
            let startX = x(forSeconds: section.startSeconds)
            if let end = section.endSeconds {
                let endX = x(forSeconds: end)
                let rect = NSRect(
                    x: min(startX, endX),
                    y: 1,
                    width: max(abs(endX - startX), 2),
                    height: bounds.height - 2
                )
                color.withAlphaComponent(0.28).setFill()
                NSBezierPath(rect: rect).fill()
                color.withAlphaComponent(0.9).setStroke()
                let outline = NSBezierPath(rect: rect)
                outline.lineWidth = 1.5
                outline.stroke()
                drawTagLabel(section.tag.displayName, in: rect)
            } else {
                let size: CGFloat = 10
                let diamond = NSBezierPath()
                diamond.move(to: NSPoint(x: startX, y: bounds.midY - size))
                diamond.line(to: NSPoint(x: startX + size, y: bounds.midY))
                diamond.line(to: NSPoint(x: startX, y: bounds.midY + size))
                diamond.line(to: NSPoint(x: startX - size, y: bounds.midY))
                diamond.close()
                color.setFill()
                diamond.fill()
                NSColor.labelColor.withAlphaComponent(0.8).setStroke()
                diamond.lineWidth = 1
                diamond.stroke()
                let labelRect = NSRect(
                    x: startX + size + 3,
                    y: min(bounds.midY + 4, bounds.height - 14),
                    width: 80,
                    height: 14
                )
                drawTagLabel(section.tag.displayName, in: labelRect, alignLeft: true)
            }
        }
    }

    private func drawTagLabel(
        _ text: String,
        in rect: NSRect,
        alignLeft: Bool = false
    ) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let fits = rect.width >= size.width + 6
        let originX: CGFloat
        if alignLeft || !fits {
            originX = min(max(rect.minX, 2), max(bounds.width - size.width - 2, 2))
        } else {
            originX = rect.minX + 4
        }
        let originY: CGFloat
        if alignLeft {
            originY = rect.minY
        } else if fits {
            originY = rect.minY + max((rect.height - size.height) / 2, 2)
        } else {
            originY = min(rect.minY + 2, max(bounds.height - size.height - 2, 2))
        }
        (text as NSString).draw(at: NSPoint(x: originX, y: originY), withAttributes: attributes)
    }

    private func drawPendingRange() {
        guard let pending = input.pendingRange, duration > 0, bounds.width > 0 else { return }
        let startX = x(forSeconds: pending.startSeconds)
        let endX = x(forSeconds: pending.endSeconds)
        let rect = NSRect(
            x: min(startX, endX),
            y: 1,
            width: max(abs(endX - startX), 2),
            height: bounds.height - 2
        )
        NSColor.systemYellow.withAlphaComponent(0.3).setFill()
        NSBezierPath(rect: rect).fill()
        NSColor.systemYellow.setStroke()
        let outline = NSBezierPath(rect: rect)
        outline.lineWidth = 2
        outline.setLineDash([5, 3], count: 2, phase: 0)
        outline.stroke()
    }

    private func drawPlayhead() {
        guard duration > 0, bounds.width > 0 else { return }
        let playheadX = x(forSeconds: input.playhead)
        NSColor.systemRed.setStroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: playheadX, y: 0))
        line.line(to: NSPoint(x: playheadX, y: bounds.height))
        line.lineWidth = 1.5
        line.stroke()

        let marker = NSBezierPath()
        marker.move(to: NSPoint(x: playheadX - 4, y: bounds.height))
        marker.line(to: NSPoint(x: playheadX + 4, y: bounds.height))
        marker.line(to: NSPoint(x: playheadX, y: bounds.height - 6))
        marker.close()
        NSColor.systemRed.setFill()
        marker.fill()
    }

    private func drawTrimHandles() {
        guard duration > 0, bounds.width > 0 else { return }
        if let cutIn = input.cutInSeconds {
            drawHandle(at: x(forSeconds: cutIn), color: .systemOrange)
        }
        if let cutOut = input.cutOutSeconds {
            drawHandle(at: x(forSeconds: cutOut), color: .systemOrange)
        }
    }

    private func drawHandle(at x: CGFloat, color: NSColor) {
        color.withAlphaComponent(0.22).setFill()
        NSBezierPath(rect: NSRect(x: x - 5, y: 0, width: 10, height: bounds.height)).fill()
        color.setFill()
        NSBezierPath(rect: NSRect(x: x - 1.5, y: 0, width: 3, height: bounds.height)).fill()
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let seconds = seconds(forX: point.x)
        switch input.mode {
        case .cues:
            dragTarget = .markerRange
            onSeek(seconds)
            onDragBegan(seconds)
        case .trim:
            if let target = trimHandleHit(at: point.x) {
                dragTarget = target
                applyTrimDrag(seconds: seconds)
            } else {
                dragTarget = .none
                onSeek(seconds)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let seconds = seconds(forX: point.x)
        switch dragTarget {
        case .markerRange:
            onDragMoved(seconds)
        case .trimIn:
            onTrimInChanged(seconds)
        case .trimOut:
            onTrimOutChanged(seconds)
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if dragTarget == .markerRange {
            onDragEnded()
        }
        dragTarget = .none
    }

    private func trimHandleHit(at pointX: CGFloat) -> DragTarget? {
        var candidates: [(DragTarget, CGFloat)] = []
        if let cutIn = input.cutInSeconds {
            candidates.append((.trimIn, abs(pointX - x(forSeconds: cutIn))))
        }
        if let cutOut = input.cutOutSeconds {
            candidates.append((.trimOut, abs(pointX - x(forSeconds: cutOut))))
        }
        guard let nearest = candidates.min(by: { $0.1 < $1.1 }),
              nearest.1 <= trimHitZone else {
            return nil
        }
        return nearest.0
    }

    private func applyTrimDrag(seconds: Double) {
        switch dragTarget {
        case .trimIn:
            onTrimInChanged(seconds)
        case .trimOut:
            onTrimOutChanged(seconds)
        case .markerRange, .none:
            break
        }
    }
}
