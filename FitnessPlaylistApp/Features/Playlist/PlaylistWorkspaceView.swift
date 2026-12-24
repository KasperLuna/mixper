import SwiftUI
import AppKit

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
        .frame(minWidth: 1040, minHeight: 620)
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
                    waveformSlot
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
