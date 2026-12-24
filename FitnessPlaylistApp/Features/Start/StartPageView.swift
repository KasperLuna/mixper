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
                PlaylistCatalogView(viewModel: catalog)
            }
        }
        .frame(minWidth: 1040, minHeight: 680)
        .onChange(of: tab) { _, newTab in
            if newTab == .playlists {
                catalog.reload()
            }
        }
    }
}
