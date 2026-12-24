import SwiftUI
import AppKit
import Combine

struct PlaylistWorkspaceView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    var onBack: (() -> Void)? = nil
    var onShowInFinder: ((Track) -> Void)? = nil
    var onLocateTrack: ((UUID) -> Void)? = nil
    var onShowTrackInfo: ((UUID) -> Void)? = nil
    var onTogglePlayPause: (() -> Void)? = nil
    var onPrevious: (() -> Void)? = nil
    var onNext: (() -> Void)? = nil
    var onScrub: ((Double) -> Void)? = nil
    var onModeChange: ((WorkspaceMode) -> Void)? = nil
    var isPlaying: Bool = false
    var playheadProgress: Double = 0
    var classRemainingSeconds: Double? = nil

    var body: some View {
        Group {
            if viewModel.mode == .live, let liveViewModel = viewModel.liveViewModel {
                LiveView(
                    viewModel: liveViewModel,
                    loadPeaks: { [weak viewModel] track in
                        viewModel?.liveWaveformPeaks(for: track)
                    }
                )
            } else {
                editWorkspace
            }
        }
        .frame(minWidth: 1040, minHeight: 620)
        .sheet(
            isPresented: Binding(
                get: { viewModel.preflightDialog != nil },
                set: { presented in
                    if !presented { viewModel.dismissPreflightDialog() }
                }
            )
        ) {
            if let dialog = viewModel.preflightDialog {
                PlaylistPreflightDialogView(
                    dialog: dialog,
                    onBackToEdit: { viewModel.dismissPreflightDialog() },
                    onContinue: { viewModel.continueWithoutUnavailable() }
                )
            }
        }
    }

    private var editWorkspace: some View {
        VStack(spacing: 0) {
            PlaylistTransportStrip(
                viewModel: viewModel,
                isPlaying: isPlaying,
                playheadProgress: playheadProgress,
                classRemainingSeconds: classRemainingSeconds,
                onBack: onBack,
                onTogglePlayPause: onTogglePlayPause,
                onPrevious: onPrevious,
                onNext: onNext,
                onScrub: onScrub,
                onModeChange: onModeChange
            )
            Divider()
            if let message = viewModel.errorMessage {
                errorBanner(message)
            }
            HStack(spacing: 0) {
                PlaylistTracklistView(
                    viewModel: viewModel,
                    onShowInFinder: onShowInFinder,
                    onLocateTrack: onLocateTrack,
                    onShowTrackInfo: onShowTrackInfo
                )
                .frame(width: 300)
                Divider()
                mainArea
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption.weight(.semibold))
                .textSelection(.enabled)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
    }

    private var mainArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let entryID = viewModel.selectedEntryID,
                   let presentation = viewModel.presentation(for: entryID) {
                    presentationHeader(entryID: entryID, presentation: presentation)
                    if viewModel.track(for: entryID)?.status != .present {
                        tombstoneBanner
                    }
                    WorkspaceWaveformPanel(viewModel: viewModel, entryID: entryID)
                    AnnotationListView(viewModel: viewModel, entryID: entryID)
                } else {
                    emptySelection
                    waveformSlot
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptySelection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Select a Track")
                .font(.title2.weight(.semibold))
            Text("Choose a Track in the Tracklist to edit its title, subtext, brief, Cues, and Edits.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private func presentationHeader(
        entryID: UUID,
        presentation: PlaylistEntryPresentation
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Title", text: titleBinding(for: entryID))
                .textFieldStyle(.plain)
                .font(.system(size: 28, weight: .bold))
                .accessibilityLabel("Entry title")
                .help("Title shown for this Playlist Entry; defaults to the Track title")
            TextField("Subtext", text: subtitleBinding(for: entryID))
                .textFieldStyle(.plain)
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Subtext")
                .help("Subtext for this Playlist Entry")
            TextField("Brief", text: briefBinding(for: entryID), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1...3)
                .accessibilityLabel("Track brief")
                .help("Brief for this Playlist Entry")
            if presentation.isTitleOverridden {
                Text("Custom title · default \(presentation.defaultTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var tombstoneBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Unavailable")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("This Track is unavailable. Its Cues and Edits are preserved until you remove the entry or relink the Track.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private var waveformSlot: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.22))
            VStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Waveform")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 150, idealHeight: 170)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Waveform")
    }

    private func titleBinding(for entryID: UUID) -> Binding<String> {
        Binding(
            get: { viewModel.presentation(for: entryID)?.title ?? "" },
            set: { newValue in
                guard let current = viewModel.presentation(for: entryID) else { return }
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                viewModel.setPresentation(
                    entryID: entryID,
                    title: trimmed.isEmpty ? nil : newValue,
                    subtitle: current.subtitle,
                    brief: current.brief
                )
            }
        )
    }

    private func subtitleBinding(for entryID: UUID) -> Binding<String> {
        Binding(
            get: { viewModel.presentation(for: entryID)?.subtitle ?? "" },
            set: { newValue in
                guard let current = viewModel.presentation(for: entryID) else { return }
                viewModel.setPresentation(
                    entryID: entryID,
                    title: current.titleOverride,
                    subtitle: newValue,
                    brief: current.brief
                )
            }
        )
    }

    private func briefBinding(for entryID: UUID) -> Binding<String> {
        Binding(
            get: { viewModel.presentation(for: entryID)?.brief ?? "" },
            set: { newValue in
                guard let current = viewModel.presentation(for: entryID) else { return }
                viewModel.setPresentation(
                    entryID: entryID,
                    title: current.titleOverride,
                    subtitle: current.subtitle,
                    brief: newValue
                )
            }
        )
    }
}


// MARK: - Waveform annotation workflow

struct WorkspaceWaveformPanel: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    @ObservedObject var waveformEditor: WaveformEditorViewModel
    let entryID: UUID

    init(viewModel: PlaylistWorkspaceViewModel, entryID: UUID) {
        self.viewModel = viewModel
        self._waveformEditor = ObservedObject(wrappedValue: viewModel.waveformEditor)
        self.entryID = entryID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Waveform")
                    .font(.headline)
                if !waveformEditor.isWaveformReady {
                    Label("Waveform pending", systemImage: "hourglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if waveformEditor.selection != nil {
                    Button("Clear Selection") {
                        viewModel.dismissWaveformPopover(clearSelection: true)
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel("Clear waveform selection")
                }
                Button {
                    viewModel.presentCueAtPlayhead()
                } label: {
                    Label("Add cue at playhead", systemImage: "plus.circle")
                }
                .disabled(!viewModel.canAnnotateWaveform)
                .help("Add a point Cue at the Source Time playhead")
                .accessibilityLabel("Add cue at playhead")
            }

            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    WaveformEditorView(viewModel: waveformEditor) { hit in
                        guard viewModel.canAnnotateWaveform else { return }
                        viewModel.handleWaveformHit(hit)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.secondary.opacity(0.25))
                    )

                    if !waveformEditor.isWaveformReady {
                        waveformPendingOverlay
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }

                    if let popover = viewModel.waveformPopover {
                        let width: CGFloat = 300
                        let anchorX = CGFloat(viewModel.waveformPopoverAnchorNormalizedX) * proxy.size.width
                        let maxX = max(proxy.size.width - width - 8, 8)
                        let x = min(max(anchorX - width / 2, 8), maxX)
                        WorkspaceWaveformPopoverView(viewModel: viewModel, popover: popover)
                            .id(popover.id)
                            .frame(width: width)
                            .offset(x: x, y: 10)
                            .zIndex(2)
                    }
                }
            }
            .frame(height: 190)
            .onReceive(waveformEditor.$selectionPopover) { request in
                viewModel.presentSelectionPopover(request)
            }

            if waveformEditor.isWaveformReady {
                Text("Drag across the waveform to select a range for a Cue, Segment, or Edit. Click to move the playhead; click a marker or band to select it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Waveform pending analysis. Annotation actions wait for usable waveform peaks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var waveformPendingOverlay: some View {
        VStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
            Text("Waveform pending")
                .font(.callout.weight(.semibold))
            Text("Annotation actions are disabled until analysis finishes.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Waveform pending analysis. Annotation actions disabled.")
    }
}

struct WorkspaceWaveformPopoverView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    let popover: WorkspaceWaveformPopover

    @State private var cueText: String
    @State private var cueTagRaw: String
    @State private var segmentName: String
    @State private var segmentTag: AnnotationTag
    @State private var levelGainDB: Double
    @State private var levelScope: WaveformLevelScope
    @State private var cutStartSeconds: Double
    @State private var cutEndSeconds: Double

    init(viewModel: PlaylistWorkspaceViewModel, popover: WorkspaceWaveformPopover) {
        self.viewModel = viewModel
        self.popover = popover

        var cueText = ""
        var cueTagRaw = ""
        var segmentName = ""
        var segmentTag: AnnotationTag = .steady
        var levelGainDB = 0.0
        var levelScope: WaveformLevelScope = .range
        var cutStartSeconds = 0.0
        var cutEndSeconds = 0.0

        switch popover {
        case .selection, .editChoice:
            break
        case let .cueForm(_, cueID):
            if let cueID, let cue = viewModel.cue(id: cueID) {
                cueText = cue.text
                cueTagRaw = cue.tag?.rawValue ?? ""
            }
        case let .segmentForm(_, segmentID):
            if let segmentID, let segment = viewModel.segment(id: segmentID) {
                segmentName = segment.name
                segmentTag = segment.tag
            }
        case let .levelForm(_, editID, scope):
            levelScope = scope
            if let editID, let edit = viewModel.edit(id: editID) {
                levelGainDB = edit.gainDB
            }
        case let .cutForm(range, _):
            cutStartSeconds = range.start
            cutEndSeconds = range.end
        }

        _cueText = State(initialValue: cueText)
        _cueTagRaw = State(initialValue: cueTagRaw)
        _segmentName = State(initialValue: segmentName)
        _segmentTag = State(initialValue: segmentTag)
        _levelGainDB = State(initialValue: AnnotationRules.clampedLevelGain(levelGainDB))
        _levelScope = State(initialValue: levelScope)
        _cutStartSeconds = State(initialValue: cutStartSeconds)
        _cutEndSeconds = State(initialValue: cutEndSeconds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch popover {
            case let .selection(request):
                selectionActions(request)
            case let .editChoice(request):
                editChoice(request)
            case let .cueForm(range, cueID):
                cueForm(range: range, cueID: cueID)
            case let .segmentForm(range, segmentID):
                segmentForm(range: range, segmentID: segmentID)
            case let .levelForm(range, editID, _):
                levelForm(range: range, editID: editID)
            case let .cutForm(range, editID):
                cutForm(range: range, editID: editID)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.28))
        )
        .shadow(color: Color.black.opacity(0.18), radius: 10, y: 3)
        .accessibilityElement(children: .contain)
    }

    private func selectionActions(_ request: SelectionRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apply to range")
                .font(.headline)
            Text("\(rangeLabel(request.range)) · Source Time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(WaveformSelectionOption.allCases) { option in
                    Button {
                        viewModel.chooseSelectionOption(option)
                    } label: {
                        Label(option.title, systemImage: option.systemImage)
                    }
                    .buttonStyle(.bordered)
                    .help("Create a \(option.title) on the selected waveform range")
                    .accessibilityLabel("\(option.title) on selected range")
                }
            }
            Button("Cancel") {
                viewModel.dismissWaveformPopover(clearSelection: true)
            }
            .buttonStyle(.link)
            .accessibilityLabel("Cancel selection")
        }
    }

    private func editChoice(_ request: SelectionRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Edit")
                .font(.headline)
            Text("\(rangeLabel(request.range)) · Source Time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(WaveformEditOption.allCases) { option in
                    Button {
                        viewModel.chooseEditOption(option)
                    } label: {
                        Label(option.title, systemImage: option.systemImage)
                    }
                    .buttonStyle(.bordered)
                    .help(option == .cut ? "Hard Cut removes this source range from playback" : "Level changes gain over a range or the whole entry")
                    .accessibilityLabel(option.title)
                }
            }
            Button("Back") {
                viewModel.waveformPopover = .selection(request)
            }
            .buttonStyle(.link)
            .accessibilityLabel("Back to annotation choices")
            Button("Cancel") {
                viewModel.dismissWaveformPopover(clearSelection: true)
            }
            .buttonStyle(.link)
            .accessibilityLabel("Cancel edit")
        }
    }

    private func cueForm(range: TimeRange, cueID: UUID?) -> some View {
        let isPoint = range.duration <= 0
        return VStack(alignment: .leading, spacing: 8) {
            Text(cueID == nil ? (isPoint ? "New Point Cue" : "New Range Cue") : "Edit Cue")
                .font(.headline)
            Text(isPoint ? "\(rangeLabel(range)) · Source Time" : "\(rangeLabel(range)) · Source Time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            TextField("Cue text", text: $cueText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Cue text")
            Picker("Tag", selection: $cueTagRaw) {
                Text("No tag").tag("")
                ForEach(AnnotationTag.allCases, id: \.rawValue) { tag in
                    Text(tag.label).tag(tag.rawValue)
                }
            }
            if let tag = AnnotationTag(rawValue: cueTagRaw) {
                TagChip(tag: tag)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    viewModel.dismissWaveformPopover(clearSelection: true)
                }
                Button(cueID == nil ? "Add Cue" : "Update Cue") {
                    commitCue(range: range, cueID: cueID)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!viewModel.canAnnotateWaveform)
                .accessibilityLabel(cueID == nil ? "Add Cue" : "Update Cue")
            }
        }
    }

    private func segmentForm(range: TimeRange, segmentID: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(segmentID == nil ? "New Segment" : "Edit Segment")
                .font(.headline)
            Text("\(rangeLabel(range)) · Source Time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            TextField("Segment name", text: $segmentName)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Segment name")
            Picker("Tag", selection: $segmentTag) {
                ForEach(AnnotationTag.allCases, id: \.rawValue) { tag in
                    Text(tag.label).tag(tag)
                }
            }
            TagChip(tag: segmentTag)
            Text(PlaylistWorkspaceViewModel.sharedSegmentHint)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(PlaylistWorkspaceViewModel.sharedSegmentHint)
            HStack {
                Spacer()
                Button("Cancel") {
                    viewModel.dismissWaveformPopover(clearSelection: true)
                }
                Button(segmentID == nil ? "Add Segment" : "Update Segment") {
                    commitSegment(range: range, segmentID: segmentID)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    segmentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !viewModel.canAnnotateWaveform
                )
                .accessibilityLabel(segmentID == nil ? "Add Segment" : "Update Segment")
            }
        }
    }

    private func levelForm(range: TimeRange?, editID: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(editID == nil ? "New Level" : "Edit Level")
                .font(.headline)
            if let range {
                Text("\(rangeLabel(range)) · Source Time")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Picker("Apply to", selection: $levelScope) {
                    Text("Range").tag(WaveformLevelScope.range)
                    Text("Whole track").tag(WaveformLevelScope.wholeTrack)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Level scope")
            } else {
                Text("Whole track")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { levelGainDB },
                        set: { levelGainDB = AnnotationRules.clampedLevelGain($0) }
                    ),
                    in: AnnotationRules.minLevelGainDB...AnnotationRules.maxLevelGainDB,
                    step: 0.5
                )
                .accessibilityLabel("Level gain in decibels")
                TextField(
                    "Gain",
                    value: $levelGainDB,
                    format: .number.precision(.fractionLength(1))
                )
                .textFieldStyle(.roundedBorder)
                .frame(width: 68)
                .onChange(of: levelGainDB) { _, newValue in
                    let clamped = AnnotationRules.clampedLevelGain(newValue)
                    if clamped != newValue {
                        levelGainDB = clamped
                    }
                }
                .accessibilityLabel("Level gain numeric decibels")
                Text(String(format: "%+.1f dB", AnnotationRules.clampedLevelGain(levelGainDB)))
                    .font(.caption.monospacedDigit())
                    .frame(width: 62, alignment: .trailing)
            }
            Text("Gain spans −12 to +12 dB in 0.5 dB steps.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") {
                    viewModel.dismissWaveformPopover(clearSelection: true)
                }
                Button(editID == nil ? "Add Level" : "Update Level") {
                    commitLevel(range: range, editID: editID)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!viewModel.canAnnotateWaveform)
                .accessibilityLabel(editID == nil ? "Add Level" : "Update Level")
            }
        }
    }

    private func cutForm(range: TimeRange, editID: UUID) -> some View {
        let duration = viewModel.waveformEditor.sourceDuration
        return VStack(alignment: .leading, spacing: 8) {
            Text("Edit Hard Cut")
                .font(.headline)
            Text("\(rangeLabel(range)) · Source Time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Start")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "Start",
                        value: $cutStartSeconds,
                        format: .number.precision(.fractionLength(2))
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 84)
                    .accessibilityLabel("Hard Cut start source seconds")
                    Text("s")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                GridRow {
                    Text("End")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "End",
                        value: $cutEndSeconds,
                        format: .number.precision(.fractionLength(2))
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 84)
                    .accessibilityLabel("Hard Cut end source seconds")
                    Text("s")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("Source start and end must stay within 0:00–\(PlaylistTiming.timeText(duration)) and cannot overlap another Hard Cut.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(role: .destructive) {
                    if viewModel.restoreEdit(id: editID) {
                        viewModel.dismissWaveformPopover(clearSelection: true)
                    }
                } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.bordered)
                .help("Restore cut audio and remove this Hard Cut")
                .accessibilityLabel("Restore Hard Cut")
                Spacer()
                Button("Close") {
                    viewModel.dismissWaveformPopover(clearSelection: true)
                }
                .accessibilityLabel("Close Hard Cut editor")
                Button("Apply Cut") {
                    let updated = TimeRange(start: cutStartSeconds, end: cutEndSeconds)
                    if viewModel.updateHardCut(id: editID, range: updated) {
                        viewModel.dismissWaveformPopover(clearSelection: true)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!viewModel.canAnnotateWaveform)
                .accessibilityLabel("Apply Hard Cut range")
            }
        }
    }

    private func commitCue(range: TimeRange, cueID: UUID?) {
        let tag = AnnotationTag(rawValue: cueTagRaw)
        let didCommit: Bool
        if let cueID {
            didCommit = viewModel.updateCue(id: cueID, text: cueText, tag: tag)
        } else {
            didCommit = viewModel.applySelection(.cue(text: cueText, tag: tag), to: range)
        }
        if didCommit {
            viewModel.dismissWaveformPopover(clearSelection: true)
        }
    }

    private func commitSegment(range: TimeRange, segmentID: UUID?) {
        let didCommit: Bool
        if let segmentID {
            didCommit = viewModel.updateSegment(id: segmentID, name: segmentName, tag: segmentTag)
        } else {
            didCommit = viewModel.applySelection(.segment(name: segmentName, tag: segmentTag), to: range)
        }
        if didCommit {
            viewModel.dismissWaveformPopover(clearSelection: true)
        }
    }

    private func commitLevel(range: TimeRange?, editID: UUID?) {
        let scope: WaveformLevelScope = range == nil ? .wholeTrack : levelScope
        let didCommit: Bool
        if let editID {
            didCommit = viewModel.updateLevel(
                id: editID,
                range: scope == .wholeTrack ? nil : range,
                gainDB: levelGainDB
            )
        } else {
            didCommit = viewModel.applySelection(
                .level(gainDB: levelGainDB, scope: scope),
                to: scope == .wholeTrack ? nil : range
            )
        }
        if didCommit {
            viewModel.dismissWaveformPopover(clearSelection: true)
        }
    }

    private func rangeLabel(_ range: TimeRange) -> String {
        if range.duration <= 0 {
            return PlaylistTiming.timeText(range.start)
        }
        return "\(PlaylistTiming.timeText(range.start))–\(PlaylistTiming.timeText(range.end))"
    }
}


