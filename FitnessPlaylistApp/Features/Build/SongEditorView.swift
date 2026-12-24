import SwiftUI
import AppKit

/// Song editor pane: song details, mode switch, waveform surface, cue list and
/// trim controls. State lives in `SongEditorViewModel` (cue drafts, pending
/// range, selection guard) and `CutEditorViewModel` (trim/fade drafts).
struct SongEditorView: View {
    @ObservedObject var viewModel: SongEditorViewModel
    @ObservedObject var builder: PlaylistBuilderViewModel

    @FocusState private var focusedField: DetailField?

    private enum DetailField: Hashable {
        case title
        case subtitle
        case brief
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
        .onAppear { viewModel.reloadFromBuilder() }
        .onChange(of: builder.selectedTrackItemID) { _, _ in
            viewModel.reloadFromBuilder()
        }
        .onChange(of: builder.revision) { _, _ in
            viewModel.reloadFromBuilder()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Text("Song")
                .font(.headline)
            if let track = builder.selectedTrackEntry?.track {
                Text(TrackFileAccess.location(for: track).label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    private func revealButton(for track: Track) -> some View {
        let canReveal = TrackFileAccess.canReveal(track)
        return Button {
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
                if let error = viewModel.lastError {
                    Label(error, systemImage: "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Error: \(error)")
                }
                switch viewModel.mode {
                case .cues:
                    cuesSection
                case .trim:
                    trimSection
                }
            }
            .padding(14)
        }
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
        .onChange(of: focusedField) { oldValue, newValue in
            guard oldValue != nil, newValue != oldValue else { return }
            commitDetailsIfNeeded()
        }
    }

    private func commitDetailsIfNeeded() {
        guard let itemID = builder.selectedTrackEntry?.item.id else { return }
        let persisted = builder.detail(for: itemID)
        guard viewModel.titleOverride != (persisted.titleOverride ?? "")
            || persisted.subtitle != viewModel.subtitle
            || persisted.brief != viewModel.brief else { return }
        try? viewModel.commitDetail()
    }

    private var modePicker: some View {
        Picker("Editor mode", selection: $viewModel.mode) {
            Text("Cues").tag(SongEditorViewModel.Mode.cues)
            Text("Trim").tag(SongEditorViewModel.Mode.trim)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("Editor mode")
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
            Text("Cues")
                .font(.subheadline.weight(.semibold))
            Text("Click the waveform to move the playhead. Drag across it to mark a cue range (2 s minimum), then pick a tag.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button {
                    try? viewModel.addCueAtPlayhead()
                } label: {
                    Label("Add cue at playhead", systemImage: "plus.circle")
                }
                .accessibilityLabel("Add point cue at playhead")
                Spacer()
                Text(String(format: "Playhead %.2f s", viewModel.playheadSeconds))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if let pending = viewModel.pendingRange {
                pendingTagBar(pending)
            }
            sectionList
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
                            try? viewModel.commitPendingRange(tag: tag, note: "")
                        }
                        .keyboardShortcut(KeyEquivalent(Character(String(index))), modifiers: [])
                        .accessibilityLabel("Tag cue \(tag.displayName)")
                    } else {
                        Button(tag.menuTitle) {
                            try? viewModel.commitPendingRange(tag: tag, note: "")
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
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(viewModel.selectedSections) { section in
                    CueSectionRow(
                        section: section,
                        onCommit: { start, end, tag, note in
                            do {
                                try viewModel.updateSection(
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
                        onDelete: { try? viewModel.deleteSection(id: section.id) }
                    )
                }
            }
        }
    }

    // MARK: - Trim mode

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
        } else {
            Text("Cut editor unavailable for this song.")
                .font(.caption)
                .foregroundStyle(.secondary)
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

private struct CueSectionRow: View {
    let section: SongSection
    var onCommit: (Double, Double?, CueTag, String) -> Bool
    var onDelete: () -> Void

    private enum Field: Hashable {
        case start
        case end
        case note
    }

    @FocusState private var focusedField: Field?
    @State private var startText: String
    @State private var endText: String
    @State private var tag: CueTag
    @State private var note: String

    init(
        section: SongSection,
        onCommit: @escaping (Double, Double?, CueTag, String) -> Bool,
        onDelete: @escaping () -> Void
    ) {
        self.section = section
        self.onCommit = onCommit
        self.onDelete = onDelete
        _startText = State(initialValue: Self.format(section.startSeconds))
        _endText = State(initialValue: section.endSeconds.map(Self.format) ?? "")
        _tag = State(initialValue: section.tag)
        _note = State(initialValue: section.note)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Start").font(.caption).foregroundStyle(.secondary)
                TextField("Start (s)", text: $startText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    .font(.system(size: 11, design: .monospaced))
                    .focused($focusedField, equals: .start)
                    .onSubmit { commit() }
                    .accessibilityLabel("Cue start seconds")
                Text("End").font(.caption).foregroundStyle(.secondary)
                TextField("End (s)", text: $endText, prompt: Text("Point"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                    .font(.system(size: 11, design: .monospaced))
                    .focused($focusedField, equals: .end)
                    .onSubmit { commit() }
                    .accessibilityLabel("Cue end seconds, blank for a point cue")
                Picker("Tag", selection: $tag) {
                    ForEach(CueTag.allCases, id: \.rawValue) { tag in
                        Text(tag.menuTitle).tag(tag)
                    }
                }
                .labelsHidden()
                .frame(width: 120)
                .accessibilityLabel("Cue tag")
                .onChange(of: tag) { _, _ in commit() }
                Circle()
                    .fill(tag.swiftUIColor)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete cue")
                .accessibilityLabel("Delete \(tag.displayName) cue at \(startText) seconds")
            }
            TextField("Cue note", text: $note)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .focused($focusedField, equals: .note)
                .onSubmit { commit() }
                .accessibilityLabel("Cue note")
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor).opacity(0.6))
        )
        .onChange(of: focusedField) { oldValue, newValue in
            guard oldValue != nil, newValue != oldValue else { return }
            commit()
        }
        .onChange(of: section) { _, newSection in
            load(newSection)
        }
    }

    private func load(_ section: SongSection) {
        startText = Self.format(section.startSeconds)
        endText = section.endSeconds.map(Self.format) ?? ""
        tag = section.tag
        note = section.note
    }

    private func commit() {
        guard let start = Self.parse(startText) else { return }
        let trimmedEnd = endText.trimmingCharacters(in: .whitespacesAndNewlines)
        let end: Double?
        if trimmedEnd.isEmpty {
            end = nil
        } else if let parsed = Self.parse(trimmedEnd) {
            end = parsed
        } else {
            return
        }
        guard start != section.startSeconds
            || end != section.endSeconds
            || tag != section.tag
            || note != section.note else { return }
        _ = onCommit(start, end, tag, note)
    }

    private static func parse(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func format(_ seconds: Double) -> String {
        String(format: "%.3f", seconds)
    }
}
