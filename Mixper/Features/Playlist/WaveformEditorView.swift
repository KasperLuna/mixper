import SwiftUI
import AppKit
import Combine

@MainActor
struct WaveformEditorView: NSViewRepresentable {
    @ObservedObject var viewModel: WaveformEditorViewModel
    var onSelectHit: ((WaveformHit) -> Void)?
    var onSelectionManipulationEnded: ((TimeRange) -> Void)?

    init(
        viewModel: WaveformEditorViewModel,
        onSelectHit: ((WaveformHit) -> Void)? = nil,
        onSelectionManipulationEnded: ((TimeRange) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.onSelectHit = onSelectHit
        self.onSelectionManipulationEnded = onSelectionManipulationEnded
    }

    func makeNSView(context: Context) -> WaveformCanvasView {
        let view = WaveformCanvasView()
        view.onSelectHit = onSelectHit
        view.onSelectionManipulationEnded = onSelectionManipulationEnded
        view.viewModel = viewModel
        return view
    }

    func updateNSView(_ nsView: WaveformCanvasView, context: Context) {
        nsView.onSelectHit = onSelectHit
        nsView.onSelectionManipulationEnded = onSelectionManipulationEnded
        nsView.viewModel = viewModel
        nsView.refreshFromViewModel()
    }
}

@MainActor
final class WaveformCanvasView: NSView {
    var viewModel: WaveformEditorViewModel? {
        didSet {
            if viewModel !== oldValue {
                bind()
            }
            refreshFromViewModel()
        }
    }
    var onSelectHit: ((WaveformHit) -> Void)?
    var onSelectionManipulationEnded: ((TimeRange) -> Void)?

    private var viewModelCancellable: AnyCancellable?
    private var cachedPeakData: Data?
    private var buckets: [WaveformPeaks.Bucket] = []
    private var didDragDuringPress = false
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureAccessibility()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureAccessibility()
    }

