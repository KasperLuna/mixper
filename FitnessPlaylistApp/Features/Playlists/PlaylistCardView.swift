import SwiftUI
import AppKit

/// Cover-card for one Playlist: mosaic of the first up to four Main Tracks,
/// title, wall-clock Main duration, track count, and an explicit caution
/// indicator when unavailable entries exist.
struct PlaylistCardView: View {
    let card: PlaylistCatalogCard
    let artworkURL: (UUID) -> URL?
    let isTrackUnavailable: (UUID) -> Bool
    let onOpen: () -> Void
    let onRename: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void
    let onSetAutoNormalize: (Bool) -> Void
    let onDropTracks: ([UUID]) -> Void

    @State private var isDropTargeted = false

    var body: some View {
        Button(action: onOpen) {
            cardContent
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .help(card.playlist.name)
        .contextMenu {
            Button("Open", action: onOpen)
            Button("Rename…", action: onRename)
            Button("Duplicate", action: onDuplicate)
            Divider()
            Button("Delete…", role: .destructive, action: onDelete)
            Toggle(
                "Auto Normalize",
                isOn: Binding(
                    get: { card.playlist.autoNormalize },
                    set: { onSetAutoNormalize($0) }
                )
            )
        }
        .dropDestination(for: LibraryTrackDragPayload.self) { payloads, _ in
            let trackIDs = payloads.flatMap(\.trackIDs)
            guard !trackIDs.isEmpty else { return false }
            onDropTracks(trackIDs)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            mosaic
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
                }
                .accessibilityHidden(true)

            Text(card.playlist.name.isEmpty ? "Untitled Playlist" : card.playlist.name)
                .font(.headline)
                .lineLimit(1)
                .foregroundStyle(.primary)

            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
                Text(Self.formatDuration(card.duration))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.secondary)
                Text("\(card.entryCount) \(card.entryCount == 1 ? "track" : "tracks")")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .font(.caption)

            if card.hasUnavailable {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Unavailable Tracks")
                        .foregroundStyle(.orange)
                }
                .font(.caption.weight(.semibold))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Contains unavailable Tracks")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Mosaic

    @ViewBuilder
    private var mosaic: some View {
        let ids = Array(card.coverTrackIDs.prefix(4))
        if ids.isEmpty {
            placeholderTile(icon: "music.note.list")
        } else if ids.count == 1 {
            artworkTile(ids[0])
        } else {
            let columns = [
                GridItem(.flexible(), spacing: 1),
                GridItem(.flexible(), spacing: 1)
            ]
            LazyVGrid(columns: columns, spacing: 1) {
                ForEach(Array(ids.enumerated()), id: \.offset) { _, trackID in
                    artworkTile(trackID)
                }
                ForEach(ids.count..<4, id: \.self) { _ in
                    placeholderTile(icon: "music.note")
                }
            }
        }
    }

    @ViewBuilder
    private func artworkTile(_ trackID: UUID) -> some View {
        if isTrackUnavailable(trackID) {
            placeholderTile(icon: "exclamationmark.triangle.fill")
        } else if let url = artworkURL(trackID), let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        } else {
            placeholderTile(icon: "music.note")
        }
    }

    private func placeholderTile(icon: String) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.22),
                    Color.secondary.opacity(0.16)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Text helpers

    private var accessibilityText: String {
        var parts = [
            card.playlist.name.isEmpty ? "Untitled Playlist" : card.playlist.name,
            Self.formatDuration(card.duration),
            "\(card.entryCount) \(card.entryCount == 1 ? "track" : "tracks")"
        ]
        if card.hasUnavailable {
            parts.append("Contains unavailable Tracks")
        }
        return parts.joined(separator: ", ")
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
