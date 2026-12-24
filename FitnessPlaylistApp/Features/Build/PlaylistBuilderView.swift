import SwiftUI
import AppKit

/// Playlist builder sequence pane. SwiftUI `List` handles virtualization and
/// row reordering (`.onMove`); AppKit is used only for the system `NSColor`
/// background tokens and Show in Finder. Blocks, target-duration overrun,
/// class notes and the Go Live preflight are all driven by
/// `PlaylistBuilderViewModel` so the view stays thin.
struct PlaylistBuilderView: View {
    @ObservedObject var viewModel: PlaylistBuilderViewModel
    /// Library catalog the parent supplies so a Block can be populated with a
    /// track (`PlaylistBuilderView` does not own the library). Empty disables
    /// the per-Block "Add track" menu.
    var availableTracks: [Track] = []
    var selectedItemID: UUID? = nil
    var onSelectTrack: (PlaylistEntry?) -> Void = { _ in }
    var onEditCut: ((PlaylistEntry) -> Void)? = nil
    var onGoLive: ([ResolvedItem]) -> Void = { _ in }
    /// Shell hooks so removals and undo can prompt before a dirty cut draft is
    /// discarded with the selected song. Nil falls back to direct mutation.
    var onRemoveItems: (([UUID]) -> Void)? = nil
    var onUndo: (() -> Void)? = nil

