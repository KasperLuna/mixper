import SwiftUI
import AppKit
import UniformTypeIdentifiers

private enum PlaylistEntryDrag {
    static let acceptedTypes: [UTType] = [.utf8PlainText, .text]

    static func provider(for entryID: UUID) -> NSItemProvider {
        NSItemProvider(object: entryID.uuidString as NSString)
    }

    static func loadEntryID(
        from provider: NSItemProvider,
        completion: @escaping @MainActor (UUID?) -> Void
    ) {
        provider.loadObject(ofClass: NSString.self) { object, _ in
            let string = (object as? NSString).map { $0 as String }
            let id = string.flatMap { UUID(uuidString: $0) }
            Task { @MainActor in completion(id) }
        }
    }
}

struct PlaylistTracklistView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    var onShowInFinder: ((Track) -> Void)? = nil
    var onLocateTrack: ((UUID) -> Void)? = nil
    var onShowTrackInfo: ((UUID) -> Void)? = nil
    var onImportAudio: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(viewModel.tracklistSections) { section in
                        TracklistSectionView(
                            viewModel: viewModel,
                            section: section,
                            lastEntryID: lastEntryID,
                            onShowInFinder: onShowInFinder,
                            onLocateTrack: onLocateTrack,
                            onShowTrackInfo: onShowTrackInfo
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var lastEntryID: UUID? {
        viewModel.snapshot.entries.last?.id
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                addTracksButton
                Spacer(minLength: 0)
                Text("Tracklist")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search titles, notes, cues", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 8) {
                Toggle(
                    AutoNormalizeCopy.title,
                    isOn: Binding(
                        get: { viewModel.snapshot.playlist.autoNormalize },
                        set: { viewModel.setAutoNormalize($0) }
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(AutoNormalizeCopy.explanation)
                .accessibilityValue(viewModel.snapshot.playlist.autoNormalize ? "On" : "Off")
                Text(viewModel.snapshot.playlist.autoNormalize ? "On" : "Off")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(
                        "Auto Normalize \(viewModel.snapshot.playlist.autoNormalize ? "On" : "Off")"
                    )
                Spacer(minLength: 0)
            }
            Text(AutoNormalizeCopy.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var addTracksButton: some View {
        Group {
            if viewModel.snapshot.entries.isEmpty {
                addTracksButtonBase
                    .buttonStyle(.borderedProminent)
            } else {
                addTracksButtonBase
                    .buttonStyle(.bordered)
            }
        }
        .help("Add Tracks from the Track Library")
        .accessibilityLabel("Add Tracks")
        .popover(isPresented: $viewModel.isAddTracksPickerPresented, arrowEdge: .trailing) {
            AddTracksPickerView(
                viewModel: viewModel,
                onImportAudio: onImportAudio,
                onCancel: { viewModel.isAddTracksPickerPresented = false }
            ) { trackIDs, role in
                viewModel.requestAddTracks(trackIDs, role: role)
                viewModel.isAddTracksPickerPresented = false
            }
        }
    }

    private var addTracksButtonBase: some View {
        Button {
            viewModel.presentAddTracksPicker()
        } label: {
            Label("Add Tracks", systemImage: "plus")
                .font(.callout.weight(.medium))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }
}

private struct TracklistSectionView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    let section: PlaylistTracklistSection
    let lastEntryID: UUID?
    let onShowInFinder: ((Track) -> Void)?
    let onLocateTrack: ((UUID) -> Void)?
    let onShowTrackInfo: ((UUID) -> Void)?

    @State private var isEntryDropTargeted = false

    private var emptySectionMessage: String {
        switch section.role {
        case .main:
            return "No Main entries. Use Add Tracks to add from the Track Library."
        case .walkIn, .walkOut:
            return "No \(section.title) entries. Use Add Tracks, then move an entry here."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(section.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("\(section.rows.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(section.title) section, \(section.rows.count) tracks")

            if section.rows.isEmpty {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isEntryDropTargeted ? Color.accentColor : Color.secondary.opacity(0.4),
                        style: StrokeStyle(lineWidth: 1, dash: [4])
                    )
                    .frame(minHeight: 44)
                    .overlay {
                        Text(emptySectionMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    }
                    .onDrop(
                        of: PlaylistEntryDrag.acceptedTypes,
                        delegate: EmptySectionEntryDropDelegate(
                            role: section.role,
                            viewModel: viewModel,
                            isTargeted: $isEntryDropTargeted
                        )
                    )
            } else {
                ForEach(section.rows) { row in
                    TracklistRowView(
                        viewModel: viewModel,
                        row: row,
                        isSelected: viewModel.selectedEntryID == row.id,
                        onShowInFinder: onShowInFinder,
                        onLocateTrack: onLocateTrack,
                        onShowTrackInfo: onShowTrackInfo
                    )
                    if let nextID = nextEntryID(after: row.id) {
                        JoinChipView(
                            viewModel: viewModel,
                            join: row.join,
                            entryID: row.id,
                            dropTargetID: nextID
                        )
                    }
                }
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isEntryDropTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
        )
    }

    private func nextEntryID(after entryID: UUID) -> UUID? {
        let rows = viewModel.tracklistSections.flatMap(\.rows)
        guard let index = rows.firstIndex(where: { $0.id == entryID }),
              index + 1 < rows.count else { return nil }
        return rows[index + 1].id
    }

}

private struct TracklistRowView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    let row: PlaylistTracklistRow
    let isSelected: Bool
    let onShowInFinder: ((Track) -> Void)?
    let onLocateTrack: ((UUID) -> Void)?
    let onShowTrackInfo: ((UUID) -> Void)?

    @State private var dropEdge: TracklistRowDropEdge?
    @State private var rowHeight: CGFloat = 44

    var body: some View {
        rowContent
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .onTapGesture {
                viewModel.selectEntry(id: row.id)
            }
            .onDrag { PlaylistEntryDrag.provider(for: row.id) }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: TracklistRowHeightKey.self,
                        value: proxy.size.height
                    )
                }
            )
            .onPreferenceChange(TracklistRowHeightKey.self) { height in
                if height > 0 {
                    rowHeight = height
                }
            }
            .onDrop(
                of: PlaylistEntryDrag.acceptedTypes,
                delegate: TracklistRowDropDelegate(
                    targetID: row.id,
                    rowHeight: rowHeight,
                    viewModel: viewModel,
                    dropEdge: $dropEdge
                )
            )
            .contextMenu {
                contextMenuContent
            }
            .overlay(alignment: .top) {
                if dropEdge == .before {
                    insertionLine
                        .offset(y: -3)
                }
            }
            .overlay(alignment: .bottom) {
                if dropEdge == .after {
                    insertionLine
                        .offset(y: 3)
                }
            }
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction {
                viewModel.selectEntry(id: row.id)
            }
    }

    private var insertionLine: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(height: 2)
            .padding(.horizontal, 2)
            .allowsHitTesting(false)
    }

    private var rowContent: some View {
        HStack(spacing: 8) {
            if row.isUnavailable {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(MixperColors.warning.foreground.color)
                    .accessibilityHidden(true)
            } else if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(row.isUnavailable ? Color.secondary : Color.primary)
                if row.isUnavailable {
                    Text(row.cautionText ?? "Unavailable")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MixperColors.warning.foreground.color)
                }
                if !row.subtitle.isEmpty {
                    Text(row.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let gain = row.autoGainDB {
                    let gainText = String(format: "%+.1f", gain)
                    Text("Auto \(gainText) dB")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Auto Normalize \(gainText) dB")
                }
            }
            Spacer(minLength: 4)
            Text(EditTopBand.formatDuration(row.effectiveDuration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: 44, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.55) : Color.clear,
                    lineWidth: 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }

    private var accessibilityText: String {
        var parts = [row.title]
        if row.isUnavailable {
            parts.append("Unavailable")
        } else if !row.subtitle.isEmpty {
            parts.append(row.subtitle)
        }
        parts.append("effective \(EditTopBand.formatDuration(row.effectiveDuration))")
        if let gain = row.autoGainDB {
            parts.append("Auto Normalize \(String(format: "%+.1f", gain)) dB")
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var contextMenuContent: some View {
        Button("Move to Walk-in") {
            moveToRole(.walkIn)
        }
        .disabled(row.entry.role == .walkIn)
        Button("Move to Main") {
            moveToRole(.main)
        }
        .disabled(row.entry.role == .main)
        Button("Move to Walk-out") {
            moveToRole(.walkOut)
        }
        .disabled(row.entry.role == .walkOut)
        Divider()
        Button("Remove from Playlist", role: .destructive) {
            viewModel.removeEntries(ids: [row.id])
        }
        Divider()
        if let track = viewModel.track(for: row.id) {
            Button("Show in Finder") {
                if let onShowInFinder {
                    onShowInFinder(track)
                } else {
                    TrackFileAccess.reveal(track)
                }
            }
            .disabled(!TrackFileAccess.canReveal(track))
        } else {
            Button("Show in Finder") {}
                .disabled(true)
        }
        if row.isUnavailable {
            Button("Locate…") {
                onLocateTrack?(row.entry.trackID)
            }
            .disabled(onLocateTrack == nil)
        }
        Button("Track Info") {
            onShowTrackInfo?(row.entry.trackID)
        }
        .disabled(onShowTrackInfo == nil)
    }

    private func moveToRole(_ role: PlaylistEntryRole) {
        let remaining = viewModel.snapshot.entries.filter {
            $0.role == role && $0.id != row.id
        }
        _ = viewModel.moveEntry(id: row.id, toRole: role, index: remaining.count)
    }
}

private enum TracklistRowDropEdge: Equatable {
    case before
    case after
}

private struct TracklistRowHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 44
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct TracklistRowDropDelegate: DropDelegate {
    let targetID: UUID
    let rowHeight: CGFloat
    let viewModel: PlaylistWorkspaceViewModel
    @Binding var dropEdge: TracklistRowDropEdge?

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let providers = info.itemProviders(for: PlaylistEntryDrag.acceptedTypes)
        guard !providers.isEmpty else {
            dropEdge = nil
            return nil
        }
        let edge: TracklistRowDropEdge = info.location.y < rowHeight / 2 ? .before : .after
        if dropEdge != edge {
            dropEdge = edge
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropEdge = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        guard let provider = info.itemProviders(for: PlaylistEntryDrag.acceptedTypes).first else {
            dropEdge = nil
            return false
        }
        let after = (dropEdge ?? (info.location.y >= rowHeight / 2 ? .after : .before)) == .after
        let targetID = self.targetID
        let viewModel = self.viewModel
        dropEdge = nil
        PlaylistEntryDrag.loadEntryID(from: provider) { sourceID in
            guard let sourceID else { return }
            _ = viewModel.moveEntry(id: sourceID, beforeOrAfter: targetID, after: after)
        }
        return true
    }
}

private struct JoinChipView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    let join: Join
    let entryID: UUID
    let dropTargetID: UUID

    @State private var showingPopover = false
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                showingPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: iconName)
                        .font(.caption2)
                        .accessibilityHidden(true)
                    Text(labelText)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                    if join.beatSnap {
                        Image(systemName: "metronome.fill")
                            .font(.caption2)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.1), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Edit Transition after Track: \(accessibleText)")
            .accessibilityLabel("Edit Transition after Track: \(accessibleText)")
            .popover(isPresented: $showingPopover, arrowEdge: .trailing) {
                JoinEditorPopover(viewModel: viewModel, entryID: entryID)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .onDrop(
            of: PlaylistEntryDrag.acceptedTypes,
            delegate: JoinChipDropDelegate(
                targetID: dropTargetID,
                viewModel: viewModel,
                isTargeted: $isDropTargeted
            )
        )
        .overlay(alignment: .bottom) {
            if isDropTargeted {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .offset(y: 2)
                    .allowsHitTesting(false)
            }
        }
    }

    private var labelText: String {
        switch join.mode {
        case .crossfade:
            return "Transition: Crossfade \(Self.formatSeconds(join.outSeconds))"
        case .fadeOutIn:
            return "Transition: Fade out \(Self.formatSeconds(join.outSeconds)) / in \(Self.formatSeconds(join.inSeconds))"
        case .hardCut:
            return "Transition: No transition"
        }
    }

    private var accessibleText: String {
        join.beatSnap ? "\(labelText), snap to beat on" : labelText
    }

    private var iconName: String {
        switch join.mode {
        case .crossfade: return "arrow.left.arrow.right"
        case .fadeOutIn: return "waveform"
        case .hardCut: return "scissors"
        }
    }

    private static func formatSeconds(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0 s" }
        let rounded = (max(seconds, 0) * 100).rounded() / 100
        return String(format: "%g s", rounded)
    }
}

private struct JoinChipDropDelegate: DropDelegate {
    let targetID: UUID
    let viewModel: PlaylistWorkspaceViewModel
    @Binding var isTargeted: Bool

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard !info.itemProviders(for: PlaylistEntryDrag.acceptedTypes).isEmpty else {
            isTargeted = false
            return nil
        }
        isTargeted = true
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let provider = info.itemProviders(for: PlaylistEntryDrag.acceptedTypes).first else {
            return false
        }
        let targetID = self.targetID
        let viewModel = self.viewModel
        PlaylistEntryDrag.loadEntryID(from: provider) { sourceID in
            guard let sourceID else { return }
            _ = viewModel.moveEntry(id: sourceID, beforeOrAfter: targetID, after: false)
        }
        return true
    }
}

private struct EmptySectionEntryDropDelegate: DropDelegate {
    let role: PlaylistEntryRole
    let viewModel: PlaylistWorkspaceViewModel
    @Binding var isTargeted: Bool

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard !info.itemProviders(for: PlaylistEntryDrag.acceptedTypes).isEmpty else {
            isTargeted = false
            return nil
        }
        isTargeted = true
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let provider = info.itemProviders(for: PlaylistEntryDrag.acceptedTypes).first else {
            return false
        }
        let role = self.role
        let viewModel = self.viewModel
        PlaylistEntryDrag.loadEntryID(from: provider) { sourceID in
            guard let sourceID else { return }
            let remaining = viewModel.snapshot.entries.filter {
                $0.role == role && $0.id != sourceID
            }
            _ = viewModel.moveEntry(id: sourceID, toRole: role, index: remaining.count)
        }
        return true
    }
}

private struct AddTracksPickerView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    var onImportAudio: (() -> Void)? = nil
    let onCancel: () -> Void
    let onAdd: ([UUID], PlaylistEntryRole) -> Void

    @State private var selection: Set<UUID> = []
    @State private var searchText = ""
    @State private var role: PlaylistEntryRole = .main

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Tracks")
                .font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Picker("Playlist section", selection: $role) {
                    ForEach([PlaylistEntryRole.walkIn, .main, .walkOut], id: \.rawValue) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Playlist section")
                Text(role.classTimeExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search tracks", text: $searchText)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search Tracks to Add")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let tracks = viewModel.addableTracks(matching: searchText)
            if tracks.isEmpty {
                if trimmedSearch.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No Tracks in the Track Library.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let onImportAudio {
                            Button {
                                onCancel()
                                DispatchQueue.main.async {
                                    onImportAudio()
                                }
                            } label: {
                                Text("Import Audio Files…")
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.vertical, 12)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No Tracks match “\(searchText)”.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Clear Search") {
                            searchText = ""
                        }
                    }
                    .padding(.vertical, 12)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(tracks) { track in
                            trackRow(track)
                        }
                    }
                }
                .frame(height: 240)
            }
            HStack {
                Spacer()
                Button(action: onCancel) {
                    Text("Cancel")
                        .frame(minHeight: 44)
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    let ordered = viewModel.addableTracks(matching: "")
                        .map(\.id)
                        .filter { selection.contains($0) }
                    guard !ordered.isEmpty else { return }
                    onAdd(ordered, role)
                } label: {
                    Text("Add to \(role.displayName)")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func trackRow(_ track: Track) -> some View {
        let isSelected = selection.contains(track.id)
        return Button {
            if isSelected {
                selection.remove(track.id)
            } else {
                selection.insert(track.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title.isEmpty ? "Untitled" : track.title)
                        .font(.callout)
                        .lineLimit(1)
                    if !track.artist.isEmpty {
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(track.title.isEmpty ? "Untitled" : track.title)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }
}
