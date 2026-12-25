import SwiftUI
import AppKit

extension StorageModeChoice {
    var settingTitle: String {
        switch self {
        case .copyDefault: return "Copy files into Mixper (recommended)"
        case .reference: return "Use files where they are"
        }
    }

    var settingSummary: String {
        switch self {
        case .copyDefault:
            return "Keeps its own copy of each audio file. Safe if the original folder moves or is deleted. Uses extra disk space."
        case .reference:
            return "Plays files from this folder without copying. If a file moves or is deleted, its track becomes unavailable. Uses no extra space."
        }
    }

    var rowBadge: String {
        switch self {
        case .copyDefault: return "Copied"
        case .reference: return "Referenced"
        }
    }
}

enum SourceFolderCopy {
    static let header = "Source Folders"
    static let addButtonTitle = "Add a Folder of Music…"
    static let addPanelTitle = "Add a Folder of Music"
    static let addPanelPrompt = "Add Folder"
    static let modeSectionLabel = "How should Mixper use this folder?"
    static let scanGuidance = "Adding a folder scans it now. Mixper watches it for new music and analyzes imported Tracks automatically."
    static let emptyState = "No Source Folders yet. Choose how Mixper should use your folder, then add it."
    static let footer = "Removing a Source Folder keeps your audio files. Tracks can be restored from Deleted, and Playlist entries show them as unavailable."
    static let removalMessage = "Tracks from this Source Folder are removed from the Track Library. Audio files are kept and can be restored from Deleted. Playlist entries become unavailable."
    static let removeButtonTitle = "Remove Folder and Tracks"
    static let cancelButtonTitle = "Cancel"

    static func removalTitle(name: String) -> String {
        "Remove Source Folder “\(name)”?"
    }
}

/// Source Folders popover: configure folders to scan recursively for audio and
/// watch for new files. Copy is the default; reference-in-place is opt-in.
struct SourceFoldersPopover: View {
    @ObservedObject var viewModel: LibraryViewModel
    @State private var isReferenceMode = false
    @State private var isAddingFolder = false
    @State private var pendingRemoval: SourceFolder?

    private var selectedMode: StorageModeChoice {
        isReferenceMode ? .reference : .copyDefault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(SourceFolderCopy.header)
                .font(.headline)

            Button {
                chooseFolder()
            } label: {
                Label(SourceFolderCopy.addButtonTitle, systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isAddingFolder)

            VStack(alignment: .leading, spacing: 8) {
                Text(SourceFolderCopy.modeSectionLabel)
                    .font(.callout.weight(.semibold))
                modeOption(.copyDefault)
                modeOption(.reference)
            }

            Text(SourceFolderCopy.scanGuidance)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if viewModel.sourceFolders.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text(SourceFolderCopy.emptyState)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(viewModel.sourceFolders) { folder in
                            folderRow(folder)
                            if folder.id != viewModel.sourceFolders.last?.id {
                                Divider()
                            }
                        }
                    }
                }
                .frame(maxHeight: 300)
            }

            Text(SourceFolderCopy.footer)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 460)
        .confirmationDialog(
            Text(SourceFolderCopy.removalTitle(name: pendingRemoval.map(folderName) ?? "")),
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { folder in
            Button(SourceFolderCopy.removeButtonTitle, role: .destructive) {
                viewModel.removeSourceFolder(id: folder.id)
                pendingRemoval = nil
            }
            Button(SourceFolderCopy.cancelButtonTitle, role: .cancel) {
                pendingRemoval = nil
            }
        } message: { _ in
            Text(SourceFolderCopy.removalMessage)
        }
    }

    private func modeOption(_ mode: StorageModeChoice) -> some View {
        let isSelected = mode == selectedMode
        return Button {
            isReferenceMode = mode == .reference
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.settingTitle)
                        .font(.callout.weight(.medium))
                    Text(mode.settingSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func folderRow(_ folder: SourceFolder) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "folder.fill")
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(folderName(folder))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(folder.path.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(folder.mode.rowBadge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                    Text(scanLabel(folder.lastScanAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            Button {
                Task { await viewModel.scanSourceFolder(id: folder.id) }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
                    .frame(minWidth: 24, minHeight: 24)
            }
            .buttonStyle(.borderless)
            .help("Scan Source Folder Now")
            .accessibilityLabel("Scan Source Folder Now")
            Button {
                pendingRemoval = folder
            } label: {
                Label("Remove…", systemImage: "minus.circle")
                    .frame(minWidth: 24, minHeight: 24)
            }
            .buttonStyle(.borderless)
            .help("Remove Source Folder and its Tracks")
            .accessibilityLabel("Remove Source Folder and its Tracks")
        }
        .accessibilityElement(children: .contain)
    }

    private func folderName(_ folder: SourceFolder) -> String {
        folder.path.lastPathComponent.isEmpty ? folder.path.path : folder.path.lastPathComponent
    }

    private func scanLabel(_ date: Date?) -> String {
        guard let date else { return "Not scanned yet" }
        return "Scanned \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = SourceFolderCopy.addPanelTitle
        panel.prompt = SourceFolderCopy.addPanelPrompt
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let mode = selectedMode
        isAddingFolder = true
        Task {
            await viewModel.addSourceFolder(url: url, mode: mode)
            isAddingFolder = false
        }
    }
}
