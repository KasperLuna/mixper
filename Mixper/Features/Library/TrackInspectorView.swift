import SwiftUI
import Combine

/// Canonical home for Track metadata, BPM correction/analysis values, the
/// full-source waveform, and shared Track Segments.
struct TrackInspectorView: View {
    @ObservedObject var viewModel: TrackInspectorViewModel
    var onClose: (() -> Void)? = nil

    @State private var draft = TrackInspectorDraft(track: nil, analysis: nil)
    @State private var savedDraft = TrackInspectorDraft(track: nil, analysis: nil)
    @State private var showsAdvancedAudio = false
    @State private var segmentDraft: SegmentDraft?
    @State private var renameRequest: RenameRequest?

    private struct SegmentDraft: Identifiable {
        let id = UUID()
        let range: TimeRange
        var name = ""
        var tag: AnnotationTag = .steady
    }

    private struct RenameRequest: Identifiable {
        let id: UUID
        var name: String
    }

    private static let ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let message = viewModel.errorMessage {
                errorBanner(message)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let hint = viewModel.sharedSegmentHint {
                            sharedHint(hint)
                        }
                        metadataSection
                        organizationSection
                        bpmSection
                        advancedAudioSection
                        waveformSection
                        segmentsSection
                            .id("segments")
                        saveFooter
                    }
                    .padding(16)
                }
                .onAppear {
                    syncDrafts()
                    if viewModel.focusOnSegments {
                        DispatchQueue.main.async {
                            withAnimation {
                                proxy.scrollTo("segments", anchor: .top)
                            }
                        }
                    }
                }
            }
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 620, idealHeight: 720)
        .onChange(of: viewModel.track) { _, _ in syncDraftsPreservingDirtyEdits() }
        .onChange(of: viewModel.analysis) { _, _ in syncDraftsPreservingDirtyEdits() }
        .onReceive(viewModel.waveformEditor.$selectionDragCompleted) { request in
            handleCompletedDrag(request)
        }
        .onReceive(Self.ticker) { _ in
            guard viewModel.isPlaying else { return }
            viewModel.tickPreview()
        }
        .onDisappear {
            viewModel.stopPreview()
        }
        .alert(
            "Rename Segment",
            isPresented: Binding(
                get: { renameRequest != nil },
                set: { if !$0 { renameRequest = nil } }
            )
        ) {
            TextField(
                "Name",
                text: Binding(
                    get: { renameRequest?.name ?? "" },
                    set: { renameRequest?.name = $0 }
                )
            )
            Button("Cancel", role: .cancel) {
                renameRequest = nil
            }
            Button("Rename") {
                if let request = renameRequest {
                    viewModel.renameSegment(segmentID: request.id, name: request.name)
                }
                renameRequest = nil
            }
        } message: {
            Text("Segment names are shared by every Playlist that uses this Track.")
        }
    }

    // MARK: - Header / hints

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headerTitle)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text("Track Inspector · full source waveform")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let onClose {
                Button("Done", action: onClose)
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var headerTitle: String {
        guard let title = viewModel.track?.title, !title.isEmpty else {
            return "Track Inspector"
        }
        return title
    }

    private func sharedHint(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(MixperColors.warning.foreground.color)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            MixperColors.warning.surface.color,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .accessibilityElement(children: .combine)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MixperColors.error.foreground.color)
            Text(message)
                .font(.caption)
                .foregroundStyle(MixperColors.error.foreground.color)
                .textSelection(.enabled)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(MixperColors.error.surface.color)
    }

    // MARK: - Metadata

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Metadata")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Title")
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    TextField("Title", text: $draft.title)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveAllChanges)
                        .accessibilityLabel("Track title")
                }
                GridRow {
                    Text("Artist")
                        .foregroundStyle(.secondary)
                    TextField("Artist", text: $draft.artist)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveAllChanges)
                        .accessibilityLabel("Track artist")
                }
                GridRow {
                    Text("Genre")
                        .foregroundStyle(.secondary)
                    TextField("Genre", text: $draft.genre)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveAllChanges)
                        .accessibilityLabel("Track genre")
                }
            }
            if let track = viewModel.track {
                Text("Source: \(track.sourcePath.lastPathComponent)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("Metadata edits are stored in the app database only and never modify the source audio file.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Organization & Notes

    private var organizationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Organization & Notes")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Folder")
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Picker(
                        "Folder",
                        selection: Binding<UUID?>(
                            get: { viewModel.track?.folderID },
                            set: { viewModel.setFolder($0) }
                        )
                    ) {
                        Text("Unfiled").tag(Optional<UUID>.none)
                        ForEach(viewModel.folders) { folder in
                            Text(folder.name).tag(Optional(folder.id))
                        }
                    }
                    .labelsHidden()
                    .disabled(viewModel.track == nil)
                    .accessibilityLabel("Library folder")
                }
                GridRow {
                    Text("Comments")
                        .foregroundStyle(.secondary)
                    TextEditor(text: $draft.comment)
                        .font(.callout)
                        .frame(minHeight: 64)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                        )
                        .accessibilityLabel("Track comments")
                }
                GridRow {
                    Text("Play count")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            TextField("0", text: $draft.playCountText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                                .onSubmit(saveAllChanges)
                                .accessibilityLabel("Play count")
                            Button("Reset") {
                                draft.playCountText = "0"
                            }
                            .disabled(viewModel.track == nil)
                        }
                        if isPlayCountInvalid {
                            Text("Play count must be a whole number.")
                                .font(.caption)
                                .foregroundStyle(MixperColors.error.foreground.color)
                        }
                    }
                }
            }
        }
    }

    // MARK: - BPM

    private var bpmSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("BPM")
                    .font(.headline)
                Spacer()
                if viewModel.isManualBPMLocked {
                    Label("Manual BPM (locked)", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .help("This BPM was entered by you and stays fixed during re-analysis.")
                        .accessibilityLabel("Manual BPM lock")
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(bpmReadout)
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .accessibilityLabel("Effective BPM \(bpmReadout)")
                VStack(alignment: .leading, spacing: 3) {
                    confidenceBadge
                    if viewModel.isOctaveAmbiguous {
                        Label("BPM may be double or half", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(MixperColors.warning.foreground.color)
                            .help("Mixper found a tempo that could be half or double. Enter the BPM you want under Set BPM.")
                    }
                    if viewModel.isLowConfidence {
                        Label("Low confidence — verify or correct", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(MixperColors.warning.foreground.color)
                    }
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Set BPM")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("BPM", text: $draft.bpmText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .onSubmit(saveAllChanges)
                        .accessibilityLabel("BPM")
                    if let detected = viewModel.analysis?.bpmDetected {
                        Text("Measured by Mixper \(formatBPM(detected))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let tag = viewModel.analysis?.bpmTag {
                        Text("From file tag \(formatBPM(tag))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if isBPMInvalid {
                    Text("BPM must be a number above 0.")
                        .font(.caption)
                        .foregroundStyle(MixperColors.error.foreground.color)
                } else {
                    Text("Saved with Save Changes.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var bpmReadout: String {
        guard let bpm = viewModel.effectiveBPM else { return "—" }
        return formatBPM(bpm)
    }

    @ViewBuilder
    private var confidenceBadge: some View {
        if let label = bpmStateLabel {
            TagChip(text: label, tag: nil)
        }
    }

    private var bpmStateLabel: String? {
        guard let analysis = viewModel.analysis else { return "Not analyzed yet" }
        switch analysis.bpmState {
        case .unmeasured:
            return "Not analyzed yet"
        case .noBPM:
            return "BPM: none found"
        case let .measured(confidence):
            switch confidence {
            case .high: return "High confidence"
            case .medium: return "Medium confidence"
            case .low: return "Low confidence"
            }
        }
    }

    // MARK: - Advanced audio details

    private var advancedAudioSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mixper sets playback level automatically to keep Tracks consistent. Open Advanced audio details to see the measured numbers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(isExpanded: $showsAdvancedAudio) {
                VStack(alignment: .leading, spacing: 8) {
                    if viewModel.analysis == nil {
                        Text("No analysis yet. It appears after the Analysis Queue finishes.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            GridRow {
                                Text("Integrated loudness")
                                    .foregroundStyle(.secondary)
                                Text(formatLUFS(viewModel.analysis?.integratedLUFS))
                                    .monospacedDigit()
                            }
                            GridRow {
                                Text("True peak")
                                    .foregroundStyle(.secondary)
                                Text(formatDBTP(viewModel.analysis?.truePeakDBTP))
                                    .monospacedDigit()
                            }
                            GridRow {
                                Text("Applied gain")
                                    .foregroundStyle(.secondary)
                                Text(formatGain(viewModel.analysis?.appliedGainDB))
                                    .monospacedDigit()
                            }
                            if let shortfall = viewModel.analysis?.loudnessShortfallLU, shortfall > 0 {
                                GridRow {
                                    Text("Loudness shortfall")
                                        .foregroundStyle(.secondary)
                                    Text(String(format: "%.1f LU", shortfall))
                                        .monospacedDigit()
                                        .foregroundStyle(MixperColors.warning.foreground.color)
                                }
                            }
                            if viewModel.analysis?.peakLimited == true {
                                GridRow {
                                    Text("Peak limited")
                                        .foregroundStyle(.secondary)
                                    Label("Capped by true-peak ceiling", systemImage: "exclamationmark.triangle.fill")
                                        .foregroundStyle(MixperColors.warning.foreground.color)
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Integrated loudness: overall volume (LUFS).")
                            Text("True peak: loudest moment (dBTP).")
                            Text("Applied gain: Auto Normalize adjustment.")
                            Text("Loudness shortfall: how much louder it would need to be to match the target.")
                            Text("Peak limited: capped to prevent clipping.")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 6)
            } label: {
                Text("Advanced audio details")
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    // MARK: - Waveform

    private var waveformSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Waveform")
                    .font(.headline)
                Spacer()
                if viewModel.waveformEditor.selection != nil {
                    Button("Clear Selection") {
                        segmentDraft = nil
                        viewModel.clearSelection()
                    }
                    .buttonStyle(.link)
                }
                Button {
                    if let selection = viewModel.waveformEditor.selection, selection.duration > 0 {
                        segmentDraft = SegmentDraft(range: selection)
                    }
                } label: {
                    Label("Add Segment", systemImage: "plus")
                }
                .disabled((viewModel.waveformEditor.selection?.duration ?? 0) <= 0)
                .help("Select a waveform range to add a Segment")
            }
            WaveformEditorView(
                viewModel: viewModel.waveformEditor,
                onSelectHit: { hit in
                    if case let .segment(id) = hit {
                        segmentDraft = nil
                        viewModel.selectSegment(id: id)
                    }
                },
                onSelectionManipulationEnded: { range in
                    _ = viewModel.commitSegmentManipulation(range)
                }
            )
            .frame(height: 170)
            .overlay(alignment: .topLeading) {
                Button {
                    viewModel.togglePreviewPlayback()
                } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Color.accentColor.opacity(0.9), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(8)
                .disabled(!viewModel.canPreviewPlayback)
                .opacity(viewModel.canPreviewPlayback ? 1 : 0.45)
                .help(viewModel.isPlaying ? "Pause Track preview" : "Play Track preview")
                .accessibilityLabel(viewModel.isPlaying ? "Pause Track preview" : "Play Track preview")
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.secondary.opacity(0.25))
            )
            .popover(isPresented: segmentDraftPresented, arrowEdge: .bottom) {
                segmentDraftPopover
            }
            if viewModel.isWaveformReady {
                Text("Drag across the waveform to select a range for a new Segment; click a colored band to select it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Waveform pending analysis. Segment editing waits for the waveform.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var segmentDraftPresented: Binding<Bool> {
        Binding(
            get: { segmentDraft != nil },
            set: { if !$0 { segmentDraft = nil } }
        )
    }

    @ViewBuilder
    private var segmentDraftPopover: some View {
        if let range = segmentDraft?.range {
            VStack(alignment: .leading, spacing: 10) {
                Text("New Segment")
                    .font(.headline)
                Text("\(formatTime(range.start)) – \(formatTime(range.end)) (original track time)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(
                    "Name",
                    text: Binding(
                        get: { segmentDraft?.name ?? "" },
                        set: { segmentDraft?.name = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)
                Picker(
                    "Tag",
                    selection: Binding<AnnotationTag>(
                        get: { segmentDraft?.tag ?? .steady },
                        set: { segmentDraft?.tag = $0 }
                    )
                ) {
                    ForEach(AnnotationTag.allCases, id: \.rawValue) { tag in
                        Text(tag.label).tag(tag)
                    }
                }
                HStack {
                    Spacer()
                    Button("Cancel") {
                        segmentDraft = nil
                        viewModel.clearSelection()
                    }
                    Button("Add Segment") {
                        guard let draft = segmentDraft else { return }
                        if viewModel.addSegment(name: draft.name, tag: draft.tag, range: draft.range) {
                            segmentDraft = nil
                            viewModel.clearSelection()
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled((segmentDraft?.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
                }
                Text("Segments are shared by every Playlist that uses this Track.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(width: 260)
        }
    }

    // MARK: - Segments

    private var segmentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Segments")
                    .font(.headline)
                Spacer()
                if !viewModel.segments.isEmpty {
                    Text("\(viewModel.segments.count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if viewModel.segments.isEmpty {
                Text("No Segments yet. Drag across the waveform to add one.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(viewModel.segments) { segment in
                        segmentRow(segment)
                        if segment.id != viewModel.segments.last?.id {
                            Divider()
                        }
                    }
                }
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func segmentRow(_ segment: TrackSegment) -> some View {
        let isSelected = viewModel.selectedSegmentID == segment.id
        return HStack(spacing: 8) {
            TagChip(tag: segment.tag)
            Text(segment.name.isEmpty ? "Segment" : segment.name)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Spacer()
            Text("\(formatTime(segment.startSeconds)) – \(formatTime(segment.endSeconds))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectSegment(id: segment.id)
        }
        .contextMenu {
            Button("Rename…") {
                renameRequest = RenameRequest(id: segment.id, name: segment.name)
            }
            Menu("Recolor") {
                ForEach(AnnotationTag.allCases, id: \.rawValue) { tag in
                    Button(tag.label) {
                        viewModel.recolorSegment(segmentID: segment.id, tag: tag)
                    }
                }
            }
            Divider()
            Button("Delete", role: .destructive) {
                viewModel.deleteSegment(segmentID: segment.id)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(segment.tag.label) Segment \(segment.name), \(formatTime(segment.startSeconds)) to \(formatTime(segment.endSeconds))")
    }

    // MARK: - Actions / syncing

    private var isPlayCountInvalid: Bool {
        viewModel.track != nil && draft.parsedPlayCount == nil
    }

    private var isBPMInvalid: Bool {
        draft.hasInvalidBPM(comparedTo: savedDraft)
    }

    private var hasInvalidDraft: Bool {
        draft.parsedPlayCount == nil || isBPMInvalid
    }

    @ViewBuilder
    private var saveFooter: some View {
        if draft.hasUnsavedChanges(comparedTo: savedDraft) {
            HStack(spacing: 10) {
                Text("Unsaved changes")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MixperColors.warning.foreground.color)
                Spacer(minLength: 0)
                Button("Save Changes", action: saveAllChanges)
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.track == nil || hasInvalidDraft)
            }
        } else {
            Text("All changes saved")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func syncDrafts() {
        let synced = TrackInspectorDraft(
            track: viewModel.track,
            analysis: viewModel.analysis
        )
        draft = synced
        savedDraft = synced
    }

    private func syncDraftsPreservingDirtyEdits() {
        let synced = TrackInspectorDraft(
            track: viewModel.track,
            analysis: viewModel.analysis
        )
        let merged = draft.syncingFromPersisted(synced, saved: savedDraft)
        draft = merged.draft
        savedDraft = merged.savedDraft
    }

    private func saveAllChanges() {
        guard viewModel.track != nil else { return }
        guard draft.parsedPlayCount != nil, !isBPMInvalid else { return }

        let metadataChanged = draft.metadataChanged(comparedTo: savedDraft)
        let commentChanged = draft.commentChanged(comparedTo: savedDraft)
        let playCountChanged = draft.playCountText != savedDraft.playCountText
        let bpmChanged = draft.bpmChanged(comparedTo: savedDraft)

        var savedFields = Set<TrackInspectorDraftField>()
        var canContinue = true

        if metadataChanged {
            viewModel.saveMetadata(
                title: draft.title,
                artist: draft.artist,
                genre: draft.genre
            )
            if viewModel.errorMessage == nil {
                savedFields.insert(.metadata)
            } else {
                canContinue = false
            }
        }
        if canContinue && commentChanged {
            viewModel.updateComment(draft.comment)
            if viewModel.errorMessage == nil {
                savedFields.insert(.comment)
            } else {
                canContinue = false
            }
        }
        if canContinue && playCountChanged,
           let playCount = draft.parsedPlayCount {
            viewModel.setPlayCount(playCount)
            if viewModel.errorMessage == nil {
                savedFields.insert(.playCount)
            } else {
                canContinue = false
            }
        }
        if canContinue && bpmChanged,
           let bpm = draft.parsedBPM {
            viewModel.setManualBPM(bpm)
            if viewModel.errorMessage == nil {
                savedFields.insert(.bpm)
            }
        }

        var failedFields = Set<TrackInspectorDraftField>()
        if metadataChanged && !savedFields.contains(.metadata) {
            failedFields.insert(.metadata)
        }
        if commentChanged && !savedFields.contains(.comment) {
            failedFields.insert(.comment)
        }
        if playCountChanged && !savedFields.contains(.playCount) {
            failedFields.insert(.playCount)
        }
        if bpmChanged && !savedFields.contains(.bpm) {
            failedFields.insert(.bpm)
        }

        let synced = TrackInspectorDraft(
            track: viewModel.track,
            analysis: viewModel.analysis
        )
        let merged = draft.mergingAfterSave(
            synced: synced,
            saved: savedDraft,
            failedFields: failedFields
        )
        draft = merged.draft
        savedDraft = merged.savedDraft
    }

    private func handleCompletedDrag(_ request: SelectionRequest?) {
        guard let request, request.range.duration > 0 else { return }
        let selection = request.range
        if let existingID = viewModel.segments.first(where: {
            abs($0.startSeconds - selection.start) < 0.05
                && abs($0.endSeconds - selection.end) < 0.05
        })?.id {
            viewModel.selectedSegmentID = existingID
            return
        }
        guard segmentDraft == nil else { return }
        segmentDraft = SegmentDraft(range: selection)
    }

    // MARK: - Formatting

    private func formatBPM(_ bpm: Double) -> String {
        TrackInspectorDraft.formattedBPM(bpm)
    }

    private func formatLUFS(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f LUFS", value)
    }

    private func formatDBTP(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f dBTP", value)
    }

    private func formatGain(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%+.1f dB", value)
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
