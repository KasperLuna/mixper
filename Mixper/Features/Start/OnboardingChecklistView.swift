import SwiftUI
import AppKit

struct OnboardingChecklistView: View {
    let state: OnboardingChecklistState
    let onAction: (OnboardingChecklistAction) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up your first class")
                        .font(.headline)
                    Text("\(state.completedCount) of 4 complete")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Dismiss Setup") {
                    onDismiss()
                }
                .buttonStyle(.link)
            }

            ForEach(state.items) { item in
                row(item)
            }
        }
        .padding(14)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10)
        )
    }

    private func row(_ item: OnboardingChecklistItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(
                    item.isCompleted
                        ? MixperColors.success.foreground.color
                        : Color.secondary
                )
                .accessibilityLabel(item.isCompleted ? "Completed" : "Not completed")
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.headline)
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let action = item.action {
                Button(actionTitle(action)) {
                    onAction(action)
                }
                .controlSize(.small)
            }
        }
    }

    private func actionTitle(_ action: OnboardingChecklistAction) -> String {
        switch action {
        case .importAudio:
            return "Import Audio Files…"
        case .createPlaylist:
            return "New Playlist"
        case .openPlaylist:
            return "Open Playlist"
        }
    }
}
