import SwiftUI
import AppKit

/// Playlist builder. SwiftUI `List` handles virtualization and row reordering
/// (`.onMove`); AppKit is used only for the system `NSColor` background tokens.
/// Segment resize, target-duration overrun, notes and the Go Live preflight are
/// all driven by `PlaylistBuilderViewModel` so the view stays thin.
struct PlaylistBuilderView: View {
    @ObservedObject var viewModel: PlaylistBuilderViewModel
    /// Library catalog the parent supplies so a segment can be populated with a
    /// track (`PlaylistBuilderView` does not own the library). Empty disables
    /// the per-segment "Add track" menu.
    var availableTracks: [Track] = []
    var onGoLive: ([ResolvedItem]) -> Void = { _ in }

    @State private var showingSegmentSheet = false
    @State private var segmentName = "Block"
    @State private var segmentDuration = "60"
    @State private var cutEditor: CutEditorViewModel?
    @State private var reviewQueue: ReviewQueueViewModel?

    var body: some View {
        HSplitView {
            itemList
                .frame(minWidth: 340)
            inspector
                .frame(minWidth: 300, idealWidth: 340, maxWidth: 460)
        }
        .sheet(isPresented: $showingSegmentSheet) { segmentSheet }
        .sheet(
            isPresented: Binding(
                get: { cutEditor != nil },
                set: { if !$0 { cutEditor = nil } }
            ),
            onDismiss: { try? viewModel.refresh() }
        ) {
            if let cutEditor {
                CutEditorView(viewModel: cutEditor)
            }
        }
        .sheet(isPresented: Binding(
            get: { reviewQueue != nil },
            set: { if !$0 { reviewQueue = nil } }
        )) {
            if let reviewQueue {
                ReviewQueueView(viewModel: reviewQueue)
            }
        }
    }

    // MARK: - Item list

