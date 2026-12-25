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
    @Binding var tab: StartTab
    @ObservedObject var onboarding: OnboardingStore
    let onImportAudio: () -> Void
    let onOpenPlaylist: (UUID) -> Void
    @State private var pendingCreatePlaylist = false
    @AppStorage(AppAppearance.storageKey)
    private var appearanceRaw = AppAppearance.defaultAppearance.rawValue

    private var checklistState: OnboardingChecklistState {
        OnboardingChecklistState(
            hasAvailableTrack: library.hasAvailableTracks,
            playlistIDs: catalog.cards.map(\.id),
            playablePlaylistIDs: catalog.cards.filter(\.hasPlayableMainEntry).map(\.id),
            hasEnteredLive: onboarding.hasEnteredLive,
            isDismissed: onboarding.checklistDismissed
        )
    }

    private var appearanceSelection: Binding<String> {
        Binding(
            get: { AppAppearance.resolved(rawValue: appearanceRaw).rawValue },
            set: { appearanceRaw = AppAppearance.resolved(rawValue: $0).rawValue }
        )
    }

    private var appearanceName: String {
        AppAppearance.resolved(rawValue: appearanceRaw).displayName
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
                Text("Appearance: \(appearanceName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Picker("Appearance", selection: appearanceSelection) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 130)
                .accessibilityLabel("Appearance")
                .accessibilityValue(appearanceName)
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
