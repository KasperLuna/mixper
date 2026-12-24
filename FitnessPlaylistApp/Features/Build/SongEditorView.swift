import SwiftUI
import AppKit

/// Collects synchronous draft-commit closures for the song editor so the shell
/// can flush in-progress detail and cue edits before changing selection or
/// running a destructive action. Prevents a delayed focus-loss callback from
/// writing an old song's draft into the newly selected item.
@MainActor
final class SongEditorDraftCoordinator {
    private var handlers: [UUID: () -> Void] = [:]
    private var detailHandler: (() -> Void)?
    private(set) var suppressesCommits = false

    nonisolated init() {}

    func register(id: UUID, commit: @escaping () -> Void) {
        handlers[id] = commit
    }

    func unregister(id: UUID) {
        handlers.removeValue(forKey: id)
    }

    func registerDetailCommit(_ commit: @escaping () -> Void) {
        detailHandler = commit
    }

    func unregisterDetailCommit() {
        detailHandler = nil
    }

    /// Runs `body` with draft commits suppressed so a destructive undo prompt
    /// cannot flush focus-loss drafts into the undo stack ahead of the undo.
    func withSuppressedCommits<T>(_ body: () -> T) -> T {
        let previous = suppressesCommits
        suppressesCommits = true
        defer { suppressesCommits = previous }
        return body()
    }

    /// Commits every registered detail and cue row draft synchronously, on the
    /// main actor, before the caller moves selection or mutates the playlist.
    func commitPendingEdits() {
        guard !suppressesCommits else { return }
        detailHandler?()
        for handler in handlers.values {
            handler()
        }
    }
}

/// Song editor pane: song details, mode switch, waveform surface, cue list and
/// trim controls. State lives in `SongEditorViewModel` (cue drafts, pending
/// range, selection guard) and `CutEditorViewModel` (trim/fade drafts).
struct SongEditorView: View {
    @ObservedObject var viewModel: SongEditorViewModel
    @ObservedObject var builder: PlaylistBuilderViewModel
    let coordinator: SongEditorDraftCoordinator

    @FocusState private var focusedField: DetailField?
    @FocusState private var focusedNoteSectionID: UUID?

    private enum DetailField: Hashable {
        case title
        case subtitle
        case brief
    }

