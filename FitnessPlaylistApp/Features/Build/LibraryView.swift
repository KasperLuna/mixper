import SwiftUI
import AppKit

/// Dense, keyboard-first library browser. SwiftUI `List` provides row
/// virtualization for a 10⁴+ library; the only AppKit here is artwork loading
/// (`NSImage(contentsOf:)`) because SwiftUI has no synchronous local-image
/// initializer. All filtering logic lives in `LibraryViewModel`.
struct LibraryView: View {
    @ObservedObject var viewModel: LibraryViewModel
    var onAdd: (Track) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            List {
                if viewModel.targetBPM != nil {
                    Section("In band") {
                        ForEach(viewModel.bandMatchedRows()) { row in
                            LibraryRowView(
                                row: row,
                                match: viewModel.matchKind(for: row),
                                errorText: viewModel.errorMessages[row.id],
                                onAdd: onAdd
                            )
                        }
                    }
                    let unmeasured = viewModel.unmeasuredRows()
                    if !unmeasured.isEmpty {
                        Section("Unmeasured / no BPM") {
                            ForEach(unmeasured) { row in
                                LibraryRowView(
                                    row: row,
                                    match: nil,
                                    errorText: viewModel.errorMessages[row.id],
                                    onAdd: onAdd
                                )
                            }
                        }
                    }
                } else {
                    ForEach(viewModel.visibleRows()) { row in
                        LibraryRowView(
                            row: row,
                            match: nil,
                            errorText: viewModel.errorMessages[row.id],
                            onAdd: onAdd
                        )
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search title, artist or album", text: $viewModel.searchText)
                .textFieldStyle(.plain)
            Divider().frame(height: 18)
            Toggle(isOn: Binding(
                get: { viewModel.targetBPM != nil },
                set: { viewModel.targetBPM = $0 ? 128 : nil }
            )) {
                Text("BPM band")
                    .font(.caption.weight(.semibold))
            }
            .toggleStyle(.switch)
            .labelsHidden()
            TextField(
                "128",
                value: Binding(
                    get: { viewModel.targetBPM ?? 128 },
                    set: { viewModel.targetBPM = $0 }
                ),
                format: .number
            )
            .frame(width: 56)
            .disabled(viewModel.targetBPM == nil)
            Text("±")
                .foregroundStyle(.secondary)
            TextField(
                "2",
                value: $viewModel.tolerance,
                format: .number
            )
            .frame(width: 40)
            .disabled(viewModel.targetBPM == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

private struct LibraryRowView: View {
    let row: LibraryViewModel.Row
    let match: BeatGrid.FixedBandMatch?
    let errorText: String?
    let onAdd: (Track) -> Void

    var body: some View {
        HStack(spacing: 10) {
            artwork
            VStack(alignment: .leading, spacing: 1) {
                Text(row.track.title.isEmpty ? "Untitled" : row.track.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            bpmBadge
            loudnessBadge
            Button {
                onAdd(row.track)
            } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.borderless)
            .help("Add to playlist")
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Add to playlist") { onAdd(row.track) }
            if TrackFileAccess.canReveal(row.track) {
                Button("Show in Finder") { TrackFileAccess.reveal(row.track) }
            } else {
                Button("File missing") {}
                    .disabled(true)
            }
        }
    }

    private var subtitle: String {
        [row.track.artist, row.track.album ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " — ")
    }

    @ViewBuilder private var artwork: some View {
        if let url = row.artworkURL, let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: 30, height: 30)
                .overlay(Image(systemName: "music.note").font(.system(size: 11)))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var bpmBadge: some View {
        if row.analysis == nil, let errorText {
            badge("Analysis failed: \(errorText)", color: .red)
        } else if let analysis = row.analysis {
            switch analysis.bpmState {
            case .noBPM:
                badge("no BPM", color: .gray)
            case .unmeasured:
                badge("unmeasured", color: .gray)
            case .measured:
                if let value = analysis.bpmEffective ?? analysis.bpmDetected {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(confidenceColor(analysis.bpmState))
                            .frame(width: 6, height: 6)
                            .help("BPM confidence")
                        Text(String(format: "%.1f", value))
                            .font(.system(size: 11, design: .monospaced))
                        if let match {
                            Text(matchLabel(match))
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(matchColor(match).opacity(0.16), in: Capsule())
                                .foregroundStyle(matchColor(match))
                        }
                    }
                } else {
                    badge("unmeasured", color: .gray)
                }
            }
        } else {
            badge("analyzing…", color: .orange)
        }
    }

    @ViewBuilder private var loudnessBadge: some View {
        if let analysis = row.analysis, let lufs = analysis.integratedLUFS {
            HStack(spacing: 3) {
                Text(String(format: "%.1f LUFS", lufs))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                if analysis.peakLimited {
                    Text("capped")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func matchLabel(_ match: BeatGrid.FixedBandMatch) -> String {
        switch match {
        case .exact: return "EXACT"
        case .halved: return "÷2"
        case .doubled: return "×2"
        }
    }

    private func matchColor(_ match: BeatGrid.FixedBandMatch) -> Color {
        switch match {
        case .exact: return .green
        case .halved, .doubled: return .orange
        }
    }

    private func confidenceColor(_ state: BPMState) -> Color {
        switch state {
        case .measured(.high): return .green
        case .measured(.medium): return .orange
        case .measured(.low): return .red
        case .noBPM, .unmeasured: return .gray
        }
    }
}
