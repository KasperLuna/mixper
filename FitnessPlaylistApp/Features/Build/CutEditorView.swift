import SwiftUI
import AppKit

/// Cut editor. The waveform is AppKit (`NSView` + `NSBezierPath`) because a
/// few thousand peak buckets redraw cheaply there and SwiftUI `Canvas` cannot
/// draw the overview + playhead as efficiently under drag. Trim/fade/crossfade
/// controls and beat-snap confirmation are SwiftUI; all state lives in
/// `CutEditorViewModel`.
struct CutEditorView: View {
    @ObservedObject var viewModel: CutEditorViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    waveformSection
                    trimSection
                    fadeSection
                    suggestionSection
                    saveSection
                }
                .padding(16)
            }
        }
        .onAppear {
            viewModel.loadWaveform()
            viewModel.loadBeats()
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.track.title).font(.headline)
                Text(viewModel.track.artist).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(spanString)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder private var waveformSection: some View {
        Group {
            switch viewModel.waveform {
            case let .available(peaks):
                WaveformOverview(peaks: peaks)
                    .frame(height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            case let .unavailable(reason):
                placeholder(reason)
            case .loading:
                placeholder("Loading waveform…")
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.secondary.opacity(0.08))
            .frame(height: 120)
            .overlay(Text(text).font(.caption).foregroundStyle(.secondary))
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
            Button {
                _ = try? viewModel.save()
            } label: {
                Label("Save cut (forks)", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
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
        }
    }

    private var spanString: String {
        let seconds = viewModel.frameToSeconds(max(viewModel.outFrame - viewModel.inFrame, 0))
        return String(format: "%.2f s", seconds)
    }
}

// MARK: - AppKit waveform

private struct WaveformOverview: NSViewRepresentable {
    let peaks: WaveformPeaks

    func makeNSView(context: Context) -> WaveformView {
        let view = WaveformView()
        view.peaks = peaks
        return view
    }

    func updateNSView(_ nsView: WaveformView, context: Context) {
        nsView.peaks = peaks
        nsView.needsDisplay = true
    }
}

private final class WaveformView: NSView {
    var peaks: WaveformPeaks?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        (NSColor.controlBackgroundColor).setFill()
        NSBezierPath(rect: dirtyRect).fill()

        let mid = bounds.midY
        NSColor.separatorColor.setStroke()
        let center = NSBezierPath()
        center.move(to: NSPoint(x: 0, y: mid))
        center.line(to: NSPoint(x: bounds.width, y: mid))
        center.lineWidth = 1
        center.stroke()

        let buckets = peaks?.bucketValues() ?? []
        guard !buckets.isEmpty else { return }
        let width = bounds.width / CGFloat(buckets.count)
        NSColor.systemTeal.setFill()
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
}
