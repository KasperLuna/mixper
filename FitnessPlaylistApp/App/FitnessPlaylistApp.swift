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
            CommandGroup(after: .newItem) {
                Button("Import Audio Files…") {
                    shell.importAudioFiles(mode: .copyDefault)
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!shell.importMenuEnabled)
                Button("Import Audio Files as References…") {
                    shell.importAudioFiles(mode: .reference)
                }
                .disabled(!shell.importMenuEnabled)
            }
            CommandGroup(after: .appInfo) {
                Toggle("Freeze Updates", isOn: Binding(
                    get: { shell.updatesFrozen },
                    set: { shell.setUpdatesFrozen($0) }
                ))
                Divider()
                Button("Check for Updates…") {
                    shell.checkForUpdates()
                }
                .disabled(shell.isLiveActive || shell.updateFlow.isBusy)
                Button("Roll Back to Previous Version…") {
                    shell.rollBackToPreviousVersion()
                }
                .disabled(shell.isLiveActive || shell.updateFlow.isBusy)
                Button("Export Diagnostics…") {
                    shell.exportDiagnostics()
                }
            }
        }
    }
}
