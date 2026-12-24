import SwiftUI

/// Trim/fade/crossfade controls and beat-snap confirmation for the cut editor.
/// No header or waveform: `SongEditorView` supplies both. All state lives in
/// `CutEditorViewModel`; saving goes through `onSave` so the parent can refresh
/// the builder after the fork.
struct CutEditorForm: View {
    @ObservedObject var viewModel: CutEditorViewModel
    var onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            trimSection
            fadeSection
            suggestionSection
            saveSection
        }
    }

    private var trimSection: some View {
        controlGroup("Trim", systemImage: "scissors") {
            numberRow("In (frame)", value: $viewModel.inFrame)
            numberRow("Out (frame)", value: $viewModel.outFrame)
            HStack(spacing: 8) {
                Button("Snap in to downbeat") {
                    _ = viewModel.suggestTrimSnap(atFrame: viewModel.inFrame, edge: .trimIn)
                }
                Button("Snap out to downbeat") {
                    _ = viewModel.suggestTrimSnap(atFrame: viewModel.outFrame, edge: .trimOut)
                }
            }
            .font(.caption)
            .disabled(viewModel.beats.isEmpty)
        }
    }

    private var fadeSection: some View {
        controlGroup("Fades & transition", systemImage: "waveform.path") {
            numberRow("Fade in (s)", value: $viewModel.fadeInSeconds)
            numberRow("Fade out (s)", value: $viewModel.fadeOutSeconds)
            numberRow("Crossfade out (s)", value: $viewModel.transitionOutSeconds)
            Button("Quantize crossfade to beats") {
                _ = viewModel.suggestCrossfadeQuantized(seconds: viewModel.transitionOutSeconds)
            }
            .font(.caption)
            .disabled(viewModel.beats.isEmpty)
        }
    }

    @ViewBuilder private var suggestionSection: some View {
        if let suggestion = viewModel.pendingTrimSnap {
            suggestionCard(
                "Snap \(suggestion.edge == .trimIn ? "in" : "out") to \(String(format: "%.3f", suggestion.seconds)) s?"
            ) {
                viewModel.confirmTrimSnap()
            }
        }
        if let quantized = viewModel.pendingCrossfadeSeconds {
            suggestionCard("Quantized crossfade: \(String(format: "%.3f", quantized)) s?") {
                viewModel.confirmCrossfadeQuantization()
            }
        }
    }

    private func suggestionCard(_ text: String, confirm: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "sparkles").foregroundStyle(.blue)
            Text(text).font(.caption)
            Spacer()
            Button("Apply", action: confirm).font(.caption)
            Button("Dismiss") { viewModel.dismissSuggestion() }.font(.caption)
        }
        .padding(10)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var saveSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = viewModel.lastError {
                Label(error, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: onSave) {
                Label("Save cut (forks)", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityLabel("Save cut (forks shared cut)")
        }
    }

    private func controlGroup<Content: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
            content()
        }
    }

    private func numberRow(_ title: String, value: Binding<Int64>) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            TextField(title, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 100)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }

    private func numberRow(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            TextField(title, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 100)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }
}
