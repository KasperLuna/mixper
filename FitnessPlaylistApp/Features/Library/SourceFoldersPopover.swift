import SwiftUI
import AppKit

/// Source Folders popover: configure folders to scan recursively for audio and
/// watch for new files. Copy is the default; reference-in-place is opt-in.
struct SourceFoldersPopover: View {
    @ObservedObject var viewModel: LibraryViewModel
    @State private var isReferenceMode = false
    @State private var isAddingFolder = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Source Folders")
                .font(.headline)

            HStack(spacing: 8) {
                Picker("Import Mode", selection: $isReferenceMode) {
                    Text("Copy into Library").tag(false)
                    Text("Reference in place").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Button {
                    chooseFolder()
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .disabled(isAddingFolder)
            }

            if viewModel.sourceFolders.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text("No Source Folders configured.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Add a folder to scan existing audio and watch for new files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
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

            Text("Removing a Source Folder stops future scans and never deletes Tracks or source files.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 460)
    }

    private func folderRow(_ folder: SourceFolder) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "folder.fill")
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.path.lastPathComponent.isEmpty ? folder.path.path : folder.path.lastPathComponent)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(folder.path.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(modeLabel(folder.mode))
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
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Scan Now")
            .accessibilityLabel("Scan Source Folder Now")
            Button {
                viewModel.removeSourceFolder(id: folder.id)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove Source Folder (keeps Tracks)")
            .accessibilityLabel("Remove Source Folder, keeps Tracks")
        }
        .accessibilityElement(children: .contain)
    }

    private func modeLabel(_ mode: StorageModeChoice) -> String {
        switch mode {
        case .copyDefault: return "Copy"
        case .reference: return "Reference"
        }
    }

    private func scanLabel(_ date: Date?) -> String {
        guard let date else { return "Never scanned" }
        return "Scanned \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = isReferenceMode
            ? "Add Source Folder (Reference)"
            : "Add Source Folder"
        panel.prompt = "Add Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let mode: StorageModeChoice = isReferenceMode ? .reference : .copyDefault
        isAddingFolder = true
        Task {
            await viewModel.addSourceFolder(url: url, mode: mode)
            isAddingFolder = false
        }
    }
}
