import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension UTType {
    static let libraryTrackIDs = UTType(
        exportedAs: "com.kasperluna.fitnessplaylist.library-track-ids",
        conformingTo: .data
    )
}

/// Drag payload for Library Tracks; Task 8's Playlist drop targets decode this
/// to append the selected Tracks to Main.
struct LibraryTrackDragPayload: Codable, Equatable, Transferable {
    let trackIDs: [UUID]

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .libraryTrackIDs)
    }
}

/// iTunes-style searchable, sortable Track Library table with multi-select,
/// inline BPM correction, drag-out payloads, file-drop import, and the spec's
/// right-click actions.
struct LibraryView: View {
    @ObservedObject var viewModel: LibraryViewModel

    @State private var showingSourceFolders = false
    @State private var showingAnalysisQueue = false
    @State private var isDropTargeted = false
    @State private var renameRequest: SegmentRenameRequest?

    private struct SegmentRenameRequest: Identifiable {
        let id: UUID
        let trackID: UUID
        let segmentID: UUID
        var draftName: String
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            banners
            if viewModel.rows.isEmpty {
                emptyState
            } else {
                trackTable
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .alert(
            Text(viewModel.pendingDeletion?.title ?? "Delete Tracks?"),
            isPresented: Binding(
                get: { viewModel.pendingDeletion != nil },
                set: { if !$0 { viewModel.cancelDeleteSelection() } }
            ),
            presenting: viewModel.pendingDeletion
        ) { _ in
            Button("Delete", role: .destructive) {
                viewModel.confirmDeleteSelection()
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelDeleteSelection()
            }
        } message: { pending in
            Text(pending.message)
        }
        .alert(
            "Rename Segment",
            isPresented: Binding(
                get: { renameRequest != nil },
                set: { if !$0 { renameRequest = nil } }
            )
        ) {
            TextField(
                "Name",
                text: Binding(
                    get: { renameRequest?.draftName ?? "" },
                    set: { renameRequest?.draftName = $0 }
                )
            )
            Button("Cancel", role: .cancel) {
                renameRequest = nil
            }
            Button("Rename") {
                if let request = renameRequest {
                    viewModel.renameSegment(
                        trackID: request.trackID,
                        segmentID: request.segmentID,
                        name: request.draftName
                    )
                }
                renameRequest = nil
            }
        } message: {
            Text("Segment names are shared by every Playlist that uses this Track.")
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search title, artist, genre", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 180)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))

            Divider().frame(height: 18)

            Button {
                showingSourceFolders.toggle()
            } label: {
                Label("Source Folders", systemImage: "folder")
            }
            .help("Configure Source Folders")
            .popover(isPresented: $showingSourceFolders, arrowEdge: .bottom) {
                SourceFoldersPopover(viewModel: viewModel)
            }

            analysisQueueButton

            Divider().frame(height: 18)

            Toggle("BPM band", isOn: bpmBandEnabled)
                .toggleStyle(.checkbox)
                .help("Filter Tracks by a fixed BPM band")
            TextField("128", value: bpmTargetBinding, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 52)
                .disabled(viewModel.bpmFilter == nil)
                .accessibilityLabel("Target BPM")
            Text("±")
                .foregroundStyle(.secondary)
            TextField("2", value: bpmToleranceBinding, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 40)
                .disabled(viewModel.bpmFilter == nil)
                .accessibilityLabel("BPM tolerance")

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var analysisQueueButton: some View {
        if let monitor = viewModel.analysisMonitor {
            Button {
                showingAnalysisQueue.toggle()
            } label: {
                HStack(spacing: 5) {
                    Label("Analysis", systemImage: "waveform.badge.magnifyingglass")
                    let pending = monitor.snapshot.active + monitor.snapshot.queued
                    if pending > 0 {
                        Text("\(pending)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                    }
                    if monitor.snapshot.failed > 0 {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .help("\(monitor.snapshot.failed) failed analysis job(s)")
                    }
                }
            }
            .help("Analysis Queue")
            .popover(isPresented: $showingAnalysisQueue, arrowEdge: .bottom) {
                AnalysisQueuePopover(
                    monitor: monitor,
                    titleForTrack: { viewModel.trackTitle(for: $0) },
                    onRetry: { viewModel.retryAnalysis(trackID: $0) }
                )
            }
        } else {
            Button {
            } label: {
                Label("Analysis", systemImage: "waveform.badge.magnifyingglass")
            }
            .disabled(true)
        }
    }

    private var bpmBandEnabled: Binding<Bool> {
        Binding(
            get: { viewModel.bpmFilter != nil },
            set: { enabled in
                if enabled {
                    viewModel.bpmFilter = BPMFilter(targetBPM: 128, tolerance: 2)
                } else {
                    viewModel.bpmFilter = nil
                }
            }
        )
    }

    private var bpmTargetBinding: Binding<Double> {
        Binding(
            get: { viewModel.bpmFilter?.targetBPM ?? 128 },
            set: { value in
                var filter = viewModel.bpmFilter ?? BPMFilter(targetBPM: 128, tolerance: 2)
                filter.targetBPM = value
                viewModel.bpmFilter = filter
            }
        )
    }

    private var bpmToleranceBinding: Binding<Double> {
        Binding(
            get: { viewModel.bpmFilter?.tolerance ?? 2 },
            set: { value in
                var filter = viewModel.bpmFilter ?? BPMFilter(targetBPM: 128, tolerance: 2)
                filter.tolerance = max(0, value)
                viewModel.bpmFilter = filter
            }
        )
    }

    // MARK: - Banners / empty state

    @ViewBuilder
    private var banners: some View {
        if let message = viewModel.errorMessage {
            banner(icon: "exclamationmark.triangle.fill", color: .orange, title: message, lines: []) {
                EmptyView()
            }
        }
        if let summary = viewModel.lastImportSummary, summary.hasFailures {
            banner(
                icon: "exclamationmark.triangle.fill",
                color: .orange,
                title: "Some files could not be imported",
                lines: summary.failureLines
            ) {
                Button("Dismiss") {
                    viewModel.dismissImportSummary()
                }
                .buttonStyle(.link)
            }
        }
    }

    private func banner<Accessory: View>(
        icon: String,
        color: Color,
        title: String,
        lines: [String],
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(color.opacity(0.1))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Track Library is empty")
                .font(.headline)
            Text("Drop audio files here, import from the File menu, or add a Source Folder.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Source Folders…") {
                showingSourceFolders.toggle()
            }
            .popover(isPresented: $showingSourceFolders, arrowEdge: .bottom) {
                SourceFoldersPopover(viewModel: viewModel)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: - Table

    private var trackTable: some View {
        Table(viewModel.visibleRows, selection: $viewModel.selection, sortOrder: sortOrderBinding) {
            TableColumn("Title", value: \.sortTitle) { row in
                TitleCell(row: row, dragIDs: dragIDs(for: row))
            }
            .width(min: 180, ideal: 280)

            TableColumn("Artist", value: \.sortArtist) { row in
                Text(row.track.artist.isEmpty ? "—" : row.track.artist)
                    .lineLimit(1)
            }
            .width(min: 100, ideal: 160)

            TableColumn("Duration", value: \.sortDuration) { row in
                Text(Self.formatDuration(row.durationSeconds))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 72)

            TableColumn("BPM", value: \.sortBPM) { row in
                InlineBPMCell(
                    row: row,
                    match: viewModel.matchKind(for: row)
                ) { bpm in
                    viewModel.updateBPM(trackID: row.id, bpm: bpm)
                }
            }
            .width(min: 104, ideal: 132)

            TableColumn("Genre", value: \.sortGenre) { row in
                Text(row.track.genre?.isEmpty == false ? row.track.genre! : "—")
                    .lineLimit(1)
                    .foregroundStyle(row.track.genre?.isEmpty == false ? .primary : .secondary)
            }
            .width(min: 70, ideal: 110)

            TableColumn("Analysis", value: \.sortAnalysis) { row in
                AnalysisCell(row: row) {
                    viewModel.retryAnalysis(trackID: row.id)
                }
            }
            .width(min: 120, ideal: 150)
        }
        .contextMenu(forSelectionType: UUID.self) { items in
            contextMenuContent(for: items)
        } primaryAction: { items in
            if items.count == 1, let id = items.first {
                viewModel.openInspector(trackID: id, focus: .info)
            }
        }
        .accessibilityLabel("Track Library table")
    }

    private var sortOrderBinding: Binding<[KeyPathComparator<LibraryRow>]> {
        Binding(
            get: { [comparator(for: viewModel.sort)] },
            set: { comparators in
                guard let first = comparators.first else { return }
                var sort = viewModel.sort
                sort.ascending = first.order == .forward
                if first.keyPath == \LibraryRow.sortTitle {
                    sort.field = .title
                } else if first.keyPath == \LibraryRow.sortArtist {
                    sort.field = .artist
                } else if first.keyPath == \LibraryRow.sortDuration {
                    sort.field = .duration
                } else if first.keyPath == \LibraryRow.sortBPM {
                    sort.field = .bpm
                } else if first.keyPath == \LibraryRow.sortGenre {
                    sort.field = .genre
                } else if first.keyPath == \LibraryRow.sortAnalysis {
                    sort.field = .analysis
                }
                viewModel.sort = sort
            }
        )
    }

    private func comparator(for sort: LibrarySort) -> KeyPathComparator<LibraryRow> {
        let order: SortOrder = sort.ascending ? .forward : .reverse
        switch sort.field {
        case .title: return KeyPathComparator(\LibraryRow.sortTitle, order: order)
        case .artist: return KeyPathComparator(\LibraryRow.sortArtist, order: order)
        case .duration: return KeyPathComparator(\LibraryRow.sortDuration, order: order)
        case .bpm: return KeyPathComparator(\LibraryRow.sortBPM, order: order)
        case .genre: return KeyPathComparator(\LibraryRow.sortGenre, order: order)
        case .analysis: return KeyPathComparator(\LibraryRow.sortAnalysis, order: order)
        }
    }

    private func dragIDs(for row: LibraryRow) -> [UUID] {
        if viewModel.selection.contains(row.id) {
            return viewModel.visibleRows
                .filter { viewModel.selection.contains($0.id) }
                .map(\.id)
        }
        return [row.id]
    }

    // MARK: - Context menu

    @ViewBuilder
    private func contextMenuContent(for items: Set<UUID>) -> some View {
        if let id = items.first,
           let row = viewModel.rows.first(where: { $0.id == id }) {
            let orderedIDs = viewModel.visibleRows
                .filter { items.contains($0.id) }
                .map(\.id)
            let trackID = row.track.id

            Menu("Add to Playlist") {
                if viewModel.playlists.isEmpty {
                    Button("No Playlists") {}
                        .disabled(true)
                } else {
                    ForEach(viewModel.playlists) { playlist in
                        Button(playlist.name) {
                            viewModel.addToPlaylist(
                                trackIDs: orderedIDs.isEmpty ? [trackID] : orderedIDs,
                                playlistID: playlist.id
                            )
                        }
                    }
                }
            }

            Button("Edit Info/BPM") {
                viewModel.openInspector(trackID: trackID, focus: .info)
            }

            Button("Edit Segments…") {
                viewModel.openInspector(trackID: trackID, focus: .segments)
            }

            Menu("Segments") {
                let segments = viewModel.segments(for: trackID)
                if segments.isEmpty {
                    Button("No Segments") {}
                        .disabled(true)
                } else {
                    ForEach(segments) { segment in
                        Menu(segment.name.isEmpty ? "Segment" : segment.name) {
                            Button("Rename…") {
                                renameRequest = SegmentRenameRequest(
                                    id: segment.id,
                                    trackID: trackID,
                                    segmentID: segment.id,
                                    draftName: segment.name
                                )
                            }
                            Menu("Recolor") {
                                ForEach(AnnotationTag.allCases, id: \.rawValue) { tag in
                                    Button(tag.label) {
                                        viewModel.recolorSegment(
                                            trackID: trackID,
                                            segmentID: segment.id,
                                            tag: tag
                                        )
                                    }
                                }
                            }
                            Divider()
                            Button("Delete", role: .destructive) {
                                viewModel.deleteSegment(
                                    trackID: trackID,
                                    segmentID: segment.id
                                )
                            }
                        }
                    }
                }
            }

            Button("Show in Finder") {
                viewModel.reveal(trackID: trackID)
            }
            .disabled(!TrackFileAccess.canReveal(row.track))

            if row.isUnavailable || !TrackFileAccess.canReveal(row.track) {
                Button("Locate…") {
                    viewModel.locate(trackID: trackID)
                }
            }

            Divider()

            Button("Delete", role: .destructive) {
                viewModel.selection = items
                viewModel.deleteSelection()
            }
        }
    }

    // MARK: - Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.loadDroppedURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await viewModel.importFromDrop(urls: urls)
            }
        }
        return true
    }

    private static func loadDroppedURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(
                forTypeIdentifier: UTType.fileURL.identifier
            ) { data, _ in
                guard let data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: url)
            }
        }
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct TitleCell: View {
    let row: LibraryRow
    let dragIDs: [UUID]

    var body: some View {
        HStack(spacing: 5) {
            Text(row.track.title.isEmpty ? "Untitled" : row.track.title)
                .lineLimit(1)
            if row.isUnavailable || row.isMissingFile {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("File unavailable — use Locate…")
                Text("Unavailable")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .draggable(LibraryTrackDragPayload(trackIDs: dragIDs))
        .help(row.track.title.isEmpty ? "Untitled" : row.track.title)
    }
}

private struct InlineBPMCell: View {
    let row: LibraryRow
    let match: BeatGrid.FixedBandMatch?
    let onCommit: (Double) -> Void

    @State private var draft: String = ""

    var body: some View {
        HStack(spacing: 4) {
            TextField("—", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 54)
                .onSubmit(commit)
                .help("Enter BPM to lock a manual correction")
                .accessibilityLabel("BPM for \(row.track.title)")
            if row.isLowConfidence {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Low-confidence BPM — correct inline or in Track Inspector")
            }
            if row.analysis?.bpmLocked == true {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Manual BPM lock")
            }
            if let match {
                Text(matchLabel(match))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(matchColor(match).opacity(0.16), in: Capsule())
                    .foregroundStyle(matchColor(match))
                    .help("BPM-band match")
            }
        }
        .onAppear(perform: syncDraft)
        .onChange(of: row) { _, _ in syncDraft() }
    }

    private func syncDraft() {
        guard let bpm = row.effectiveBPM else {
            draft = ""
            return
        }
        if abs(bpm.rounded() - bpm) < 0.005 {
            draft = String(format: "%.0f", bpm)
        } else {
            draft = String(format: "%.1f", bpm)
        }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value > 0 else {
            syncDraft()
            return
        }
        onCommit(value)
    }

    private func matchLabel(_ match: BeatGrid.FixedBandMatch) -> String {
        switch match {
        case .exact: return "EXACT"
        case .halved: return "÷2"
        case .doubled: return "×2"
        }
    }

    private func matchColor(_ match: BeatGrid.FixedBandMatch) -> Color {
        switch match {
        case .exact: return .green
        case .halved, .doubled: return .orange
        }
    }
}

private struct AnalysisCell: View {
    let row: LibraryRow
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            if let reason = row.failureReason {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                Text("Failed")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .help(reason)
                Button("Retry", action: onRetry)
                    .controlSize(.mini)
                    .buttonStyle(.borderless)
            } else {
                if row.analysisJob?.state == .running {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(row.analysisStatusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .help(row.analysisStatusText)
            }
        }
    }

    private var statusColor: Color {
        if row.isLowConfidence { return .orange }
        if row.analysisJob?.state == .queued || row.analysisJob?.state == .running {
            return .blue
        }
        if row.analysis == nil { return .secondary }
        return .primary
    }
}
