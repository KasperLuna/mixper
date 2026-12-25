import SwiftUI
import AppKit

enum WorkspaceResizeAxis {
    case height
    case width
}

struct WorkspaceResizeHandle: View {
    let axis: WorkspaceResizeAxis
    let value: CGFloat
    let range: ClosedRange<CGFloat>
    let onChanged: (CGFloat) -> Void

    @State private var dragStartValue: CGFloat?
    @State private var isHovering = false

    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(Color.secondary.opacity(isHovering ? 0.65 : 0.32))
                .frame(
                    width: axis == .width ? 3 : 36,
                    height: axis == .height ? 3 : 36
                )
        }
        .frame(
            width: axis == .width ? 8 : nil,
            height: axis == .height ? 8 : nil
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                switch axis {
                case .height: NSCursor.resizeUpDown.push()
                case .width: NSCursor.resizeLeftRight.push()
                }
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { gesture in
                    if dragStartValue == nil {
                        dragStartValue = value
                    }
                    let base = dragStartValue ?? value
                    let delta = axis == .width
                        ? gesture.translation.width
                        : gesture.translation.height
                    let proposed = min(max(base + delta, range.lowerBound), range.upperBound)
                    onChanged(proposed)
                }
                .onEnded { _ in
                    dragStartValue = nil
                }
        )
        .accessibilityElement()
        .accessibilityLabel(axis == .width ? "Resize tracklist sidebar" : "Resize top area")
        .accessibilityValue("\(Int(value.rounded())) points")
        .accessibilityAdjustableAction { direction in
            let step: CGFloat = 10
            let proposed = direction == .increment ? value + step : value - step
            onChanged(min(max(proposed, range.lowerBound), range.upperBound))
        }
    }
}

struct WorkspaceTopBand<Content: View>: View {
    @Binding var height: CGFloat
    let range: ClosedRange<CGFloat>
    let background: Color
    let content: Content

    init(
        height: Binding<CGFloat>,
        range: ClosedRange<CGFloat> = WorkspaceLayoutStore.topBandHeightRange,
        background: Color,
        @ViewBuilder content: () -> Content
    ) {
        self._height = height
        self.range = range
        self.background = background
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(background)
            .frame(height: height)
            .overlay(alignment: .bottom) {
                WorkspaceResizeHandle(axis: .height, value: height, range: range) { newValue in
                    height = newValue
                }
            }
            .zIndex(2)
    }
}
