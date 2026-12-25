import SwiftUI

struct DownloadSheet: View {
    @ObservedObject var viewModel: LibraryViewModel
    @ObservedObject private var downloadTools: DownloadToolsModel
    private let autoUpdate: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var urlsText = ""
    @State private var folderID: UUID?
    @State private var errorMessage: String?
    @State private var didAutoUpdate = false

    init(viewModel: LibraryViewModel, autoUpdate: Bool = false) {
        self.viewModel = viewModel
        _downloadTools = ObservedObject(wrappedValue: viewModel.downloadTools)
        self.autoUpdate = autoUpdate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Download Audio")
                .font(.headline)
            Text("Paste audio links from SoundCloud and other supported sites, one per line. Audio is saved as 320 kbps MP3 into the chosen Source Folder, then imported into the Track Library.")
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
            Text("Spotify links are not supported (DRM).")
                .font(.caption)
                .foregroundStyle(.secondary)
            toolStatusArea
            if let notice = downloadTools.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Start Download") {
                    Task { await startDownload() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(downloadTools.isBusy || viewModel.sourceFolders.isEmpty)
            }
            licenseFootnote
        }
        .padding(18)
        .frame(width: 500)
        .onAppear {
            if folderID == nil {
                folderID = viewModel.sourceFolders.first?.id
            }
            if autoUpdate && !didAutoUpdate {
                didAutoUpdate = true
                Task { await viewModel.downloadTools.updateTools() }
            }
        }
    }

    @ViewBuilder
    private var toolStatusArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch downloadTools.state {
            case .checking, .needsInstall:
                Text("yt-dlp and FFmpeg will be downloaded on first use (about \(approximateDownloadSize)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case let .ready(set):
                HStack(alignment: .top, spacing: 8) {
                    Text(readyText(for: set))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Update Tools") {
                        Task { await downloadTools.updateTools() }
                    }
                    .controlSize(.small)
                    .disabled(viewModel.downloadQueue.hasActiveJobs || downloadTools.isBusy)
                }
            case let .installing(progress, _):
                installingStatus(progress)
            case let .failed(message):
                HStack(alignment: .top, spacing: 8) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Retry") {
                        Task { await downloadTools.updateTools() }
                    }
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func installingStatus(_ progress: ToolInstallProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let totalBytes = progress.totalBytes, totalBytes > 0 {
                ProgressView(
                    value: Double(min(progress.downloadedBytes, totalBytes)),
                    total: Double(totalBytes)
                )
                .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            HStack(spacing: 8) {
                Text(installingCaption(progress))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Cancel") {
                    downloadTools.cancel()
                }
                .controlSize(.small)
            }
        }
    }

    private var licenseFootnote: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("yt-dlp (GPLv3+) ·")
                Link("Source", destination: URL(string: "https://github.com/yt-dlp/yt-dlp")!)
            }
            HStack(spacing: 4) {
                Text("FFmpeg (LGPL-2.1+) ·")
                Link("License", destination: URL(string: "https://ffmpeg.org/legal.html")!)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    private var approximateDownloadSize: String {
        ByteCountFormatter.string(
            fromByteCount: Int64(ToolManifest.totalApproximateBytes),
            countStyle: .file
        )
    }

    private func readyText(for set: InstalledToolSet) -> String {
        switch set.source {
        case .managed:
            let ytDlp = set.versions[ToolManifest.ytDlp.id] ?? ToolManifest.ytDlp.version
            let ffmpeg = set.versions[ToolManifest.ffmpeg.id] ?? ToolManifest.ffmpeg.version
            return "yt-dlp \(ytDlp) · FFmpeg \(ffmpeg)"
        case .system:
            return "Using system tools"
        }
    }

    private func installingCaption(_ progress: ToolInstallProgress) -> String {
        let tool = toolDisplayName(progress.toolID)
        switch progress.phase {
        case .downloading:
            return "Downloading \(tool)…"
        case .installing:
            return "Installing \(tool)…"
        }
    }

    private func toolDisplayName(_ toolID: String) -> String {
        switch toolID {
        case ToolManifest.ffmpeg.id: return "FFmpeg"
        case ToolManifest.ytDlp.id: return "yt-dlp"
        default: return toolID
        }
    }

    @MainActor
    private func startDownload() async {
        guard let folderID else {
            errorMessage = "Choose a Source Folder."
            return
        }
        errorMessage = nil
        let outcome = await viewModel.startDownloadAfterPreparingTools(
            urlsText: urlsText,
            folderID: folderID
        )
        switch outcome {
        case .started:
            dismiss()
        case .cancelled:
            break
        case let .failed(message):
            errorMessage = message
        }
    }
}
