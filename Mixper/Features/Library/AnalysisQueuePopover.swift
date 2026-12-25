import SwiftUI

/// Analysis Queue popover: active, queued, failed, and completed counts plus
/// the job list with current stage, queue position, and Retry for failures.
/// Stages and indeterminate progress are shown, never fake percentages.
struct AnalysisQueuePopover: View {
    @ObservedObject var monitor: AnalysisMonitor
    @ObservedObject var downloadQueue: DownloadQueue
    let titleForTrack: (UUID) -> String
    let onRetry: (UUID) -> Void
    var onUpdateTools: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Analysis Queue")
                .font(.headline)

            if !downloadQueue.jobs.isEmpty {
                downloadsSection
                Divider()
            }

            HStack(spacing: 14) {
                countBadge("Active", monitor.snapshot.active, color: MixperColors.info.foreground.color)
                countBadge("Queued", monitor.snapshot.queued, color: .secondary)
                countBadge("Failed", monitor.snapshot.failed, color: MixperColors.error.foreground.color)
                countBadge("Completed", monitor.snapshot.completedCount, color: MixperColors.success.foreground.color)
            }

            Divider()

            if monitor.jobs.isEmpty {
                Text("Nothing is waiting for analysis.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(monitor.jobs) { job in
                            jobRow(job)
                            if job.id != monitor.jobs.last?.id {
                                Divider()
                            }
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .padding(14)
        .frame(width: 420)
    }

    private var downloadsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Downloads")
                .font(.subheadline.weight(.semibold))
            ForEach(downloadQueue.jobs) { job in
                HStack(alignment: .top, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        downloadStatusIcon(job.state)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.titleText)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(downloadDetailText(job.state))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        "\(job.titleText), \(downloadDetailText(job.state))"
                    )
                    if case let .failed(error) = job.state, error.offersToolUpdate {
                        Spacer(minLength: 6)
                        Button("Update Tools…") {
                            guard !downloadQueue.hasActiveJobs else { return }
                            onUpdateTools?()
                        }
                        .controlSize(.small)
                        .disabled(downloadQueue.hasActiveJobs)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func downloadStatusIcon(_ state: DownloadJob.State) -> some View {
        switch state {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .running:
            ProgressView()
                .controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }

    private func downloadDetailText(_ state: DownloadJob.State) -> String {
        switch state {
        case .queued:
            return "Queued · MP3 320 kbps"
        case .running:
            return "Downloading MP3 320 kbps…"
        case .completed:
            return "Downloaded · will import from Source Folder"
        case let .failed(error):
            return error.localizedDescription
        }
    }

    private func countBadge(_ label: String, _ count: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(count > 0 ? color : .secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(count)")
    }

    @ViewBuilder
    private func jobRow(_ job: AnalysisJob) -> some View {
        HStack(alignment: .top, spacing: 8) {
            statusIcon(job.state)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(titleForTrack(job.trackID))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(detailText(job))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if case .failed = job.state {
                Button("Retry") {
                    onRetry(job.trackID)
                }
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(titleForTrack(job.trackID)), \(detailText(job))")
    }

    @ViewBuilder
    private func statusIcon(_ state: AnalysisJobState) -> some View {
        switch state {
        case .running:
            ProgressView()
                .controlSize(.small)
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MixperColors.error.foreground.color)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(MixperColors.success.foreground.color)
        }
    }

    private func detailText(_ job: AnalysisJob) -> String {
        switch job.state {
        case .running:
            return "Stage: \(job.stage.displayName)"
        case .queued:
            if let position = job.queuePosition {
                return "Position \(position) · \(job.stage.displayName)"
            }
            return "Queued · \(job.stage.displayName)"
        case let .failed(reason):
            return "Failed: \(reason)"
        case .completed:
            return "Completed"
        }
    }
}
