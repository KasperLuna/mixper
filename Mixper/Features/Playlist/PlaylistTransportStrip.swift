import SwiftUI
import Combine

struct WorkspaceGlyphButton: View {
    let systemName: String
    let label: String
    var helpText: String? = nil
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .background(
                    isHovered && !isDisabled
                        ? Color.secondary.opacity(0.14)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
        .help(helpText ?? label)
        .accessibilityLabel(label)
    }
}

struct EditTopBand: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    @ObservedObject var layout: WorkspaceLayoutStore
    var onBack: (() -> Void)? = nil
    var onModeChange: ((WorkspaceMode) -> Void)? = nil

    var body: some View {
        WorkspaceTopBand(
            height: $layout.topBandHeight,
            background: Color(nsColor: .controlBackgroundColor)
        ) {
            VStack(spacing: 4) {
                headerRow
                mainRow
                metaRow
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
        .onReceive(Self.ticker) { _ in
            guard viewModel.editPreview.isPlaying else { return }
            viewModel.editPreview.tickPosition()
        }
    }

    private static let ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    // MARK: - Rows

    private var headerRow: some View {
        HStack(spacing: 8) {
            backButton
            Text(playlistTitle)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: 220, alignment: .leading)
                .help(playlistTitle)
                .accessibilityLabel("Playlist \(playlistTitle)")
            Spacer(minLength: 8)
            Label("Edit Mode", systemImage: "pencil")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Current mode: Edit Mode")
            goLiveButton
        }
        .frame(height: 28)
    }

    private var goLiveButton: some View {
        Group {
            if viewModel.snapshot.entries.isEmpty {
                goLiveButtonBase
                    .buttonStyle(.bordered)
            } else {
                goLiveButtonBase
                    .buttonStyle(.borderedProminent)
            }
        }
        .help("Check this Playlist and start Live")
        .accessibilityLabel("Go Live")
    }

    private var goLiveButtonBase: some View {
        Button {
            viewModel.requestLiveMode()
            onModeChange?(viewModel.mode)
        } label: {
            Label("Go Live", systemImage: "play.circle.fill")
                .font(.callout.weight(.medium))
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        }
    }

    private var mainRow: some View {
        HStack(spacing: 8) {
            controlColumn
            waveformBox
            waveformActions
        }
        .frame(maxHeight: .infinity)
    }

    private var controlColumn: some View {
        HStack(spacing: 2) {
            WorkspaceGlyphButton(
                systemName: "arrow.uturn.backward",
                label: "Undo",
                helpText: "Undo (⌘Z)",
                isDisabled: !viewModel.canUndo || viewModel.mode == .live
            ) {
                viewModel.undo()
            }

            WorkspaceGlyphButton(
                systemName: "arrow.uturn.forward",
                label: "Redo",
                helpText: "Redo (⇧⌘Z)",
                isDisabled: !viewModel.canRedo || viewModel.mode == .live
            ) {
                viewModel.redo()
            }

            WorkspaceGlyphButton(
                systemName: "backward.end.fill",
                label: "Previous Track",
                helpText: "Select the previous Track without playing"
            ) {
                viewModel.selectPreviousEntry()
            }

            WorkspaceGlyphButton(
                systemName: viewModel.editPreview.isPlaying ? "pause.fill" : "play.fill",
                label: viewModel.editPreview.isPlaying ? "Pause" : "Play",
                helpText: viewModel.editPreview.isPlaying
                    ? "Pause preview"
                    : "Play preview from the playhead"
            ) {
                viewModel.toggleEditPreviewPlayback()
            }

            WorkspaceGlyphButton(
                systemName: "forward.end.fill",
                label: "Next Track",
                helpText: "Select the next Track without playing"
            ) {
                viewModel.selectNextEntry()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var waveformBox: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                SharedWaveformPanel(
                    editor: viewModel.waveformEditor,
                    isInteractive: viewModel.mode == .edit,
                    placeholderText: "Select a Track",
                    unavailableMessage: editUnavailableMessage,
                    onSelectHit: { hit in
                        guard viewModel.canAnnotateWaveform else { return }
                        viewModel.handleWaveformHit(hit)
                    },
                    onSelectionManipulationEnded: { range in
                        _ = viewModel.commitWaveformSelectionManipulation(range)
                    }
                )
                .frame(width: proxy.size.width, height: proxy.size.height)

                if let caption = waveformCaption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.regularMaterial, in: Capsule())
                        .allowsHitTesting(false)
                        .accessibilityLabel(caption)
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: .infinity,
                            alignment: .bottomLeading
                        )
                        .padding(6)
                        .allowsHitTesting(false)
                }

                let anchorX = min(
                    max(CGFloat(viewModel.waveformPopoverAnchorNormalizedX) * proxy.size.width, 0),
                    proxy.size.width
                )
                Color.clear
                    .frame(width: 1, height: 1)
                    .popover(
                        isPresented: Binding(
                            get: { viewModel.waveformPopover != nil },
                            set: { presented in
                                if !presented {
                                    viewModel.dismissWaveformPopover(clearSelection: false)
                                }
                            }
                        ),
                        attachmentAnchor: .rect(.bounds),
                        arrowEdge: .bottom
                    ) {
                        if let popover = viewModel.waveformPopover {
                            WorkspaceWaveformPopoverView(viewModel: viewModel, popover: popover)
                                .id(popover.id)
                        }
                    }
                    .position(x: anchorX, y: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(viewModel.waveformEditor.$selectionPopover) { request in
            viewModel.presentSelectionPopover(request)
        }
    }

    private var waveformCaption: String? {
        guard viewModel.mode == .edit,
              let entryID = viewModel.selectedEntryID,
              let track = viewModel.track(for: entryID),
              track.status == .present else {
            return nil
        }
        if viewModel.isWaveformReady {
            return "Drag across the waveform to select a range for a Cue, Segment, Hard Cut, or Volume change."
        }
        return "Waiting for analysis — waveform range actions unlock when analysis finishes."
    }

    private var waveformActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                viewModel.presentCueAtPlayhead()
            } label: {
                Label("Add Cue at playhead", systemImage: "plus.circle")
                    .font(.caption)
                    .lineLimit(1)
            }
            .disabled(!viewModel.canAnnotateWaveform)
            .help("Add a point Cue at the playhead’s original track time")
            .accessibilityLabel("Add Cue at playhead")

            if viewModel.waveformEditor.selection != nil {
                Button("Clear selection") {
                    viewModel.dismissWaveformPopover(clearSelection: true)
                }
                .buttonStyle(.link)
                .font(.caption)
                .accessibilityLabel("Clear waveform selection")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 120, alignment: .leading)
    }

    private var metaRow: some View {
        HStack(spacing: 8) {
            Text("\(Self.formatDuration(clampedRemaining)) remaining")
                .font(.caption.weight(.semibold).monospacedDigit())
                .help("Class time remaining")
                .accessibilityLabel("Class time remaining \(Self.formatDuration(clampedRemaining))")
            Spacer(minLength: 8)
            previewVolumeControl
            outputBadge
        }
        .frame(height: 18)
    }


    private var previewVolumeControl: some View {
        HStack(spacing: 4) {
            Image(systemName: viewModel.editPreview.volumeDB <= -30 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { viewModel.editPreview.volumeDB },
                    set: { viewModel.setPreviewVolume($0) }
                ),
                in: -40...0,
                step: 1
            )
            .controlSize(.small)
            .frame(width: 96)
            .accessibilityLabel("Preview volume")
            .accessibilityValue(String(format: "%.0f dB", viewModel.editPreview.volumeDB))
            Text(String(format: "%.0f dB", viewModel.editPreview.volumeDB))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)
        }
        .disabled(viewModel.editPreview.duration <= 0)
        .help("Preview playback volume")
    }

    private var outputBadge: some View {
        let output = viewModel.output
        return HStack(spacing: 4) {
            Image(systemName: output.isWireless ? "exclamationmark.triangle.fill" : "cable.connector")
                .font(.caption2)
                .foregroundStyle(output.isWireless ? MixperColors.warning.foreground.color : Color.secondary)
                .accessibilityHidden(true)
            Text(output.name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Text("· \(output.latencyClass)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .help("Output: \(output.name) · \(output.latencyClass)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Output \(output.name), \(output.latencyClass)")
    }

    // MARK: - Helpers

    private var editUnavailableMessage: String? {
        guard let entryID = viewModel.selectedEntryID,
              let entry = viewModel.snapshot.entries.first(where: { $0.id == entryID }) else {
            return nil
        }
        if let track = viewModel.tracksByID[entry.trackID], track.status == .present {
            return nil
        }
        return "Unavailable"
    }

    private var playlistTitle: String {
        let name = viewModel.snapshot.playlist.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Untitled Playlist" : name
    }

    private var backButton: some View {
        Button {
            onBack?()
        } label: {
            Label("Back to Playlists", systemImage: "chevron.left")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 6)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Back to Playlists")
        .accessibilityLabel("Back to Playlists")
    }

    private var clampedRemaining: Double {
        let value = viewModel.classRemaining(
            for: viewModel.selectedEntryID,
            effectivePosition: viewModel.editPreview.effectivePosition
        )
        guard value.isFinite else { return 0 }
        return max(value, 0)
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

