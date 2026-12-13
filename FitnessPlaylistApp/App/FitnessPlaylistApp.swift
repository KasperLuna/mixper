import SwiftUI

@main
struct FitnessPlaylistApp: App {
    @StateObject private var shell = AppShell()

    var body: some Scene {
        WindowGroup {
            AppShellView(shell: shell)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Toggle("Freeze Updates", isOn: Binding(
                    get: { shell.updatesFrozen },
                    set: { shell.setUpdatesFrozen($0) }
                ))
            }
        }
    }
}
