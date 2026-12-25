import SwiftUI

/// Sheet shown when re-adding a Track that already appears in other Playlists.
/// Copies subtitle, brief, and Cues from one chosen prior occurrence per Track;
/// Joins, Edits, role, and title overrides are never copied.
struct ReAddCopyPromptView: View {
    let request: PendingReAddRequest
    let onCancel: () -> Void
    let onConfirm: ([UUID: UUID]) -> Void

    @State private var selections: [UUID: UUID] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Re-add to \(request.playlistName)")
                .font(.headline)
            Text("This Track already appears in other Playlists. Choose a previous placement to copy its subtitle, brief, and Cues, or start blank.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !request.alreadyInPlaylistTitles.isEmpty {
                Label(
                    "Already in \(request.playlistName): \(request.alreadyInPlaylistTitles.joined(separator: ", ")). It will still be added again.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(MixperColors.warning.foreground.color)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(request.candidates) { candidate in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(candidate.trackTitle.isEmpty ? "Untitled Track" : candidate.trackTitle)
                                .font(.callout.weight(.semibold))
                            Picker(
                                "Copy from",
                                selection: Binding<UUID?>(
                                    get: { selections[candidate.trackID] },
                                    set: { newValue in
                                        if let newValue {
                                            selections[candidate.trackID] = newValue
                                        } else {
                                            selections.removeValue(forKey: candidate.trackID)
                                        }
                                    }
                                )
                            ) {
                                Text("Skip — start blank").tag(Optional<UUID>.none)
                                ForEach(candidate.occurrences) { occurrence in
                                    Text("\(occurrence.playlistName) — \(occurrence.entryTitle)")
                                        .tag(Optional(occurrence.id))
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Copy presentation for \(candidate.trackTitle)")
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(maxHeight: 280)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button("Add to Playlist") {
                    onConfirm(selections)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}
