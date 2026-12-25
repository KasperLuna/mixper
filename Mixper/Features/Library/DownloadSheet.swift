import SwiftUI

struct DownloadSheet: View {
    @ObservedObject var viewModel: LibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var urlsText = ""
    @State private var folderID: UUID?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Download Audio")
                .font(.headline)
            Text("Paste YouTube or SoundCloud URLs, one per line. Audio is saved as 320 kbps MP3 into the chosen Source Folder, then imported into the Track Library.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $urlsText)
                .font(.callout)
                .frame(minHeight: 120)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
                )
                .accessibilityLabel("Audio URLs")
            HStack(spacing: 8) {
                Text("Destination")
                    .foregroundStyle(.secondary)
                Picker("Destination Source Folder", selection: $folderID) {
                    ForEach(viewModel.sourceFolders) { folder in
                        Text(folder.path.lastPathComponent).tag(Optional(folder.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                Spacer()
                Text("MP3 · 320 kbps")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Downloads require yt-dlp and ffmpeg installed locally. Spotify URLs are not supported (DRM).")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Start Download") {
                    guard let folderID else {
                        errorMessage = "Choose a Source Folder."
                        return
                    }
                    if let message = viewModel.startDownload(
                        urlsText: urlsText,
                        folderID: folderID
                    ) {
                        errorMessage = message
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.sourceFolders.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 500)
        .onAppear {
            if folderID == nil {
                folderID = viewModel.sourceFolders.first?.id
            }
        }
    }
}