    override var isOpaque: Bool { true }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func configureAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Waveform editor")
    }

    private func bind() {
        viewModelCancellable = viewModel?.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                self?.refreshFromViewModel()
            }
        }
    }

    func refreshFromViewModel() {
        updateBuckets()
        needsDisplay = true
        updateAccessibility()
    }

    private func updateBuckets() {
        let data = viewModel?.peaks?.data
        guard data != cachedPeakData else { return }
        cachedPeakData = data
        buckets = viewModel?.peaks?.bucketValues() ?? []
    }

    private func updateAccessibility() {
        guard let viewModel else { return }
        let mode = viewModel.interactionMode == .segmentOnly ? "Segment mode" : "Playlist mode"
        let readiness = viewModel.isWaveformReady ? "waveform ready" : "waveform pending"
        let overlay = viewModel.overlays
        let label = "Waveform, \(mode), \(formatTime(viewModel.sourceDuration)), \(overlay.cues.count) cues, \(overlay.segments.count) segments, \(overlay.cutSpans.count) hard cuts, \(readiness)"
        setAccessibilityLabel(label)
        setAccessibilityValue(formatTime(viewModel.playheadSourceSeconds))
        setAccessibilityHelp(
            viewModel.isReadOnly
                ? "Read-only waveform. Cut ranges are shown with gray zebra striping."
                : "Click to move the playhead. Drag across the waveform to select a range in original track time."
        )
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func x(forSeconds seconds: Double, geometry: WaveformGeometry) -> CGFloat {
        CGFloat(geometry.normalizedX(forSourceTime: seconds)) * bounds.width
    }

    private func drawText(
        _ text: String,
        in rect: NSRect,
        color: NSColor,
        font: NSFont = .systemFont(ofSize: 10, weight: .semibold)
    ) {
        guard rect.width > 4, rect.height > 4, !text.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let clipped = rect.intersection(bounds)
        guard !clipped.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        (text as NSString).draw(in: clipped, withAttributes: attributes)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(rect: bounds).fill()

        guard let viewModel else { return }
        let duration = viewModel.sourceDuration
        let geometry = viewModel.geometry
        let overlay = viewModel.overlays

        guard duration > 0, bounds.width > 0, bounds.height > 0 else {
            drawText(
                "No track",
                in: bounds.insetBy(dx: 12, dy: bounds.height / 2 - 8),
                color: .secondaryLabelColor,
                font: .systemFont(ofSize: 12, weight: .medium)
            )
            return
        }

        NSColor.separatorColor.setStroke()
        let center = NSBezierPath()
        center.move(to: NSPoint(x: 0, y: bounds.midY))
        center.line(to: NSPoint(x: bounds.width, y: bounds.midY))
        center.lineWidth = 1
        center.stroke()

        for band in overlay.segments {
            drawSegmentRegion(band, geometry: geometry)
        }
        for level in overlay.levelSpans {
            drawLevelRegion(level, geometry: geometry)
        }
        drawPeaks()
        for cut in overlay.cutSpans {
            drawCutZebra(cut.range, geometry: geometry)
        }
        if let selection = viewModel.selection {
            drawSelection(selection, geometry: geometry)
        }
        for band in overlay.segments {
            drawSegmentLabel(band, geometry: geometry)
        }
        for level in overlay.levelSpans {
            drawLevelBadge(level, geometry: geometry)
        }
        if !viewModel.isWaveformReady {
            let pendingRect = NSRect(
                x: 0,
                y: bounds.midY - 9,
                width: bounds.width,
                height: 18
            )
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: style
            ]
            ("Waveform pending" as NSString).draw(in: pendingRect, withAttributes: attributes)
        }
        for cue in overlay.cues {
            drawCue(cue, geometry: geometry)
        }
        drawPlayhead(
            at: CGFloat(geometry.normalizedX(forSourceTime: viewModel.playheadSourceSeconds)) * bounds.width
        )
    }

    private func drawPeaks() {
        guard !buckets.isEmpty, bounds.width > 0 else { return }
        let width = bounds.width / CGFloat(buckets.count)
        let mid = bounds.midY
        let amplitude = bounds.height * 0.42
        NSColor.labelColor.withAlphaComponent(0.65).setFill()
        for (index, bucket) in buckets.enumerated() {
            let x = CGFloat(index) * width
            let top = mid + CGFloat(bucket.maximum) * amplitude
            let bottom = mid + CGFloat(bucket.minimum) * amplitude
            let rect = NSRect(
                x: x,
                y: min(top, bottom),
                width: max(width - 0.25, 0.5),
                height: max(abs(top - bottom), 1)
            )
            NSBezierPath(rect: rect).fill()
        }
    }

    private func segmentRect(for band: WaveformOverlay.SegmentBand, geometry: WaveformGeometry) -> NSRect {
        let startX = x(forSeconds: band.range.start, geometry: geometry)
        let endX = x(forSeconds: band.range.end, geometry: geometry)
        return NSRect(
            x: min(startX, endX),
            y: 1,
            width: max(abs(endX - startX), 2),
            height: bounds.height - 2
        )
    }

    private func drawSegmentRegion(_ band: WaveformOverlay.SegmentBand, geometry: WaveformGeometry) {
        let rect = segmentRect(for: band, geometry: geometry)
        let color = band.tag.displayColor
        color.withAlphaComponent(0.22).setFill()
        NSBezierPath(rect: rect).fill()
        color.withAlphaComponent(0.85).setStroke()
        let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        outline.lineWidth = 1.5
        outline.stroke()
    }

    private func drawSegmentLabel(_ band: WaveformOverlay.SegmentBand, geometry: WaveformGeometry) {
        let rect = segmentRect(for: band, geometry: geometry)
        let labelRect = NSRect(
            x: rect.minX + 4,
            y: bounds.height - 17,
            width: max(rect.width - 8, 0),
            height: 14
        )
        drawText("\(band.tag.label) · \(band.name)", in: labelRect, color: .labelColor)
    }

    private func levelRect(for level: WaveformOverlay.LevelSpan, geometry: WaveformGeometry) -> NSRect {
        let startX = x(forSeconds: level.range.start, geometry: geometry)
        let endX = x(forSeconds: level.range.end, geometry: geometry)
        return NSRect(
            x: min(startX, endX),
            y: 2,
            width: max(abs(endX - startX), 2),
            height: bounds.height - 4
        )
    }

    private func drawLevelRegion(_ level: WaveformOverlay.LevelSpan, geometry: WaveformGeometry) {
        let rect = levelRect(for: level, geometry: geometry)
        let color = NSColor.systemTeal
        color.withAlphaComponent(0.12).setFill()
        NSBezierPath(rect: rect).fill()
        color.withAlphaComponent(0.7).setStroke()
        let region = NSBezierPath()
        region.lineWidth = 1
        region.move(to: NSPoint(x: rect.minX, y: rect.minY))
        region.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        region.move(to: NSPoint(x: rect.maxX, y: rect.minY))
        region.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        region.stroke()
    }

    private func drawLevelBadge(_ level: WaveformOverlay.LevelSpan, geometry: WaveformGeometry) {
        let rect = levelRect(for: level, geometry: geometry)
        let label = String(format: "%+.1f dB", level.gainDB)
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let textSize = (label as NSString).size(withAttributes: [.font: font])
        let badgeWidth = textSize.width + 10
        let badgeHeight = textSize.height + 4
        let badgeX = min(
            max(rect.minX + 4, 2),
            max(bounds.width - badgeWidth - 2, 2)
        )
        let badgeRect = NSRect(
            x: badgeX,
            y: max(rect.minY + 4, 4),
            width: badgeWidth,
            height: badgeHeight
        )
        NSColor.controlBackgroundColor.withAlphaComponent(0.92).setFill()
        let badge = NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4)
        badge.fill()
        NSColor.systemTeal.withAlphaComponent(0.9).setStroke()
        badge.lineWidth = 1
        badge.stroke()
        drawText(label, in: badgeRect.insetBy(dx: 5, dy: 2), color: .labelColor, font: font)
    }

    private func drawCutZebra(_ range: TimeRange, geometry: WaveformGeometry) {
        let startX = x(forSeconds: range.start, geometry: geometry)
        let endX = x(forSeconds: range.end, geometry: geometry)
        let width = max(abs(endX - startX), 1)
        let rect = NSRect(x: min(startX, endX), y: 0, width: width, height: bounds.height)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        NSColor.systemGray.withAlphaComponent(0.38).setFill()
        NSBezierPath(rect: rect).fill()

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor.black.withAlphaComponent(isDark ? 0.45 : 0.22).setStroke()
        let stripes = NSBezierPath()
        stripes.lineWidth = 5
        let spacing: CGFloat = 12
        var stripeX = rect.minX - rect.height
        while stripeX < rect.maxX + rect.height {
            stripes.move(to: NSPoint(x: stripeX, y: 0))
            stripes.line(to: NSPoint(x: stripeX + rect.height, y: rect.height))
            stripeX += spacing
        }
        stripes.stroke()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.systemGray.withAlphaComponent(0.9).setStroke()
        let border = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
    }

    private func drawSelection(_ selection: TimeRange, geometry: WaveformGeometry) {
        let startX = x(forSeconds: selection.start, geometry: geometry)
        let endX = x(forSeconds: selection.end, geometry: geometry)
        let rect = NSRect(
            x: min(startX, endX),
            y: 0,
            width: max(abs(endX - startX), 2),
            height: bounds.height
        )
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        NSBezierPath(rect: rect).fill()
        NSColor.controlAccentColor.setStroke()
        let outline = NSBezierPath(rect: rect.insetBy(dx: 0.75, dy: 0.75))
        outline.lineWidth = 1.5
        outline.setLineDash([4, 2], count: 2, phase: 0)
        outline.stroke()
    }

    private func drawCue(_ cue: WaveformOverlay.CueMarker, geometry: WaveformGeometry) {
        let alpha: CGFloat = cue.isDimmed ? 0.35 : 1.0
        let baseColor = cue.tag?.displayColor ?? NSColor.secondaryLabelColor
        let color = baseColor.withAlphaComponent(alpha)
        let startX = x(forSeconds: cue.range.start, geometry: geometry)

        if cue.isRange {
            let endX = x(forSeconds: cue.range.end, geometry: geometry)
            let rect = NSRect(
                x: min(startX, endX),
                y: 0,
                width: max(abs(endX - startX), 2),
                height: bounds.height
            )
            baseColor.withAlphaComponent(0.1 * alpha).setFill()
            NSBezierPath(rect: rect).fill()
            color.setStroke()
            let bracket = NSBezierPath()
            bracket.lineWidth = 2
            bracket.move(to: NSPoint(x: rect.minX, y: 0))
            bracket.line(to: NSPoint(x: rect.minX, y: bounds.height))
            bracket.move(to: NSPoint(x: rect.maxX, y: 0))
            bracket.line(to: NSPoint(x: rect.maxX, y: bounds.height))
            bracket.move(to: NSPoint(x: rect.minX, y: bounds.height - 3))
            bracket.line(to: NSPoint(x: rect.maxX, y: bounds.height - 3))
            bracket.stroke()
            let labelRect = NSRect(
                x: rect.minX + 5,
                y: bounds.height - 30,
                width: min(max(rect.width - 10, 0), 180),
                height: 14
            )
            drawText(cue.text, in: labelRect, color: NSColor.labelColor.withAlphaComponent(alpha))
        } else {
            baseColor.withAlphaComponent(0.6 * alpha).setStroke()
            let line = NSBezierPath()
            line.lineWidth = 1.5
            line.move(to: NSPoint(x: startX, y: 0))
            line.line(to: NSPoint(x: startX, y: bounds.height))
            line.stroke()

            let size: CGFloat = 5
            let centerY = bounds.height - 9
            let diamond = NSBezierPath()
            diamond.move(to: NSPoint(x: startX, y: centerY + size))
            diamond.line(to: NSPoint(x: startX + size, y: centerY))
            diamond.line(to: NSPoint(x: startX, y: centerY - size))
            diamond.line(to: NSPoint(x: startX - size, y: centerY))
            diamond.close()
            color.setFill()
            diamond.fill()

            let labelRect = NSRect(
                x: min(startX + 8, max(bounds.width - 130, 2)),
                y: bounds.height - 28,
                width: 124,
                height: 14
            )
            drawText(cue.text, in: labelRect, color: NSColor.labelColor.withAlphaComponent(alpha))
        }
    }

    private func drawPlayhead(at playheadX: CGFloat) {
        guard bounds.width > 0 else { return }
        let x = min(max(playheadX, 0), bounds.width)
        NSColor.systemRed.setStroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: x, y: 0))
        line.line(to: NSPoint(x: x, y: bounds.height))
        line.lineWidth = 1.5
        line.stroke()

        let marker = NSBezierPath()
        marker.move(to: NSPoint(x: x - 4, y: bounds.height))
        marker.line(to: NSPoint(x: x + 4, y: bounds.height))
        marker.line(to: NSPoint(x: x, y: bounds.height - 6))
        marker.close()
        NSColor.systemRed.setFill()
        marker.fill()
    }

    private func normalizedX(for event: NSEvent) -> Double {
        guard bounds.width > 0 else { return 0 }
        let point = convert(event.locationInWindow, from: nil)
        let raw = (point.x - bounds.minX) / bounds.width
        guard raw.isFinite else { return 0 }
        return Double(min(max(raw, 0), 1))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    private func edgeToleranceNormalizedX() -> Double {
        bounds.width > 0 ? Double(8.0 / bounds.width) : 0
    }

    private func cursor(for mode: WaveformEditorViewModel.SelectionManipulationMode, dragging: Bool) -> NSCursor {
        switch mode {
        case .move:
            return dragging ? .closedHand : .openHand
        case .resizeStart, .resizeEnd:
            return .resizeLeftRight
        }
    }

    private func updateCursor(for event: NSEvent) {
        guard let viewModel, !viewModel.isReadOnly else {
            NSCursor.arrow.set()
            return
        }
        if let active = viewModel.activeSelectionManipulationMode {
            cursor(for: active, dragging: true).set()
            return
        }
        guard onSelectionManipulationEnded != nil,
              let mode = viewModel.hoverSelectionManipulationMode(
                  atNormalizedX: normalizedX(for: event),
                  edgeToleranceNormalizedX: edgeToleranceNormalizedX()
              ) else {
            NSCursor.arrow.set()
            return
        }
        cursor(for: mode, dragging: false).set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let viewModel, !viewModel.isReadOnly else { return }
        window?.makeFirstResponder(self)
        didDragDuringPress = false
        let x = normalizedX(for: event)
        let tolerance = bounds.width > 0 ? Double(8.0 / bounds.width) : 0
        if onSelectionManipulationEnded != nil,
           viewModel.beginSelectionManipulation(
               atNormalizedX: x,
               edgeToleranceNormalizedX: tolerance
           ) {
            if let mode = viewModel.activeSelectionManipulationMode {
                cursor(for: mode, dragging: true).set()
            }
            return
        }
        viewModel.pointerDown(atNormalizedX: x)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let viewModel, !viewModel.isReadOnly else { return }
        window?.makeFirstResponder(self)
        let x = normalizedX(for: event)
        guard let hit = viewModel.hitTest(at: CGPoint(x: x, y: 0.5)) else { return }
        onSelectHit?(hit)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let viewModel, !viewModel.isReadOnly else { return }
        didDragDuringPress = true
        let x = normalizedX(for: event)
        if viewModel.isManipulatingSelection {
            viewModel.updateSelectionManipulation(toNormalizedX: x)
            if let mode = viewModel.activeSelectionManipulationMode {
                cursor(for: mode, dragging: true).set()
            }
        } else {
            viewModel.pointerMove(toNormalizedX: x)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let viewModel, !viewModel.isReadOnly else { return }
        let x = normalizedX(for: event)
        if viewModel.isManipulatingSelection {
            viewModel.updateSelectionManipulation(toNormalizedX: x)
            let finalRange = viewModel.endSelectionManipulation()
            didDragDuringPress = false
            if let finalRange {
                onSelectionManipulationEnded?(finalRange)
            }
            updateCursor(for: event)
            return
        }
        viewModel.pointerUp(atNormalizedX: x)
        if !didDragDuringPress, let hit = viewModel.hitTest(at: CGPoint(x: x, y: 0.5)) {
            onSelectHit?(hit)
        }
        didDragDuringPress = false
    }
}
