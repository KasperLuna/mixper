import SwiftUI

@main
struct Mixper: App {
    @StateObject private var shell = AppShell()
    @AppStorage(AppAppearance.storageKey)
    private var appearanceRaw = AppAppearance.defaultAppearance.rawValue

    private var appearanceSelection: Binding<String> {
        Binding(
            get: { AppAppearance.resolved(rawValue: appearanceRaw).rawValue },
            set: { appearanceRaw = AppAppearance.resolved(rawValue: $0).rawValue }
        )
    }

    private var appearanceScheme: ColorScheme? {
        AppAppearance.resolved(rawValue: appearanceRaw).colorScheme
    }

    var body: some Scene {
        WindowGroup {
            AppShellView(shell: shell)
                .preferredColorScheme(appearanceScheme)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .help) {
                Button("Mixper Help") { shell.showHelp() }
                    .keyboardShortcut("?", modifiers: .command)
            }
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
                Picker("Appearance", selection: appearanceSelection) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance.rawValue)
                    }
                }
                Divider()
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