    init(
        viewModel: SongEditorViewModel,
        builder: PlaylistBuilderViewModel,
        coordinator: SongEditorDraftCoordinator = SongEditorDraftCoordinator()
    ) {
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self._builder = ObservedObject(wrappedValue: builder)
        self.coordinator = coordinator
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if builder.selectedTrackEntry != nil {
                content
            } else {
                emptyState
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .onAppear {
            viewModel.reloadFromBuilder()
            coordinator.registerDetailCommit { [self] in
                self.commitDetailsIfNeeded()
            }
        }
        .onDisappear {
            coordinator.unregisterDetailCommit()
        }
        .onChange(of: builder.selectedTrackItemID) { _, _ in
            viewModel.reloadFromBuilder()
        }
        .onChange(of: focusedNoteSectionID) { _, newValue in
            if newValue != nil {
                viewModel.cancelPendingRange()
            }
        }
        .onExitCommand {
            viewModel.cancelPendingRange()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Text(songHeaderTitle)
                .font(.headline)
                .lineLimit(1)
                .help(songHeaderTitle)
                .accessibilityLabel("Song title: \(songHeaderTitle)")
                .onTapGesture { viewModel.cancelPendingRange() }
            if let track = builder.selectedTrackEntry?.track {
                Text(TrackFileAccess.location(for: track).label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .onTapGesture { viewModel.cancelPendingRange() }
                Spacer()
                revealButton(for: track)
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// Persisted override first, then track metadata; empty state keeps "Song".
    private var songHeaderTitle: String {
        guard let entry = builder.selectedTrackEntry else { return "Song" }
        if let override = builder.detail(for: entry.item.id).titleOverride,
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return override
        }
        if let title = entry.track?.title, !title.isEmpty {
            return title
        }
        return "Untitled track"
    }

    private func revealButton(for track: Track) -> some View {
        let canReveal = TrackFileAccess.canReveal(track)
        return Button {
            viewModel.cancelPendingRange()
            TrackFileAccess.reveal(track)
        } label: {
            Label(
                canReveal ? "Show in Finder" : "File missing",
                systemImage: canReveal ? "folder" : "questionmark.folder"
            )
        }
        .disabled(!canReveal)
        .accessibilityLabel(
            canReveal
                ? "Show \(track.title.isEmpty ? "track" : track.title) in Finder"
                : "File missing for \(track.title.isEmpty ? "track" : track.title)"
        )
    }

    // MARK: - Content

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                detailSection
                modePicker
                waveformSection
                if let error = viewModel.lastError, !isShownByTrimForm(error) {
                    Label(error, systemImage: "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Error: \(error)")
                        .onTapGesture { viewModel.cancelPendingRange() }
                }
                switch viewModel.mode {
                case .cues:
                    cuesSection
                case .trim:
                    trimSection
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onTapGesture { viewModel.cancelPendingRange() }
        }
    }

    private func isShownByTrimForm(_ error: String) -> Bool {
        viewModel.mode == .trim && viewModel.cutEditor?.lastError == error
    }

    private var detailSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Song details")
                .font(.subheadline.weight(.semibold))
            TextField("Title override", text: $viewModel.titleOverride)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .title)
                .onSubmit { commitDetailsIfNeeded() }
                .accessibilityLabel("Title override")
            TextField("Subtitle", text: $viewModel.subtitle)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .subtitle)
                .onSubmit { commitDetailsIfNeeded() }
                .accessibilityLabel("Subtitle")
            TextField("Brief", text: $viewModel.brief, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .brief)
                .onSubmit { commitDetailsIfNeeded() }
                .accessibilityLabel("Brief")
        }
        .contentShape(Rectangle())
        .onTapGesture { viewModel.cancelPendingRange() }
        .onChange(of: focusedField) { oldValue, newValue in
            if newValue != nil, newValue != oldValue {
                viewModel.cancelPendingRange()
            }
            guard oldValue != nil, newValue != oldValue else { return }
            commitDetailsIfNeeded()
        }
    }

    private func commitDetailsIfNeeded() {
        guard !coordinator.suppressesCommits else { return }
        guard let itemID = builder.selectedTrackEntry?.item.id else { return }
        let persisted = builder.detail(for: itemID)
        guard viewModel.titleOverride != (persisted.titleOverride ?? "")
            || persisted.subtitle != viewModel.subtitle
            || persisted.brief != viewModel.brief else { return }
        try? viewModel.commitDetail(itemID: itemID)
    }

    private var modePicker: some View {
        Picker("Editor mode", selection: $viewModel.mode) {
            Text("Cues").tag(SongEditorViewModel.Mode.cues)
            Text("Trim & Fades").tag(SongEditorViewModel.Mode.trim)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Editor mode")
        .onChange(of: viewModel.mode) { _, _ in
            viewModel.cancelPendingRange()
        }
    }

    @ViewBuilder private var waveformSection: some View {
        if let cutEditor = viewModel.cutEditor,
           let track = builder.selectedTrackEntry?.track {
            SongWaveformSection(
                viewModel: viewModel,
                cutEditor: cutEditor,
                track: track
            )
        } else {
            waveformPlaceholder("Waveform unavailable for this song")
                .onTapGesture { viewModel.cancelPendingRange() }
        }
    }

    private func waveformPlaceholder(_ text: String) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.secondary.opacity(0.08))
            .frame(height: 150)
            .overlay(
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(8)
            )
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            .accessibilityLabel(text)
    }

    // MARK: - Cues mode

    private var cuesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cues")
                    .font(.subheadline.weight(.semibold))
                Text("Click the waveform to move the playhead. Drag across it to mark a cue range (2 s minimum), then pick a tag.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        addCueAtPlayhead()
                    } label: {
                        Label("Add cue at playhead", systemImage: "plus.circle")
                    }
                    .accessibilityLabel("Add point cue at playhead")
                    Spacer()
                    Text(String(format: "Playhead %.2f s", viewModel.playheadSeconds))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { viewModel.cancelPendingRange() }
            if let pending = viewModel.pendingRange {
                pendingTagBar(pending)
            }
            sectionList
        }
    }

    private func addCueAtPlayhead() {
        viewModel.cancelPendingRange()
        guard let created = try? viewModel.addCueAtPlayhead() else { return }
        DispatchQueue.main.async {
            focusedNoteSectionID = created.id
        }
    }

    private func pendingTagBar(_ pending: SongEditorViewModel.PendingRange) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: "Pending range %.2f–%.2f s — choose a tag", pending.startSeconds, pending.endSeconds))
                .font(.caption.weight(.semibold))
            HStack(spacing: 6) {
                ForEach(Array(CueTag.allCases.enumerated()), id: \.offset) { index, tag in
                    if index > 0 {
                        Button(tag.menuTitle) {
                            try? viewModel.commitRange(pending, tag: tag, note: "")
                        }
                        .keyboardShortcut(KeyEquivalent(Character(String(index))), modifiers: [])
                        .accessibilityLabel("Tag cue \(tag.displayName)")
                    } else {
                        Button(tag.menuTitle) {
                            try? viewModel.commitRange(pending, tag: tag, note: "")
                        }
                        .accessibilityLabel("Tag cue \(tag.displayName)")
                    }
                }
                Button("Cancel") { viewModel.cancelPendingRange() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel pending cue range")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var sectionList: some View {
        if viewModel.selectedSections.isEmpty {
            Text("No cues yet. Drag a range or add a point cue at the playhead.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .onTapGesture { viewModel.cancelPendingRange() }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(viewModel.selectedSections) { section in
                    CueSectionRow(
                        section: section,
                        coordinator: coordinator,
                        noteFocus: $focusedNoteSectionID,
                        onInteract: { viewModel.cancelPendingRange() },
                        onCommit: { start, end, tag, note in
                            do {
                                try viewModel.updateSection(
                                    itemID: section.playlistItemID,
                                    id: section.id,
                                    startSeconds: start,
                                    endSeconds: end,
                                    tag: tag,
                                    note: note
                                )
                                return true
                            } catch {
                                return false
                            }
                        },
                        onDelete: {
                            try? viewModel.deleteSection(
                                itemID: section.playlistItemID,
                                id: section.id
                            )
                        }
                    )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { viewModel.cancelPendingRange() }
        }
    }

    // MARK: - Trim & Fades mode

    @ViewBuilder private var trimSection: some View {
        if let cutEditor = viewModel.cutEditor {
            VStack(alignment: .leading, spacing: 10) {
                Text("Drag the in/out handles on the waveform or edit the frames below. Saving forks the shared cut.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                CutEditorForm(viewModel: cutEditor) {
                    try? viewModel.saveCut()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { viewModel.cancelPendingRange() }
        } else {
            Text("Cut editor unavailable for this song.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .onTapGesture { viewModel.cancelPendingRange() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("Select a song in the playlist")
                .font(.headline)
            Text("Choose a track to edit its cue sheet and trim its cut.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .contentShape(Rectangle())
        .onTapGesture { viewModel.cancelPendingRange() }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Waveform wrapper observing the cut editor

private struct SongWaveformSection: View {
    @ObservedObject var viewModel: SongEditorViewModel
    @ObservedObject var cutEditor: CutEditorViewModel
    let track: Track

    var body: some View {
        Group {
            switch cutEditor.waveform {
            case let .available(peaks):
                SongWaveformView(
                    input: input(peaks: peaks),
                    onSeek: { viewModel.setPlayhead(seconds: $0) },
                    onDragBegan: { seconds in
                        guard viewModel.mode == .cues else { return }
                        viewModel.beginRangeDrag(at: seconds)
                    },
                    onDragMoved: { seconds in
                        guard viewModel.mode == .cues else { return }
                        viewModel.updateRangeDrag(to: seconds)
                    },
                    onDragEnded: {
                        guard viewModel.mode == .cues else { return }
                        _ = viewModel.endRangeDrag()
                    },
                    onTrimInChanged: { seconds in
                        guard viewModel.mode == .trim else { return }
                        cutEditor.inFrame = cutEditor.secondsToFrame(seconds)
                    },
                    onTrimOutChanged: { seconds in
                        guard viewModel.mode == .trim else { return }
                        cutEditor.outFrame = cutEditor.secondsToFrame(seconds)
                    }
                )
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
                .accessibilityLabel("Song waveform editor for \(track.title.isEmpty ? "track" : track.title)")
            case let .unavailable(reason):
                placeholder(reason)
            case .loading:
                placeholder("Loading waveform…")
            }
        }
    }

    private func input(peaks: WaveformPeaks) -> SongWaveformView.Input {
        let duration: Double
        if track.sampleRate > 0 {
            duration = Double(track.durationFrames) / track.sampleRate
        } else {
            duration = 0
        }
        return SongWaveformView.Input(
            peaks: peaks,
            duration: duration,
            sections: viewModel.selectedSections,
            pendingRange: viewModel.pendingRange,
            playhead: viewModel.playheadSeconds,
            mode: viewModel.mode,
            cutInSeconds: cutEditor.frameToSeconds(cutEditor.inFrame),
            cutOutSeconds: cutEditor.frameToSeconds(cutEditor.outFrame)
        )
    }

    private func placeholder(_ text: String) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.secondary.opacity(0.08))
            .frame(height: 150)
            .overlay(
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(8)
            )
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
            .accessibilityLabel(text)
    }
}

// MARK: - Cue section row

/// Editable text backing for one cue row. Start/end text is displayed rounded
/// to milliseconds; an untouched field reuses the exact stored Double so a
/// note/tag focus-loss commit cannot rewrite fractional bounds.
struct CueSectionEditorDraft: Equatable {
    struct Values: Equatable {
        var startSeconds: Double
        var endSeconds: Double?
        var tag: CueTag
        var note: String
    }

    var startText: String
    var endText: String
    var tag: CueTag
    var note: String
    var baseline: Values

    init(section: SongSection) {
        baseline = Values(
            startSeconds: section.startSeconds,
            endSeconds: section.endSeconds,
            tag: section.tag,
            note: section.note
        )
        startText = Self.format(section.startSeconds)
        endText = section.endSeconds.map(Self.format) ?? ""
        tag = section.tag
        note = section.note
    }

    func resolvedValues() -> Values? {
        let trimmedStart = startText.trimmingCharacters(in: .whitespacesAndNewlines)
        let start: Double
        if trimmedStart == Self.format(baseline.startSeconds) {
            start = baseline.startSeconds
        } else if let parsedStart = Double(trimmedStart) {
            start = parsedStart
        } else {
            return nil
        }

        let trimmedEnd = endText.trimmingCharacters(in: .whitespacesAndNewlines)
        let baselineEndText = baseline.endSeconds.map(Self.format) ?? ""
        let end: Double?
        if trimmedEnd == baselineEndText {
            end = baseline.endSeconds
        } else if trimmedEnd.isEmpty {
            end = nil
        } else if let parsedEnd = Double(trimmedEnd) {
            end = parsedEnd
        } else {
            return nil
        }

        return Values(
            startSeconds: start,
            endSeconds: end,
            tag: tag,
            note: note
        )
    }

    /// Values that differ from the committed baseline, or nil when nothing
    /// changed (including unchanged rounded start/end text).
    func pendingValues() -> Values? {
        guard let values = resolvedValues(), values != baseline else { return nil }
        return values
    }

    static func format(_ seconds: Double) -> String {
        String(format: "%.3f", seconds)
    }
}

private struct CueSectionRow: View {
    let section: SongSection
    let coordinator: SongEditorDraftCoordinator
    var noteFocus: FocusState<UUID?>.Binding
    var onInteract: () -> Void
    var onCommit: (Double, Double?, CueTag, String) -> Bool
    var onDelete: () -> Void

    private enum Field: Hashable {
        case start
        case end
    }

    @FocusState private var focusedField: Field?
    @State private var draft: CueSectionEditorDraft

    init(
        section: SongSection,
        coordinator: SongEditorDraftCoordinator,
        noteFocus: FocusState<UUID?>.Binding,
        onInteract: @escaping () -> Void,
        onCommit: @escaping (Double, Double?, CueTag, String) -> Bool,
        onDelete: @escaping () -> Void
    ) {
        self.section = section
        self.coordinator = coordinator
        self.noteFocus = noteFocus
        self.onInteract = onInteract
        self.onCommit = onCommit
        self.onDelete = onDelete
        _draft = State(initialValue: CueSectionEditorDraft(section: section))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Start").font(.caption).foregroundStyle(.secondary)
                TextField("Start (s)", text: $draft.startText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    .font(.system(size: 11, design: .monospaced))
                    .focused($focusedField, equals: .start)
                    .onSubmit { commit() }
                    .accessibilityLabel("Cue start seconds")
                Text("End").font(.caption).foregroundStyle(.secondary)
                TextField("End (s)", text: $draft.endText, prompt: Text("Point"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    .font(.system(size: 11, design: .monospaced))
                    .focused($focusedField, equals: .end)
                    .onSubmit { commit() }
                    .accessibilityLabel("Cue end seconds, blank for a point cue")
                Picker("Tag", selection: $draft.tag) {
                    ForEach(CueTag.allCases, id: \.rawValue) { tag in
                        Text(tag.menuTitle).tag(tag)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
                .accessibilityLabel("Cue tag")
                .onChange(of: draft.tag) { _, _ in
                    onInteract()
                    commit()
                }
                Circle()
                    .fill(draft.tag.swiftUIColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                Button(role: .destructive) {
                    onInteract()
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete cue")
                .accessibilityLabel("Delete \(draft.tag.displayName) cue at \(draft.startText) seconds")
            }
            TextField("Cue note", text: $draft.note, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .focused(noteFocus, equals: section.id)
                .onSubmit { commit() }
                .accessibilityLabel("Cue note")
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.6))
        )
        .contentShape(Rectangle())
        .onTapGesture { onInteract() }
        .onAppear {
            coordinator.register(id: section.id) { [self] in
                self.commit()
            }
        }
        .onDisappear {
            coordinator.unregister(id: section.id)
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if newValue != nil, newValue != oldValue {
                onInteract()
            }
            guard oldValue != nil, newValue != oldValue else { return }
            commit()
        }
        .onChange(of: noteFocus.wrappedValue) { oldValue, newValue in
            if newValue == section.id {
                onInteract()
            }
            if oldValue == section.id, newValue != section.id {
                commit()
            }
        }
        .onChange(of: section) { _, newSection in
            load(newSection)
        }
    }

    private func load(_ section: SongSection) {
        draft = CueSectionEditorDraft(section: section)
    }

    private func commit() {
        guard !coordinator.suppressesCommits else { return }
        guard let values = draft.pendingValues() else { return }
        if onCommit(values.startSeconds, values.endSeconds, values.tag, values.note) {
            draft.baseline = values
        }
    }
}
