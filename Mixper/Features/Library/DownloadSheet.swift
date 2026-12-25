import SwiftUI

struct DownloadSheet: View {
    @ObservedObject var viewModel: LibraryViewModel
    @ObservedObject private var downloadTools: DownloadToolsModel
    @ObservedObject private var downloadQueue: DownloadQueue
    private let autoUpdate: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var urlsText = ""
    @State private var folderID: UUID?
    @State private var errorMessage: String?
    @State private var didAutoUpdate = false
    @State private var startTask: Task<Void, Never>?

    init(viewModel: LibraryViewModel, autoUpdate: Bool = false) {
        self.viewModel = viewModel
        _downloadTools = ObservedObject(wrappedValue: viewModel.downloadTools)
        _downloadQueue = ObservedObject(wrappedValue: viewModel.downloadQueue)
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
            if let errorMessage, !isShownInToolStatus(errorMessage) {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    cancelAndDismiss()
                }
                .disabled(downloadTools.isBusy || startTask != nil)
                Button("Start Download") {
                    beginStartDownload()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    downloadTools.isBusy
                        || startTask != nil
                        || viewModel.sourceFolders.isEmpty
                )
            }
            licenseFootnote
        }
        .padding(18)
        .frame(width: 500)
        .interactiveDismissDisabled(downloadTools.isBusy || startTask != nil)
        .onAppear {
            if folderID == nil {
                folderID = viewModel.sourceFolders.first?.id
            }
            startAutoUpdateIfAllowed()
        }
        .onChange(of: downloadQueue.hasActiveJobs) { _, _ in
            startAutoUpdateIfAllowed()
        }
        .onDisappear {
            cancelPendingWork()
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
                        Task { await runToolUpdate() }
                    }
                    .controlSize(.small)
                    .disabled(
                        !DownloadSheet.canUpdateTools(
                            hasActiveJobs: downloadQueue.hasActiveJobs,
                            isBusy: downloadTools.isBusy
                        )
                    )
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
                        Task { await runToolUpdate() }
                    }
                    .controlSize(.small)
                    .disabled(
                        !DownloadSheet.canUpdateTools(
                            hasActiveJobs: downloadQueue.hasActiveJobs,
                            isBusy: downloadTools.isBusy
                        )
                    )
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

    static func canUpdateTools(hasActiveJobs: Bool, isBusy: Bool) -> Bool {
        !hasActiveJobs && !isBusy
    }

    static func shouldStartAutoUpdate(
        autoUpdate: Bool,
        didAutoUpdate: Bool,
        hasActiveJobs: Bool
    ) -> Bool {
        autoUpdate && !didAutoUpdate && !hasActiveJobs
    }

    private func startAutoUpdateIfAllowed() {
        guard DownloadSheet.shouldStartAutoUpdate(
            autoUpdate: autoUpdate,
            didAutoUpdate: didAutoUpdate,
            hasActiveJobs: downloadQueue.hasActiveJobs
        ) else {
            return
        }
        didAutoUpdate = true
        Task { await runToolUpdate() }
    }

    @MainActor
    private func runToolUpdate() async {
        guard DownloadSheet.canUpdateTools(
            hasActiveJobs: downloadQueue.hasActiveJobs,
            isBusy: downloadTools.isBusy
        ) else {
            return
        }
        errorMessage = nil
        await downloadTools.updateTools()
        if downloadTools.isReady {
            errorMessage = nil
        }
    }

    private func isShownInToolStatus(_ message: String) -> Bool {
        if case let .failed(statusMessage) = downloadTools.state {
            return statusMessage == message
        }
        return false
    }

    private func beginStartDownload() {
        guard startTask == nil else { return }
        errorMessage = nil
        startTask = Task {
            await startDownload()
        }
    }

    private func cancelAndDismiss() {
        cancelPendingWork()
        dismiss()
    }

    private func cancelPendingWork() {
        startTask?.cancel()
        startTask = nil
        downloadTools.cancel()
    }

    @MainActor
    private func startDownload() async {
        defer { startTask = nil }
        guard !Task.isCancelled else { return }
        guard let folderID else {
            errorMessage = "Choose a Source Folder."
            return
        }
        errorMessage = nil
        let outcome = await viewModel.startDownloadAfterPreparingTools(
            urlsText: urlsText,
            folderID: folderID
        )
        guard !Task.isCancelled else {
            if downloadTools.isBusy {
                downloadTools.cancel()
            }
            return
        }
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
