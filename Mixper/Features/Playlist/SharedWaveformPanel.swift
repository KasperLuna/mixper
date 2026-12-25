import SwiftUI
import AppKit

struct SharedWaveformPanel: View {
    @ObservedObject var editor: WaveformEditorViewModel
    var isInteractive: Bool
    var placeholderText: String? = nil
    var unavailableMessage: String? = nil
    var onSelectHit: ((WaveformHit) -> Void)? = nil
    var onSelectionManipulationEnded: ((TimeRange) -> Void)? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.22))

            if let unavailableMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MixperColors.warning.foreground.color)
                        .accessibilityHidden(true)
                    Text(unavailableMessage)
                        .font(.callout.weight(.semibold))
                    Text("— waveform not shown")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            } else if editor.track == nil {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(placeholderText ?? "Waveform")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            } else {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        WaveformEditorView(
                            viewModel: editor,
                            onSelectHit: isInteractive ? onSelectHit : nil,
                            onSelectionManipulationEnded: isInteractive
                                ? onSelectionManipulationEnded
                                : nil
                        )
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                        if isInteractive && !editor.isWaveformReady {
                            pendingOverlay
                                .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
                }
                .padding(5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var pendingOverlay: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
            Text("Waveform pending")
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
        .help("Annotation actions are disabled until analysis finishes.")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Waveform pending analysis. Annotation actions disabled.")
    }
}