    @State private var showingBlockSheet = false
    @State private var blockName = "Block"
    @State private var blockDuration = "60"
    @State private var reviewQueue: ReviewQueueViewModel?
    @State private var notesExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            itemList
            Divider()
            notesSection
        }
        .sheet(isPresented: $showingBlockSheet) { blockSheet }
        .sheet(isPresented: Binding(
            get: { reviewQueue != nil },
            set: { if !$0 { reviewQueue = nil } }
        )) {
            if let reviewQueue {
                ReviewQueueView(viewModel: reviewQueue)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        let preflight = viewModel.preflight()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.playlist.name)
                        .font(.headline)
                    HStack(spacing: 6) {
                        Text(timeString(viewModel.computedDurationSeconds) + " programmed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if viewModel.hasOverrun {
                            Label(
                                "Over target by " + timeString(viewModel.computedDurationSeconds - (viewModel.targetDurationSeconds ?? 0)),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        }
                    }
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
                    .accessibilityLabel("Target duration in seconds")
                    Text("s").font(.caption).foregroundStyle(.secondary)
                }
            }
            preflightRow(preflight)
            HStack(spacing: 8) {
                Button {
                    blockName = "Block"
                    blockDuration = "60"
                    showingBlockSheet = true
                } label: {
                    Label("Add Block", systemImage: "square.stack.3d.up")
                }
                .accessibilityLabel("Add Block")
                Button {
                    if let onUndo {
                        onUndo()
                    } else {
                        _ = try? viewModel.undo()
                    }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .keyboardShortcut("z", modifiers: .command)
                .accessibilityLabel("Undo last playlist change")
                Button {
                    reviewQueue = viewModel.makeReviewQueueViewModel()
                } label: {
                    Label("Review queue", systemImage: "checklist")
                }
                .accessibilityLabel("Open review queue")
                Spacer()
                Button {
                    if let program = viewModel.makeLiveProgram() { onGoLive(program) }
                } label: {
                    Label("Go Live", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!preflight.canGoLive)
                .accessibilityLabel("Go Live")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func preflightRow(_ preflight: PlaylistBuilderViewModel.GoLivePreflight) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preflight.canGoLive ? "Go Live check: ready to run" : "Go Live blocked: \(preflight.names.joined(separator: ", "))")
    }

    // MARK: - Sequence list

    private var itemList: some View {
        List {
            ForEach(viewModel.topLevelEntries, id: \.item.id) { entry in
                BuilderRow(
                    entry: entry,
                    viewModel: viewModel,
                    availableTracks: availableTracks,
                    selectedItemID: selectedItemID,
                    onSelectTrack: onSelectTrack,
                    onEditCut: onEditCut
                )
            }
            .onMove(perform: move)
            .onDelete(perform: delete)
        }
        .listStyle(.inset)
    }

    // MARK: - Class notes

    private var notesSection: some View {
        DisclosureGroup(isExpanded: $notesExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                TextEditor(text: $viewModel.notes)
                    .font(.system(size: 12))
                    .frame(minHeight: 100)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
                    .accessibilityLabel("Class notes")
                HStack {
                    Spacer()
                    Button("Save") {
                        try? viewModel.updateNotes(viewModel.notes)
                    }
                    .accessibilityLabel("Save class notes")
                }
            }
            .padding(.top, 6)
        } label: {
            Label("Class notes", systemImage: "note.text")
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Sheet

    private var blockSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Block").font(.headline)
            TextField("Name", text: $blockName)
                .accessibilityLabel("Block name")
            TextField("Duration (seconds)", text: $blockDuration)
                .accessibilityLabel("Block duration in seconds")
            HStack {
                Spacer()
                Button("Cancel") { showingBlockSheet = false }
                Button("Add") {
                    if let duration = Double(blockDuration), duration > 0 {
                        try? viewModel.addSegment(name: blockName, durationSeconds: duration)
                    }
                    showingBlockSheet = false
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
        let ids = offsets.compactMap { index in
            index < top.count ? top[index].item.id : nil
        }
        guard !ids.isEmpty else { return }
        if let onRemoveItems {
            onRemoveItems(ids)
        } else {
            for id in ids {
                try? viewModel.removeItem(id: id)
            }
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
    let selectedItemID: UUID?
    let onSelectTrack: (PlaylistEntry?) -> Void
    let onEditCut: ((PlaylistEntry) -> Void)?

    var body: some View {
        switch entry.item.kind {
        case .track:
            trackRow
        case let .segment(_, name, duration, _):
            segmentRow(name: name, duration: duration)
        }
    }

    // MARK: - Track row

    private var trackRow: some View {
        let isSelected = selectedItemID == entry.item.id
        return HStack(spacing: 10) {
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
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelectTrack(entry) }
        .contextMenu { trackContextMenu(for: entry) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(detail), \(timeString(itemDuration))")
        .accessibilityAction { onSelectTrack(entry) }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Block row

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
                .accessibilityLabel("Block duration in seconds")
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
                    .help("Add a library track inside this Block")
                    .accessibilityLabel("Add a library track inside \(name)")
                }
            }
            let children = viewModel.children(of: entry.item.id)
            ForEach(children, id: \.item.id) { child in
                childRow(child, blockName: name)
            }
            if children.isEmpty {
                Text("Silence — no tracks inside this Block")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 22)
            }
        }
        .padding(.vertical, 2)
    }

    private func childRow(_ child: PlaylistEntry, blockName: String) -> some View {
        let isSelected = selectedItemID == child.item.id
        let childTitle = child.track?.title.isEmpty == false ? child.track!.title : "Track"
        return HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            VStack(alignment: .leading, spacing: 0) {
                Text(childTitle)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                if let artist = child.track?.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(timeString(itemDuration(child)))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 22)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelectTrack(child) }
        .contextMenu { trackContextMenu(for: child) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(childTitle) in \(blockName), \(timeString(itemDuration(child)))")
        .accessibilityAction { onSelectTrack(child) }
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private func trackContextMenu(for entry: PlaylistEntry) -> some View {
        if let track = entry.track, TrackFileAccess.canReveal(track) {
            Button("Show in Finder") {
                TrackFileAccess.reveal(track)
            }
        } else {
            Button("File missing") {}
                .disabled(true)
        }
        if case .track = entry.item.kind {
            Button("Edit Cut…") {
                if let onEditCut {
                    onEditCut(entry)
                } else {
                    onSelectTrack(entry)
                }
            }
        }
    }

    // MARK: - Helpers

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
        itemDuration(entry)
    }

    private func itemDuration(_ entry: PlaylistEntry) -> Double {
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
