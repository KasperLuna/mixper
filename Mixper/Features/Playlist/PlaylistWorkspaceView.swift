import SwiftUI
import AppKit
import Combine

struct PlaylistWorkspaceView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    @StateObject private var layout = WorkspaceLayoutStore()
    var onBack: (() -> Void)? = nil
    var onShowInFinder: ((Track) -> Void)? = nil
    var onLocateTrack: ((UUID) -> Void)? = nil
    var onShowTrackInfo: ((UUID) -> Void)? = nil
    var onImportAudio: (() -> Void)? = nil
    @ObservedObject var onboarding: OnboardingStore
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
                    layout: layout,
                    loadPeaks: { [weak viewModel] track in
                        viewModel?.liveWaveformPeaks(for: track)
                    },
                    onboarding: onboarding,
                    onBack: { viewModel.requestLiveExit(.closeWorkspace) }
                )
            } else {
                editWorkspace
            }
        }
        .frame(minWidth: 1040, minHeight: 620)
        .sheet(
            item: Binding(
                get: { viewModel.pendingReAdd },
                set: { if $0 == nil { viewModel.cancelReAdd() } }
            )
        ) { request in
            ReAddCopyPromptView(
                request: request,
                onCancel: { viewModel.cancelReAdd() },
                onConfirm: { selections in
                    viewModel.confirmReAdd(selections: selections)
                }
            )
        }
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
                    onAddTracks: {
                        viewModel.dismissPreflightDialog()
                        DispatchQueue.main.async {
                            viewModel.presentAddTracksPicker()
                        }
                    },
                    onContinue: { viewModel.continueWithoutUnavailable() }
                )
            }
        }
        .confirmationDialog(
            Text(exitConfirmationTitle),
            isPresented: Binding(
                get: { viewModel.pendingLiveExitConfirmation != nil },
                set: { presented in
                    if !presented { viewModel.cancelLiveExitConfirmation() }
                }
            ),
            titleVisibility: .visible,
            presenting: viewModel.pendingLiveExitConfirmation
        ) { action in
            Button("Exit Live", role: .destructive) {
                viewModel.confirmLiveExit(action)
            }
            Button("Stay in Live", role: .cancel) {
                viewModel.cancelLiveExitConfirmation()
            }
        } message: { _ in
            Text("Playback stops. Your Playlist and Edits stay saved.")
        }
    }

    private var exitConfirmationTitle: String {
        switch viewModel.pendingLiveExitConfirmation {
        case .returnToEdit:
            return "Exit Live and edit this Playlist?"
        case .closeWorkspace:
            return "Exit Live and return to Playlists?"
        case nil:
            return ""
        }
    }

    private var editWorkspace: some View {
        VStack(spacing: 0) {
            EditTopBand(
                viewModel: viewModel,
                layout: layout,
                onBack: onBack,
                onModeChange: onModeChange
            )
            Divider()
            if let message = viewModel.errorMessage {
                errorBanner(message)
            }
            if let notice = viewModel.addNotice {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(MixperColors.info.foreground.color)
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(MixperColors.info.foreground.color)
                    Spacer()
                    Button("Dismiss") {
                        viewModel.dismissAddNotice()
                    }
                    .buttonStyle(.link)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(MixperColors.info.surface.color)
            }
            HStack(spacing: 0) {
                PlaylistTracklistView(
                    viewModel: viewModel,
                    onShowInFinder: onShowInFinder,
                    onLocateTrack: onLocateTrack,
                    onShowTrackInfo: onShowTrackInfo,
                    onImportAudio: onImportAudio
                )
                .frame(width: layout.sidebarWidth)
                WorkspaceResizeHandle(
                    axis: .width,
                    value: layout.sidebarWidth,
                    range: WorkspaceLayoutStore.sidebarWidthRange
                ) { newValue in
                    layout.sidebarWidth = newValue
                }
                mainArea
            }
        }
        .onAppear {
            viewModel.refreshOutput()
        }
        .background(WorkspaceHotkeyMonitor { command in
            switch command {
            case .previousEntry:
                viewModel.selectPreviousEntry()
                return true
            case .nextEntry:
                viewModel.selectNextEntry()
                return true
            case .seekBackward:
                return viewModel.seekEdit(bySourceSeconds: -5)
            case .seekForward:
                return viewModel.seekEdit(bySourceSeconds: 5)
            case .togglePlayPause:
                viewModel.toggleEditPreviewPlayback()
                return true
            }
        })
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MixperColors.error.foreground.color)
            Text(message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MixperColors.error.foreground.color)
                .textSelection(.enabled)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(MixperColors.error.surface.color)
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
                    AnnotationListView(viewModel: viewModel, entryID: entryID)
                } else {
                    emptySelection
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
            Text("Choose a Track in the Tracklist to edit its title, subtext, brief, cues, cuts, and volume.")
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
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Title")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                editableFieldChrome {
                    TextField("Track title", text: titleBinding(for: entryID))
                        .textFieldStyle(.plain)
                        .font(.system(size: 28, weight: .bold))
                        .accessibilityLabel("Title")
                        .help("Title shown for this Playlist Entry; defaults to the Track title")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Subtext — e.g. Track 3 · 4 sets")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                editableFieldChrome {
                    TextField("e.g. Track 3 · 4 sets", text: subtitleBinding(for: entryID))
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Subtext — e.g. Track 3 · 4 sets")
                        .help("Subtext for this Playlist Entry")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Brief — note shown during class")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                editableFieldChrome {
                    TextField(
                        "Note shown during class",
                        text: briefBinding(for: entryID),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...3)
                    .accessibilityLabel("Brief — note shown during class")
                    .help("Brief for this Playlist Entry")
                }
            }
            if presentation.isTitleOverridden {
                Text("Custom title · default \(presentation.defaultTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func editableFieldChrome<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
            )
    }

    private var tombstoneBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MixperColors.warning.foreground.color)
            VStack(alignment: .leading, spacing: 2) {
                Text("Unavailable")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MixperColors.warning.foreground.color)
                Text("This Track is unavailable. Its Cues and Edits are preserved until you remove the entry or relink the Track.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            MixperColors.warning.surface.color,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .accessibilityElement(children: .combine)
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
        .padding(14)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }

    private func popoverHeading(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.headline)
            Spacer(minLength: 8)
            Button {
                viewModel.dismissWaveformPopover(clearSelection: true)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
        }
    }

    @ViewBuilder
    private func optionButton(
        title: String,
        subtitle: String,
        systemImage: String,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let base = Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title) — \(subtitle)")

        if prominent {
            base.buttonStyle(.borderedProminent)
        } else {
            base.buttonStyle(.bordered)
        }
    }

    private func selectionActions(_ request: SelectionRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            popoverHeading("Apply to range")
            Text("\(rangeLabel(request.range)) · original track time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                ForEach(WaveformSelectionOption.allCases) { option in
                    optionButton(
                        title: option.title,
                        subtitle: option.subtitle,
                        systemImage: option.systemImage,
                        prominent: option == .cue
                    ) {
                        viewModel.chooseSelectionOption(option)
                    }
                }
            }
        }
    }

    private func editChoice(_ request: SelectionRequest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            popoverHeading("Audio change")
            Text("\(rangeLabel(request.range)) · original track time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                ForEach(WaveformEditOption.allCases) { option in
                    optionButton(
                        title: option.title,
                        subtitle: option.subtitle,
                        systemImage: option.systemImage,
                        prominent: false
                    ) {
                        viewModel.chooseEditOption(option)
                    }
                }
            }
            HStack {
                Button {
                    viewModel.waveformPopover = .selection(request)
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Back to annotation choices")
                Spacer(minLength: 0)
            }
        }
    }

    private func cueForm(range: TimeRange, cueID: UUID?) -> some View {
        let isPoint = range.duration <= 0
        return VStack(alignment: .leading, spacing: 8) {
            Text(cueID == nil ? (isPoint ? "New Point Cue" : "New Range Cue") : "Edit Cue")
                .font(.headline)
            Text("\(rangeLabel(range)) · original track time")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            TextField("Cue text", text: $cueText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Cue text")
            Text("Tag (optional)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Tag", selection: $cueTagRaw) {
                Text("No tag").tag("")
                ForEach(AnnotationTag.allCases, id: \.rawValue) { tag in
                    Text(tag.label).tag(tag.rawValue)
                }
            }
            .labelsHidden()
            .accessibilityLabel("Tag (optional)")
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
            Text("\(rangeLabel(range)) · original track time")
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
            Text("Track-level Segment — shared by every Playlist using this Track.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(
                    "Track-level Segment — shared by every Playlist using this Track."
                )
            HStack {
                if let segmentID {
                    Button(role: .destructive) {
                        if viewModel.deleteSegment(id: segmentID) {
                            viewModel.dismissWaveformPopover(clearSelection: true)
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .help("Delete this Segment from every Playlist using this Track")
                    .accessibilityLabel("Delete Segment")
                }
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
            Text(editID == nil ? "New Volume (Level)" : "Edit Volume (Level)")
                .font(.headline)
            Text("Changes loudness over a range or the whole track.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let range {
                Text("\(rangeLabel(range)) · original track time")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Picker("Apply Volume to", selection: $levelScope) {
                    Text("Range").tag(WaveformLevelScope.range)
                    Text("Whole track").tag(WaveformLevelScope.wholeTrack)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Apply Volume to")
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
                .accessibilityLabel("Volume (Level) gain in decibels")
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
                .accessibilityLabel("Volume (Level) gain numeric decibels")
                Text(String(format: "%+.1f dB", AnnotationRules.clampedLevelGain(levelGainDB)))
                    .font(.caption.monospacedDigit())
                    .frame(width: 62, alignment: .trailing)
            }
            Text("Gain spans −12 to +12 dB in 0.5 dB steps.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") {
                    viewModel.dismissWaveformPopover(clearSelection: true)
                }
                Button(editID == nil ? "Add Volume" : "Update Volume") {
                    commitLevel(range: range, editID: editID)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!viewModel.canAnnotateWaveform)
                .accessibilityLabel(editID == nil ? "Add Volume" : "Update Volume")
            }
        }
    }

    private func cutForm(range: TimeRange, editID: UUID) -> some View {
        let duration = viewModel.waveformEditor.sourceDuration
        return VStack(alignment: .leading, spacing: 8) {
            Text("Edit Hard Cut")
                .font(.headline)
            Text("Removes this audio range from playback; the waveform stays in place under a gray mark.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(rangeLabel(range)) · original track time")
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
                .accessibilityLabel("Close")
                Button("Apply Hard Cut") {
                    let updated = TimeRange(start: cutStartSeconds, end: cutEndSeconds)
                    if viewModel.updateHardCut(id: editID, range: updated) {
                        viewModel.dismissWaveformPopover(clearSelection: true)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!viewModel.canAnnotateWaveform)
                .accessibilityLabel("Apply Hard Cut")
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
    let onAddTracks: () -> Void
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(MixperColors.warning.foreground.color)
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

            actions
        }
        .padding(22)
        .frame(minWidth: 440, maxWidth: 540)
    }

    @ViewBuilder
    private var actions: some View {
        switch dialog.kind {
        case .emptyPlaylist:
            HStack(spacing: 10) {
                backToEditButton(prominent: false)
                Spacer(minLength: 8)
                if let addTitle = dialog.addTracksButtonTitle {
                    Button(addTitle) {
                        onAddTracks()
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                    .help("Add Tracks from the Track Library")
                    .accessibilityLabel(addTitle)
                }
            }
        case .allUnavailable:
            HStack(spacing: 10) {
                backToEditButton(prominent: true)
            }
        case .partialUnavailable:
            HStack(spacing: 10) {
                backToEditButton(prominent: true)
                Spacer(minLength: 8)
                if let continueTitle = dialog.continueButtonTitle {
                    Button(continueTitle) {
                        onContinue()
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .help("Go Live skipping unavailable entries; they stay in the Live tracklist marked Unavailable")
                    .accessibilityLabel(continueTitle)
                }
            }
        }
    }

    private func backToEditButton(prominent: Bool) -> some View {
        Group {
            if prominent {
                backToEditButtonBase
                    .buttonStyle(.borderedProminent)
            } else {
                backToEditButtonBase
                    .buttonStyle(.bordered)
            }
        }
        .keyboardShortcut(.cancelAction)
        .frame(minHeight: 44)
        .help("Return to Edit Mode without going Live")
        .accessibilityLabel(dialog.backButtonTitle)
    }

    private var backToEditButtonBase: some View {
        Button(dialog.backButtonTitle) {
            onBackToEdit()
        }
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
                .foregroundStyle(MixperColors.warning.foreground.color)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(MixperColors.warning.surface.color, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        MixperColors.warning.foreground.color.opacity(0.35)
                    )
                )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44, alignment: .leading)
        .background(
            MixperColors.warning.surface.color,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.title), \(row.roleLabel), \(row.cautionText)")
    }
}
