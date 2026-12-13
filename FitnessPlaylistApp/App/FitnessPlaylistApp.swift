import SwiftUI

@main
struct FitnessPlaylistApp: App {
    @StateObject private var shell = AppShell()

    var body: some Scene {
        WindowGroup {
            AppShellView(shell: shell)
        }
        .windowResizability(.contentMinSize)
    }
}
