import SwiftUI

/// Analysis review queue: the low-confidence BPM/loudness shortlist with
/// one-click ×2/÷2, manual lock and mark-no-BPM. SwiftUI `List` virtualizes;
/// corrections go through `ReviewQueueViewModel` → `ManualBPMEditStore`.
struct ReviewQueueView: View {
    @ObservedObject var viewModel: ReviewQueueViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Review queue")
                    .font(.headline)
                Text("\(viewModel.rows.count)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
            if viewModel.rows.isEmpty {
                ContentUnavailableView(
                    "Nothing to review",
                    systemImage: "checkmark.seal",
                    description: Text("Low-confidence BPM and peak-capped loudness land here.")
                )
            } else {
                List(viewModel.rows) { row in
                    ReviewRowView(row: row, viewModel: viewModel)
                }
                .listStyle(.inset)
            }
        }
    }
}

private struct ReviewRowView: View {
    let row: ReviewQueueViewModel.Row
    @ObservedObject var viewModel: ReviewQueueViewModel

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.track.title.isEmpty ? "Untitled" : row.track.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(row.track.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 4) {
                    Text(row.bpmText)
                        .font(.system(size: 12, design: .monospaced))
                    Text(row.confidenceText)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(confidenceColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(confidenceColor)
                }
                Text(row.loudnessText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            controls
        }
        .padding(.vertical, 3)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Button("÷2") { viewModel.octaveShift(id: row.id, factor: 0.5) }
                .help("Halve the effective BPM (explicit octave correction)")
            Button("×2") { viewModel.octaveShift(id: row.id, factor: 2) }
                .help("Double the effective BPM (explicit octave correction)")
            Button("Lock") {
                if let bpm = row.analysis.bpmEffective ?? row.analysis.bpmDetected {
                    viewModel.lock(id: row.id, bpm: bpm)
                }
            }
            .disabled((row.analysis.bpmEffective ?? row.analysis.bpmDetected) == nil)
            .help("Lock the displayed BPM as the effective value")
            Button("No BPM") { viewModel.markNoBPM(id: row.id) }
                .help("Mark as non-musical (warmup/voice); excluded from BPM filters")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .font(.caption)
    }

    private var confidenceColor: Color {
        switch row.analysis.bpmState {
        case .measured(.low): return .red
        case .measured(.medium): return .orange
        case .noBPM: return .gray
        case .unmeasured: return .gray
        case .measured(.high): return .green
        }
    }
}