// MARK: - Preflight dialog

struct PlaylistPreflightDialogView: View {
    let dialog: PlaylistPreflightDialog
    let onBackToEdit: () -> Void
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(dialog.title)
                    .font(.title2.weight(.bold))
            }
            Text(dialog.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !dialog.unavailableEntries.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(dialog.unavailableEntries) { row in
                            unavailableRow(row)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            HStack(spacing: 10) {
                Button(dialog.backButtonTitle) {
                    onBackToEdit()
                }
                .keyboardShortcut(.cancelAction)
                .frame(minHeight: 44)
                .help("Return to Edit Mode without going Live")
                .accessibilityLabel(dialog.backButtonTitle)

                Spacer(minLength: 8)

                if let continueTitle = dialog.continueButtonTitle {
                    Button(continueTitle) {
                        onContinue()
                    }
                    .frame(minHeight: 44)
                    .help("Go Live skipping unavailable entries; they stay in the Live tracklist marked Unavailable")
                    .accessibilityLabel(continueTitle)
                }
            }
        }
        .padding(22)
        .frame(minWidth: 440, maxWidth: 540)
    }

    private func unavailableRow(_ row: PlaylistPreflightUnavailableEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                Text(row.roleLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(row.cautionText)
                .font(.caption.weight(.bold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.18), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.orange.opacity(0.55)))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.title), \(row.roleLabel), \(row.cautionText)")
    }
}
