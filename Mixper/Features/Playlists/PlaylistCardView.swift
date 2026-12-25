import SwiftUI
import AppKit
import UniformTypeIdentifiers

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
    var isEditingName: Bool = false
    var nameDraft: Binding<String> = .constant("")
    var onCommitName: (() -> Void)? = nil
    var onCancelName: (() -> Void)? = nil

    @State private var isDropTargeted = false

    var body: some View {
        Group {
            if isEditingName {
                cardContent
            } else {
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
            }
        }
        .onDrop(of: [.plainText], isTargeted: $isDropTargeted) { providers in
            guard providers.contains(where: {
                $0.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
            }) else { return false }
            LibraryTrackDragPayload.loadTrackIDs(from: providers) { trackIDs in
                onDropTracks(trackIDs)
            }
            return true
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

            if isEditingName {
                InlineNameField(
                    text: nameDraft,
                    onCommit: { onCommitName?() },
                    onCancel: { onCancelName?() }
                )
                .frame(minHeight: 20)
            } else {
                Text(card.playlist.name.isEmpty ? "Untitled Playlist" : card.playlist.name)
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            }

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
                        .foregroundStyle(MixperColors.warning.foreground.color)
                    Text("Unavailable Tracks")
                        .foregroundStyle(MixperColors.warning.foreground.color)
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

private struct InlineNameField: NSViewRepresentable {
    @Binding var text: String
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 13, weight: .semibold)
        field.placeholderString = "Playlist name"
        field.setAccessibilityLabel("Playlist name")
        context.coordinator.field = field
        context.coordinator.installMouseMonitor()
        DispatchQueue.main.async {
            if let window = field.window {
                window.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    field.window?.makeFirstResponder(field)
                    field.currentEditor()?.selectAll(nil)
                }
            }
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    static func dismantleNSView(_ nsView: NSTextField, coordinator: Coordinator) {
        coordinator.uninstallMouseMonitor()
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineNameField
        weak var field: NSTextField?
        private var finished = false
        private var mouseMonitor: Any?

        init(_ parent: InlineNameField) {
            self.parent = parent
        }

        func installMouseMonitor() {
            guard mouseMonitor == nil else { return }
            mouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self,
                      !self.finished,
                      let field = self.field,
                      let window = field.window,
                      event.window === window else {
                    return event
                }
                let point = field.convert(event.locationInWindow, from: nil)
                if !field.bounds.contains(point) {
                    self.finish(commit: true)
                }
                return event
            }
        }

        func uninstallMouseMonitor() {
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                finish(commit: true)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                finish(commit: false)
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            finish(commit: true)
        }

        private func finish(commit: Bool) {
            guard !finished else { return }
            finished = true
            uninstallMouseMonitor()
            if commit, let field {
                parent.text = field.stringValue
            }
            if commit {
                parent.onCommit()
            } else {
                parent.onCancel()
            }
        }

        deinit {
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
            }
        }
    }
}
