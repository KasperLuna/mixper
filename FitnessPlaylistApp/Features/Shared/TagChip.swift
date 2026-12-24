import SwiftUI
import AppKit

extension AnnotationTag {
    var displayColor: NSColor {
        switch self {
        case .low: return .systemBlue
        case .steady: return .systemGreen
        case .build: return .systemOrange
        case .drop: return .systemPink
        case .break: return .systemPurple
        case .other: return .systemGray
        }
    }

    var swiftUIColor: Color {
        Color(nsColor: displayColor)
    }
}

struct TagChip: View {
    let text: String
    let tag: AnnotationTag?

    init(tag: AnnotationTag) {
        self.tag = tag
        self.text = tag.label
    }

    init(text: String, tag: AnnotationTag? = nil) {
        self.tag = tag
        self.text = text
    }

    var body: some View {
        HStack(spacing: 5) {
            if let tag {
                Circle()
                    .fill(tag.swiftUIColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill((tag?.swiftUIColor ?? Color.secondary).opacity(0.18))
        )
        .overlay(
            Capsule()
                .stroke((tag?.swiftUIColor ?? Color.secondary).opacity(0.55), lineWidth: 0.75)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        if let tag, text != tag.label {
            return "\(tag.label): \(text)"
        }
        return text
    }
}
