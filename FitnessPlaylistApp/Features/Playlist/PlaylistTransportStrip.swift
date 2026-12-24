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

struct PlaylistTransportStrip: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    var isPlaying: Bool = false
    var playheadProgress: Double = 0
    var classRemainingSeconds: Double? = nil
    var onBack: (() -> Void)? = nil
    var onTogglePlayPause: (() -> Void)? = nil
    var onPrevious: (() -> Void)? = nil
    var onNext: (() -> Void)? = nil
    var onScrub: ((Double) -> Void)? = nil
    var onModeChange: ((WorkspaceMode) -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            backButton
            Text(playlistTitle)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: 190, alignment: .leading)
                .help(playlistTitle)
                .accessibilityLabel("Playlist \(playlistTitle)")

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
                if let onPrevious {
                    onPrevious()
                } else {
                    viewModel.selectPreviousEntry()
                }
            }

            WorkspaceGlyphButton(
                systemName: displayIsPlaying ? "pause.fill" : "play.fill",
                label: displayIsPlaying ? "Pause" : "Play",
                helpText: displayIsPlaying ? "Pause preview" : "Play preview from the playhead"
            ) {
                if let onTogglePlayPause {
                    onTogglePlayPause()
                } else {
                    viewModel.editPreview.togglePlay()
                }
            }

            WorkspaceGlyphButton(
                systemName: "forward.end.fill",
                label: "Next Track",
                helpText: "Select the next Track without playing"
            ) {
                if let onNext {
                    onNext()
                } else {
                    viewModel.selectNextEntry()
                }
            }

            TransportScrubber(progress: displayProgress, onScrub: handleScrub)

            classRemainingView

            ModeSwitch(mode: viewModel.mode) { newMode in
                if let onModeChange {
                    onModeChange(newMode)
                } else {
                    viewModel.mode = newMode
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
        .onReceive(Self.ticker) { _ in
            guard viewModel.editPreview.isPlaying else { return }
            viewModel.editPreview.tickPosition()
        }
    }

    private static let ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    private var displayIsPlaying: Bool {
        onTogglePlayPause == nil ? viewModel.editPreview.isPlaying : isPlaying
    }

    private var displayProgress: Double {
        if onScrub != nil { return playheadProgress }
        let preview = viewModel.editPreview
        guard preview.duration > 0 else { return 0 }
        return min(max(preview.effectivePosition / preview.duration, 0), 1)
    }

    private func handleScrub(_ fraction: Double) {
        if let onScrub {
            onScrub(fraction)
        } else {
            let preview = viewModel.editPreview
            preview.seek(effectiveTime: fraction * preview.duration)
        }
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
                .font(.callout.weight(.medium))
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Back to Playlists")
        .accessibilityLabel("Back to Playlists")
    }

    private var classRemainingView: some View {
        let remaining = clampedRemaining
        return VStack(alignment: .trailing, spacing: 0) {
            Text(Self.formatDuration(remaining))
                .font(.callout.weight(.semibold).monospacedDigit())
            Text("remaining")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 58, alignment: .trailing)
        .help("Class time remaining")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Class time remaining \(Self.formatDuration(remaining))")
    }

    private var clampedRemaining: Double {
        let value = classRemainingSeconds
            ?? viewModel.classRemaining(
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

private struct TransportScrubber: View {
    let progress: Double
    let onScrub: ((Double) -> Void)?

    var body: some View {
        GeometryReader { proxy in
            let fraction = clampedProgress
            let width = max(proxy.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.22))
                    .frame(height: 6)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: width * fraction, height: 6)
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 12, height: 12)
                    .offset(x: max(width * fraction - 6, 0))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard let onScrub else { return }
                        let raw = value.location.x / width
                        onScrub(Double(min(max(raw, 0), 1)))
                    }
            )
        }
        .frame(minWidth: 120, minHeight: 44)
        .accessibilityElement()
        .accessibilityLabel("Playback scrubber")
        .accessibilityValue("\(Int((clampedProgress * 100).rounded()))%")
        .help("Waveform scrubber")
    }

    private var clampedProgress: Double {
        guard progress.isFinite else { return 0 }
        return min(max(progress, 0), 1)
    }
}

private struct ModeSwitch: View {
    let mode: WorkspaceMode
    let onChange: (WorkspaceMode) -> Void

    var body: some View {
        HStack(spacing: 2) {
            button(.edit, title: "Edit", systemName: "pencil")
            button(.live, title: "Live", systemName: "play.circle")
        }
        .padding(2)
        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
        .help("Switch between Edit Mode and Live")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit or Live mode")
    }

    private func button(
        _ target: WorkspaceMode,
        title: String,
        systemName: String
    ) -> some View {
        let selected = mode == target
        return Button {
            onChange(target)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption.weight(selected ? .bold : .medium))
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 58, minHeight: 44)
            .contentShape(Rectangle())
            .background(
                selected ? Color.accentColor.opacity(0.22) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1)
            }
            .foregroundStyle(Color.primary)
        }
        .buttonStyle(.plain)
        .help(target == .edit ? "Edit Mode" : "Live Mode")
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
