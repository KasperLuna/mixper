import SwiftUI
import Combine

/// Canonical home for Track metadata, BPM correction/analysis values, the
/// full-source waveform, and shared Track Segments.
struct TrackInspectorView: View {
    @ObservedObject var viewModel: TrackInspectorViewModel
    var onClose: (() -> Void)? = nil

    @State private var titleDraft = ""
    @State private var artistDraft = ""
    @State private var genreDraft = ""
    @State private var bpmDraft = ""
    @State private var commentDraft = ""
    @State private var playCountDraft = ""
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
                        curationSection
                        bpmSection
                        analysisSection
                        waveformSection
                        segmentsSection
                            .id("segments")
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
        .onChange(of: viewModel.track) { _, _ in syncDrafts() }
        .onChange(of: viewModel.analysis) { _, _ in syncBPMLater() }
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
                    .keyboardShortcut(.defaultAction)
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
                    TextField("Title", text: $titleDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveMetadata)
                        .accessibilityLabel("Track title")
                }
                GridRow {
                    Text("Artist")
                        .foregroundStyle(.secondary)
                    TextField("Artist", text: $artistDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveMetadata)
                        .accessibilityLabel("Track artist")
                }
                GridRow {
                    Text("Genre")
                        .foregroundStyle(.secondary)
                    TextField("Genre", text: $genreDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveMetadata)
                        .accessibilityLabel("Track genre")
                }
            }
            HStack {
                if let track = viewModel.track {
                    Text("Source: \(track.sourcePath.lastPathComponent)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Save Metadata", action: saveMetadata)
                    .disabled(viewModel.track == nil)
            }
            Text("Metadata edits are stored in the app database only and never modify the source audio file.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Curation

    private var curationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Curation")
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
                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $commentDraft)
                            .font(.callout)
                            .frame(minHeight: 64)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                            )
                            .accessibilityLabel("Track comments")
                        HStack {
                            Spacer()
                            Button("Save Comment") {
                                viewModel.updateComment(commentDraft)
                            }
                            .disabled(viewModel.track == nil)
                        }
                    }
                }
                GridRow {
                    Text("Play count")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("0", text: $playCountDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                            .onSubmit(commitPlayCount)
                            .accessibilityLabel("Play count")
                        Button("Apply") {
                            commitPlayCount()
                        }
                        Button("Reset") {
                            playCountDraft = "0"
                            viewModel.resetPlayCount()
                        }
                        .disabled(viewModel.track == nil)
                    }
                }
            }
        }
    }

    private func commitPlayCount() {
        let trimmed = playCountDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed) else {
            playCountDraft = String(viewModel.track?.playCount ?? 0)
            return
        }
        viewModel.setPlayCount(value)
        playCountDraft = String(viewModel.track?.playCount ?? 0)
    }

    // MARK: - BPM

    private var bpmSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("BPM")
                    .font(.headline)
                Spacer()
                if viewModel.isManualBPMLocked {
                    Label("Manual lock", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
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
                        Label("Octave ambiguous", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(MixperColors.warning.foreground.color)
                    }
                    if viewModel.isLowConfidence {
                        Label("Low confidence — verify or correct", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(MixperColors.warning.foreground.color)
                    }
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Text("Manual correction")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("BPM", text: $bpmDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    .onSubmit(commitManualBPM)
                    .accessibilityLabel("Manual BPM")
                Button("Apply BPM", action: commitManualBPM)
                    .disabled(Double(bpmDraft.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
                if let detected = viewModel.analysis?.bpmDetected {
                    Text("Detected \(formatBPM(detected))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let tag = viewModel.analysis?.bpmTag {
                    Text("Tag \(formatBPM(tag))")
                        .font(.caption)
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
        guard let analysis = viewModel.analysis else { return "No analysis yet" }
        switch analysis.bpmState {
        case .unmeasured:
            return "Unmeasured"
        case .noBPM:
            return "No BPM"
        case let .measured(confidence):
            switch confidence {
            case .high: return "High confidence"
            case .medium: return "Medium confidence"
            case .low: return "Low confidence"
            }
        }
    }

    // MARK: - Analysis values

    private var analysisSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Analysis Values")
                .font(.headline)
            if viewModel.analysis == nil {
                Text("No analysis yet. Values appear after the Analysis Queue finishes.")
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
                Text("\(formatTime(range.start)) – \(formatTime(range.end)) (source time)")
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

    private func syncDrafts() {
        titleDraft = viewModel.track?.title ?? ""
        artistDraft = viewModel.track?.artist ?? ""
        genreDraft = viewModel.track?.genre ?? ""
        commentDraft = viewModel.track?.comment ?? ""
        playCountDraft = String(viewModel.track?.playCount ?? 0)
        syncBPMLater()
    }

    private func syncBPMLater() {
        if let bpm = viewModel.effectiveBPM {
            bpmDraft = formatBPM(bpm)
        } else {
            bpmDraft = ""
        }
    }

    private func saveMetadata() {
        viewModel.saveMetadata(
            title: titleDraft,
            artist: artistDraft,
            genre: genreDraft
        )
    }

    private func commitManualBPM() {
        let trimmed = bpmDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value > 0 else {
            syncBPMLater()
            return
        }
        viewModel.setManualBPM(value)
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
        if abs(bpm.rounded() - bpm) < 0.005 {
            return String(format: "%.0f", bpm)
        }
        return String(format: "%.1f", bpm)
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