    private var itemList: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List {
                ForEach(viewModel.topLevelEntries, id: \.item.id) { entry in
                    BuilderRow(entry: entry, viewModel: viewModel, availableTracks: availableTracks)
                        .contextMenu {
                            if case .track = entry.item.kind {
                                Button("Edit Cut…") {
                                    cutEditor = viewModel.makeCutEditorViewModel(for: entry)
                                }
                            }
                        }
                }
                .onMove(perform: move)
                .onDelete(perform: delete)
            }
            .listStyle(.inset)
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        segmentDuration = "60"
                        segmentName = "Block"
                        showingSegmentSheet = true
                    } label: {
                        Label("Add segment", systemImage: "square.stack.3d.up")
                    }
                    Button {
                        _ = try? viewModel.undo()
                    } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                    }
                    .keyboardShortcut("z", modifiers: .command)
                    Button {
                        reviewQueue = viewModel.makeReviewQueueViewModel()
                    } label: {
                        Label("Review queue", systemImage: "checklist")
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.playlist.name)
                    .font(.headline)
                Text(timeString(viewModel.computedDurationSeconds) + " programmed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 4) {
                Text("Target")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(
                    "mm:ss",
                    value: Binding(
                        get: { viewModel.targetDurationSeconds ?? 0 },
                        set: { viewModel.targetDurationSeconds = $0 > 0 ? $0 : nil }
                    ),
                    format: .number
                )
                .frame(width: 64)
                Text("s").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Inspector

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                overrunBanner
                preflightSection
                notesSection
            }
            .padding(14)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    @ViewBuilder private var overrunBanner: some View {
        if viewModel.hasOverrun {
            Label(
                "Over target by " + timeString(viewModel.computedDurationSeconds - (viewModel.targetDurationSeconds ?? 0)),
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var preflightSection: some View {
        let preflight = viewModel.preflight()
        return VStack(alignment: .leading, spacing: 8) {
            Text("Go Live check")
                .font(.subheadline.weight(.semibold))
            if preflight.canGoLive {
                Label("Ready to run", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else {
                ForEach(preflight.names, id: \.self) { name in
                    Label(name, systemImage: "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                if let program = viewModel.makeLiveProgram() { onGoLive(program) }
            } label: {
                Label("Go Live", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!preflight.canGoLive)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Class notes")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Save") { try? viewModel.updateNotes(viewModel.notes) }
                    .font(.caption)
            }
            TextEditor(text: $viewModel.notes)
                .font(.system(size: 12))
                .frame(minHeight: 140)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
        }
    }

    // MARK: - Sheet

    private var segmentSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New segment").font(.headline)
            TextField("Name", text: $segmentName)
            TextField("Duration (seconds)", text: $segmentDuration)
            HStack {
                Spacer()
                Button("Cancel") { showingSegmentSheet = false }
                Button("Add") {
                    if let duration = Double(segmentDuration), duration > 0 {
                        try? viewModel.addSegment(name: segmentName, durationSeconds: duration)
                    }
                    showingSegmentSheet = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    // MARK: - Mutations

    private func move(from source: IndexSet, to destination: Int) {
        let top = viewModel.topLevelEntries
        guard let sourceIndex = source.first, sourceIndex < top.count else { return }
        let moving = top[sourceIndex].item
        var target = destination
        if destination > sourceIndex { target -= 1 }
        target = min(max(target, 0), top.count - 1)
        let recordIndex: Int
        if target >= top.count {
            recordIndex = viewModel.entries.count
        } else {
            recordIndex = top[target].item.position
        }
        try? viewModel.moveItem(id: moving.id, to: recordIndex)
    }

    private func delete(at offsets: IndexSet) {
        let top = viewModel.topLevelEntries
        for index in offsets where index < top.count {
            try? viewModel.removeItem(id: top[index].item.id)
        }
    }

    private func timeString(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct BuilderRow: View {
    let entry: PlaylistEntry
    @ObservedObject var viewModel: PlaylistBuilderViewModel
    let availableTracks: [Track]

    var body: some View {
        switch entry.item.kind {
        case .track:
            trackRow
        case let .segment(_, name, duration, _):
            segmentRow(name: name, duration: duration)
        }
    }

    private var trackRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(timeString(itemDuration))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func segmentRow(name: String, duration: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up.fill")
                    .foregroundStyle(.blue)
                    .frame(width: 16)
                Text(name).font(.system(size: 13, weight: .semibold))
                Spacer()
                TextField(
                    "s",
                    value: Binding(
                        get: { duration },
                        set: { try? viewModel.resizeSegment(id: entry.item.id, durationSeconds: $0) }
                    ),
                    format: .number
                )
                .frame(width: 56)
                .font(.system(size: 11, design: .monospaced))
                Text("s").font(.caption).foregroundStyle(.secondary)
                if !availableTracks.isEmpty {
                    Menu {
                        ForEach(availableTracks) { track in
                            Button(track.title.isEmpty ? "Untitled" : track.title) {
                                try? viewModel.addTrack(track.id, toSegmentID: entry.item.id)
                            }
                        }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Add a library track inside this segment")
                }
            }
            let children = viewModel.children(of: entry.item.id)
            ForEach(children, id: \.item.id) { child in
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                    Text(child.track?.title ?? "Track")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.leading, 22)
            }
            if children.isEmpty {
                Text("Silence — no tracks inside this segment")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 22)
            }
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        entry.track?.title.isEmpty == false ? entry.track!.title : "Untitled track"
    }

    private var detail: String {
        guard let track = entry.track else { return "Missing track" }
        var parts = [track.artist]
        if case let .track(_, cutID, _) = entry.item.kind, cutID != nil {
            parts.append("edited cut")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var itemDuration: Double {
        guard let track = entry.track else { return 0 }
        if case let .track(_, cutID, _) = entry.item.kind,
           let cutID, let cut = viewModel.cuts[cutID] {
            return Double(cut.outFrame - cut.inFrame) / track.sampleRate
        }
        return Double(track.durationFrames) / track.sampleRate
    }

    private func timeString(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
