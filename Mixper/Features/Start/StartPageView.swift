import SwiftUI

enum StartTab: Hashable {
    case library
    case playlists
}

/// Start Page shell: Track Library is the default tab; the Playlists tab
/// shows the cover-card catalog.
struct StartPageView: View {
    @ObservedObject var library: LibraryViewModel
    @ObservedObject var catalog: PlaylistCatalogViewModel
    @ObservedObject var onboarding: OnboardingStore
    @Binding var tab: StartTab
    let onImportAudio: () -> Void
    let onOpenPlaylist: (UUID) -> Void
    let onShowHelp: () -> Void
    @State private var pendingCreatePlaylist = false

    private var checklistState: OnboardingChecklistState {
        OnboardingChecklistState(
            hasAvailableTrack: library.hasAvailableTracks,
            playlistIDs: catalog.cards.map(\.id),
            playablePlaylistIDs: catalog.cards.filter(\.hasPlayableMainEntry).map(\.id),
            hasEnteredLive: onboarding.hasEnteredLive,
            isDismissed: onboarding.checklistDismissed
        )
    }

    private var libraryTrackStateSignature: [String] {
        library.rows.map { "\($0.id.uuidString):\($0.track.status.rawValue)" }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BrandAssets.image("BrandLockup")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 22)
                    .accessibilityLabel("mixper")
                Picker("Start Page", selection: $tab) {
                    Text("Track Library").tag(StartTab.library)
                    Text("Playlists").tag(StartTab.playlists)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                .accessibilityLabel("Start Page")
                Spacer()
                Button {
                    onShowHelp()
                } label: {
                    Label("Help", systemImage: "questionmark.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Mixper Help")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if checklistState.isVisible {
                OnboardingChecklistView(
                    state: checklistState,
                    onAction: handleChecklistAction,
                    onDismiss: { onboarding.dismissChecklist() }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            Divider()

            switch tab {
            case .library:
                LibraryView(viewModel: library, onImportAudio: onImportAudio)
            case .playlists:
                PlaylistCatalogView(
                    viewModel: catalog,
                    createPlaylistRequest: $pendingCreatePlaylist
                )
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
        .onAppear {
            catalog.reload()
        }
        .onChange(of: tab) { _, newTab in
            if newTab == .playlists {
                catalog.reload()
            }
        }
        .onChange(of: libraryTrackStateSignature) { _, _ in
            catalog.reload()
        }
    }

    private func handleChecklistAction(_ action: OnboardingChecklistAction) {
        switch action {
        case .importAudio:
            onImportAudio()
        case .createPlaylist:
            tab = .playlists
            pendingCreatePlaylist = true
        case let .openPlaylist(id):
            onOpenPlaylist(id)
        }
    }
}
