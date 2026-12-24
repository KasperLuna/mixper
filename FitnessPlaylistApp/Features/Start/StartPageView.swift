import SwiftUI

enum StartTab: Hashable {
    case library
    case playlists
}

/// Start Page shell: Track Library is the default tab; the Playlists catalog
/// replaces the placeholder in Task 8.
struct StartPageView: View {
    @ObservedObject var library: LibraryViewModel
    @State private var tab: StartTab = .library

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Start Page", selection: $tab) {
                    Text("Track Library").tag(StartTab.library)
                    Text("Playlists").tag(StartTab.playlists)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                .accessibilityLabel("Start Page")
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            switch tab {
            case .library:
                LibraryView(viewModel: library)
            case .playlists:
                playlistsPlaceholder
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
    }

    private var playlistsPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Playlists")
                .font(.title3.weight(.semibold))
            Text("Your Playlist catalog will appear here.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
