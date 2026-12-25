import SwiftUI
import AppKit

struct SharedWaveformPanel: View {
    @ObservedObject var editor: WaveformEditorViewModel
    var isInteractive: Bool
    var placeholderText: String? = nil
    var unavailableMessage: String? = nil
    var onSelectHit: ((WaveformHit) -> Void)? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.22))

            if let unavailableMessage {
                VStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(unavailableMessage)
                        .font(.callout.weight(.semibold))
                    Text("Waveform not shown")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            } else if editor.track == nil {
                VStack(spacing: 4) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(placeholderText ?? "Waveform")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            } else {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        WaveformEditorView(
                            viewModel: editor,
                            onSelectHit: isInteractive ? onSelectHit : nil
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
        VStack(spacing: 4) {
            ProgressView()
                .controlSize(.small)
            Text("Waveform pending")
                .font(.callout.weight(.semibold))
            Text("Annotation actions are disabled until analysis finishes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Waveform pending analysis. Annotation actions disabled.")
    }
}
