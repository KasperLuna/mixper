import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension UTType {
    static let libraryTrackIDs = UTType(
        exportedAs: "com.kasperluna.mixper.library-track-ids",
        conformingTo: .data
    )
}

/// Drag payload for Library Tracks, used to assign selected Tracks to a
/// Library Folder.
struct LibraryTrackDragPayload: Codable, Equatable, Transferable {
    let trackIDs: [UUID]

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .libraryTrackIDs)
    }

    static func itemProvider(trackIDs: [UUID]) -> NSItemProvider {
        let payload = LibraryTrackDragPayload(trackIDs: trackIDs)
        let data = (try? JSONEncoder().encode(payload)) ?? Data()
        let provider = NSItemProvider()
        for typeID in [
            UTType.libraryTrackIDs.identifier,
            UTType.utf8PlainText.identifier
        ] {
            provider.registerDataRepresentation(
                forTypeIdentifier: typeID,
                visibility: .all
            ) { completion in
                completion(data, nil)
                return nil
            }
        }
        return provider
    }

    static func loadTrackIDs(
        from providers: [NSItemProvider],
        completion: @escaping @MainActor ([UUID]) -> Void
    ) {
        let accepted = [
            UTType.libraryTrackIDs.identifier,
            UTType.utf8PlainText.identifier
        ]
        guard let provider = providers.first(where: { provider in
            accepted.contains(where: provider.hasItemConformingToTypeIdentifier)
        }), let typeID = accepted.first(where: provider.hasItemConformingToTypeIdentifier) else {
            return
        }
        provider.loadDataRepresentation(forTypeIdentifier: typeID) { data, _ in
            let payload = data.flatMap {
                try? JSONDecoder().decode(LibraryTrackDragPayload.self, from: $0)
            }
            let ids = payload?.trackIDs ?? []
            Task { @MainActor in
                guard !ids.isEmpty else { return }
                completion(ids)
            }
        }
    }
}

/// iTunes-style searchable, sortable Track Library table with multi-select,
/// inline BPM correction, drag-out payloads, file-drop import, and the spec's
/// right-click actions.
struct LibraryView: View {
    @ObservedObject var viewModel: LibraryViewModel
    let onImportAudio: () -> Void

    @State private var showingSourceFolders = false
    @State private var showingDownloadSheet = false
    @State private var showingDownloadFolderPrerequisite = false
    @State private var autoUpdateTools = false
    @State private var showingAnalysisQueue = false
    @State private var showingTempoFilter = false
    @State private var isDropTargeted = false
    @State private var renameRequest: SegmentRenameRequest?
    @State private var newFolderName = ""
    @State private var isCreatingFolder = false
    @State private var folderRename: FolderRenameRequest?
    @State private var folderDelete: LibraryFolder?

    private struct FolderRenameRequest: Identifiable {
        let id: UUID
        var draftName: String
    }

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
            HStack(spacing: 0) {
                folderSidebar
                    .frame(width: 176)
                Divider()
                Group {
                    if viewModel.rows.isEmpty {
                        emptyState
                    } else if viewModel.visibleRows.isEmpty {
                        if viewModel.folderFilter == .deleted,
                           viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            deletedEmptyState
                        } else if viewModel.hasActiveTrackFilters {
                            noResultsState
                        } else {
                            activeEmptyState
                        }
                    } else {
                        trackTable
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert("New Folder", isPresented: $isCreatingFolder) {
            TextField("Folder name", text: $newFolderName)
            Button("Create") {
                _ = viewModel.createFolder(name: newFolderName)
                newFolderName = ""
            }
            Button("Cancel", role: .cancel) {
                newFolderName = ""
            }
        }
        .alert(
            "Rename Folder",
            isPresented: Binding(
                get: { folderRename != nil },
                set: { if !$0 { folderRename = nil } }
            )
        ) {
            TextField(
                "Folder name",
                text: Binding(
                    get: { folderRename?.draftName ?? "" },
                    set: { folderRename?.draftName = $0 }
                )
            )
            Button("Rename") {
                if let request = folderRename {
                    viewModel.renameFolder(id: request.id, name: request.draftName)
                }
                folderRename = nil
            }
            Button("Cancel", role: .cancel) {
                folderRename = nil
            }
        }
        .confirmationDialog(
            Text("Delete “\(folderDelete?.name ?? "Folder")”?"),
            isPresented: Binding(
                get: { folderDelete != nil },
                set: { if !$0 { folderDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let folder = folderDelete {
                    viewModel.deleteFolder(id: folder.id)
                }
                folderDelete = nil
            }
            Button("Cancel", role: .cancel) {
                folderDelete = nil
            }
        } message: {
            Text("Tracks stay in the Track Library and become Unfiled.")
        }
        .alert("Add a Source Folder to download", isPresented: $showingDownloadFolderPrerequisite) {
            Button("Add a Folder of Music…") {
                presentSourceFolders()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Download Audio saves downloads into a Source Folder. Add a folder first, then download.")
        }
        .sheet(isPresented: $showingDownloadSheet, onDismiss: { autoUpdateTools = false }) {
            DownloadSheet(viewModel: viewModel, autoUpdate: autoUpdateTools)
        }
        .sheet(
            item: Binding(
                get: { viewModel.pendingReAdd },
                set: { if $0 == nil { viewModel.cancelReAdd() } }
            )
        ) { request in
            ReAddCopyPromptView(
                request: request,
                onCancel: { viewModel.cancelReAdd() },
                onConfirm: { selections in
                    viewModel.confirmReAdd(selections: selections)
                }
            )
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
            "Different Audio File",
            isPresented: Binding(
                get: { viewModel.pendingRestoreMismatch != nil },
                set: { if !$0 { viewModel.cancelRestoreMismatch() } }
            )
        ) {
            Button("Import as New Track") {
                Task { await viewModel.importMismatchedRestoreAsNewTrack() }
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelRestoreMismatch()
            }
        } message: {
            Text("The selected file does not match this deleted Track's audio content. You can import it as a new Track; the deleted Track stays in Deleted.")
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
                TextField("Search title, artist, genre, comment", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 180)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))

            Divider().frame(height: 18)

            if viewModel.folderFilter == .deleted, !viewModel.selection.isEmpty {
                Button {
                    let ids = viewModel.visibleRows
                        .filter { viewModel.selection.contains($0.id) }
                        .map(\.id)
                    Task { await viewModel.restoreDeletedTracks(ids: ids) }
                } label: {
                    Label("Restore Selected", systemImage: "arrow.uturn.backward")
                }
                .help("Restore selected deleted Tracks")
                .accessibilityLabel("Restore Selected Tracks")
            }

            Menu {
                Button("Import Audio Files…") {
                    onImportAudio()
                }
                Button("Source Folders…") {
                    presentSourceFolders()
                }
                Button("Download Audio…") {
                    requestDownloadAudio()
                }
            } label: {
                Label("Add Music…", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .popover(isPresented: $showingSourceFolders, arrowEdge: .bottom) {
                SourceFoldersPopover(viewModel: viewModel)
            }

            analysisQueueButton

            Divider().frame(height: 18)

            Button {
                showingTempoFilter.toggle()
            } label: {
                Label(
                    Self.tempoFilterTitle(
                        targetBPM: viewModel.bpmFilter?.targetBPM,
                        tolerance: viewModel.bpmFilter?.tolerance
                    ),
                    systemImage: "metronome"
                )
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Tempo filter")
            .popover(isPresented: $showingTempoFilter, arrowEdge: .bottom) {
                tempoFilterPopover
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var tempoFilterPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Filter by tempo")
                .font(.headline)
            Toggle("Filter by tempo", isOn: bpmBandEnabled)
                .help(
                    Self.tempoFilterHelp(
                        targetBPM: viewModel.bpmFilter?.targetBPM ?? 128,
                        tolerance: viewModel.bpmFilter?.tolerance ?? 2
                    )
                )
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Target BPM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("128", value: bpmTargetBinding, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .disabled(viewModel.bpmFilter == nil)
                        .accessibilityLabel("Target BPM")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("± BPM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("2", value: bpmToleranceBinding, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                        .disabled(viewModel.bpmFilter == nil)
                        .accessibilityLabel("BPM tolerance")
                }
            }
            Text("Shows Tracks within ±2 BPM of 128 by default. Adjust the target or range.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 280)
    }

    static func tempoFilterTitle(targetBPM: Double?, tolerance: Double?) -> String {
        guard let targetBPM, let tolerance else { return "Tempo Filter" }
        return "Tempo \(formatTempoValue(targetBPM)) ±\(formatTempoValue(tolerance)) BPM"
    }

    static func tempoFilterHelp(targetBPM: Double, tolerance: Double) -> String {
        "Show Tracks within ± \(formatTempoValue(tolerance)) BPM of \(formatTempoValue(targetBPM))."
    }

    private static func formatTempoValue(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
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
                            .foregroundStyle(MixperColors.error.foreground.color)
                            .help("Failed analysis: \(monitor.snapshot.failed) Track(s)")
                    }
                }
            }
            .help("Analysis Queue")
            .popover(isPresented: $showingAnalysisQueue, arrowEdge: .bottom) {
                AnalysisQueuePopover(
                    monitor: monitor,
                    downloadQueue: viewModel.downloadQueue,
                    titleForTrack: { viewModel.trackTitle(for: $0) },
                    onRetry: { viewModel.retryAnalysis(trackID: $0) },
                    onUpdateTools: {
                        autoUpdateTools = true
                        showingDownloadSheet = true
                    }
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
            banner(
                icon: "exclamationmark.triangle.fill",
                palette: MixperColors.error,
                title: message,
                lines: []
            ) {
                EmptyView()
            }
        }
        if let notice = viewModel.addNotice {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(MixperColors.info.foreground.color)
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(MixperColors.info.foreground.color)
                Spacer()
                Button("Dismiss") {
                    viewModel.dismissAddNotice()
                }
                .buttonStyle(.link)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(MixperColors.info.surface.color)
        }
        if let summary = viewModel.lastImportSummary {
            banner(
                icon: summary.hasFailures
                    ? "exclamationmark.triangle.fill"
                    : (summary.hasNewTracks ? "checkmark.circle.fill" : "info.circle.fill"),
                palette: summary.hasFailures
                    ? MixperColors.warning
                    : (summary.hasNewTracks ? MixperColors.success : MixperColors.info),
                title: summary.feedbackTitle,
                lines: summary.feedbackLines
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
        palette: StatusColors,
        title: String,
        lines: [String],
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(palette.foreground.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.foreground.color)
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
        .background(palette.surface.color)
    }

    private func requestDownloadAudio() {
        if viewModel.needsSourceFolderForDownload {
            showingDownloadFolderPrerequisite = true
        } else {
            showingDownloadSheet = true
        }
    }

    /// Defer one main-actor turn so a dismissing alert or menu finishes before
    /// the anchored popover presents; AppKit can drop the popover otherwise.
    private func presentSourceFolders() {
        DispatchQueue.main.async {
            showingSourceFolders = true
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Start Your Track Library")
                .font(.headline)
            Text("Import audio files, add a Source Folder to scan and watch for music, or drop audio files into this window. Mixper analyzes waveform, BPM, and loudness automatically.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Button("Add a Folder of Music…") {
                    presentSourceFolders()
                }
                .buttonStyle(.borderedProminent)
                Button("Import Audio Files…") {
                    onImportAudio()
                }
                Button("Download Audio…") {
                    requestDownloadAudio()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var activeEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("No Active Tracks")
                .font(.headline)
            Text("Restore deleted Tracks from the Deleted filter, or import audio files.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if viewModel.deletedTrackCount > 0 {
                Button("Show Deleted Tracks") {
                    viewModel.folderFilter = .deleted
                }
                .buttonStyle(.borderedProminent)
                Button("Import Audio Files…") {
                    onImportAudio()
                }
            } else {
                Button("Import Audio Files…") {
                    onImportAudio()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var deletedEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "trash")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("No Deleted Tracks")
                .font(.headline)
            Text("Deleted Tracks stay here with their metadata, Segments, Cues, Cuts & Volume (Edits), and unavailable Playlist entries until restored.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var noResultsState: some View {
        let query = viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(query.isEmpty ? "No Tracks in This View" : "No Tracks match “\(query)”")
                .font(.headline)
            Text("Try another search or clear the filters.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Clear Search and Filters") {
                viewModel.clearTrackFilters()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: - Folders sidebar

    private var folderSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Library Folders")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    newFolderName = ""
                    isCreatingFolder = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
                .help("New Library Folder")
                .accessibilityLabel("New Library Folder")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    sidebarRow(title: "All Tracks", systemImage: "music.note.list", filter: .all)
                    ForEach(viewModel.folders) { folder in
                        folderRow(folder)
                    }
                    sidebarRow(title: "Unfiled", systemImage: "tray", filter: .unfiled)
                        .onDrop(of: [.plainText], isTargeted: nil) { providers in
                            guard providers.contains(where: {
                                $0.hasItemConformingToTypeIdentifier(
                                    UTType.utf8PlainText.identifier
                                )
                            }) else { return false }
                            LibraryTrackDragPayload.loadTrackIDs(from: providers) { ids in
                                viewModel.assignTracks(ids, to: nil)
                            }
                            return true
                        }
                    Divider().padding(.vertical, 4)
                    sidebarRow(
                        title: "Deleted",
                        systemImage: "trash",
                        filter: .deleted,
                        count: viewModel.deletedTrackCount
                    )
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func sidebarRow(
        title: String,
        systemImage: String,
        filter: LibraryFolderFilter,
        count: Int? = nil
    ) -> some View {
        let selected = viewModel.folderFilter == filter
        return HStack(spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.callout)
            Spacer(minLength: 0)
            if let count {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            selected ? Color.accentColor.opacity(0.18) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.folderFilter = filter
        }
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func folderRow(_ folder: LibraryFolder) -> some View {
        let filter = LibraryFolderFilter.folder(folder.id)
        return sidebarRow(title: folder.name, systemImage: "folder", filter: filter)
            .contextMenu {
                Button("Rename…") {
                    folderRename = FolderRenameRequest(id: folder.id, draftName: folder.name)
                }
                Button("Delete…", role: .destructive) {
                    folderDelete = folder
                }
            }
            .onDrop(of: [.plainText], isTargeted: nil) { providers in
                guard providers.contains(where: {
                    $0.hasItemConformingToTypeIdentifier(
                        UTType.utf8PlainText.identifier
                    )
                }) else { return false }
                LibraryTrackDragPayload.loadTrackIDs(from: providers) { ids in
                    viewModel.assignTracks(ids, to: folder.id)
                }
                return true
            }
    }

    // MARK: - Table

    private var trackTable: some View {
        Table(viewModel.visibleRows, selection: $viewModel.selection, sortOrder: sortOrderBinding) {
            TableColumn("Title", value: \.sortTitle) { row in
                TitleCell(row: row, viewModel: viewModel)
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

            TableColumn("Comments") { row in
                let comment = row.track.comment.trimmingCharacters(in: .whitespacesAndNewlines)
                Text(comment.isEmpty ? "—" : comment)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(comment.isEmpty ? .secondary : .primary)
                    .help(comment.isEmpty ? "" : comment)
            }
            .width(min: 120, ideal: 200)

            TableColumn("Plays") { row in
                Text("\(row.track.playCount)")
                    .monospacedDigit()
                    .foregroundStyle(row.track.playCount > 0 ? .primary : .secondary)
            }
            .width(min: 44, ideal: 56)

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

    // MARK: - Context menu

    @ViewBuilder
    private func contextMenuContent(for items: Set<UUID>) -> some View {
        if let id = items.first,
           let row = viewModel.rows.first(where: { $0.id == id }) {
            let orderedIDs = viewModel.visibleRows
                .filter { items.contains($0.id) }
                .map(\.id)
            let trackID = row.track.id
            let ids = orderedIDs.isEmpty ? [trackID] : orderedIDs

            if row.isDeleted {
                if ids.count > 1 {
                    Button("Restore Selected") {
                        Task { await viewModel.restoreDeletedTracks(ids: ids) }
                    }
                } else {
                    Button("Restore") {
                        Task { await viewModel.restoreDeletedTrack(id: trackID) }
                    }
                    Button("Restore with Locate…") {
                        Task {
                            await viewModel.restoreDeletedTrack(
                                id: trackID,
                                forceLocate: true
                            )
                        }
                    }
                }
                Divider()
                Button("Show Audio in Finder") {
                    viewModel.reveal(trackID: trackID)
                }
                .disabled(!TrackFileAccess.canReveal(row.track))
            } else {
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
    @ObservedObject var viewModel: LibraryViewModel

    var body: some View {
        HStack(spacing: 5) {
            Text(row.track.title.isEmpty ? "Untitled" : row.track.title)
                .lineLimit(1)
                .foregroundStyle(row.isDeleted ? .secondary : .primary)
            if row.isDeleted {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Deleted — restore from context menu")
                Text("Deleted")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else if row.isUnavailable || row.isMissingFile {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(MixperColors.warning.foreground.color)
                    .help("File unavailable — use Locate…")
                Text("Unavailable")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MixperColors.warning.foreground.color)
            }
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(row.track.title.isEmpty ? "Untitled" : row.track.title)
        .overlay {
            if !row.isDeleted {
                LibraryTrackDragSurface(
                    onMouseDown: { modifiers in
                        viewModel.handleTrackMouseDown(row.id, modifiers: modifiers)
                    },
                    onDoubleClick: {
                        viewModel.openInspector(trackID: row.id, focus: .info)
                    },
                    trackIDs: {
                        viewModel.dragTrackIDs(for: row.id)
                    },
                    accessibilityTitle: row.track.title.isEmpty ? "Untitled" : row.track.title
                )
            }
        }
    }
}

/// AppKit drag source covering the entire Title cell. SwiftUI `.onDrag` inside
/// a macOS Table only reliably starts from small hit targets and lets the Table
/// win the gesture as a highlight; owning mouse-down/drag here makes
/// click-and-drag anywhere on the title grab the Track(s), while a plain click
/// still selects/highlights the row.
private struct LibraryTrackDragSurface: NSViewRepresentable {
    let onMouseDown: (NSEvent.ModifierFlags) -> Void
    let onDoubleClick: () -> Void
    let trackIDs: () -> [UUID]
    let accessibilityTitle: String

    func makeNSView(context: Context) -> LibraryTrackDragSurfaceView {
        let view = LibraryTrackDragSurfaceView()
        view.onMouseDown = onMouseDown
        view.onDoubleClick = onDoubleClick
        view.payloadProvider = trackIDs
        view.configureAccessibility(accessibilityTitle)
        return view
    }

    func updateNSView(_ nsView: LibraryTrackDragSurfaceView, context: Context) {
        nsView.onMouseDown = onMouseDown
        nsView.onDoubleClick = onDoubleClick
        nsView.payloadProvider = trackIDs
        nsView.configureAccessibility(accessibilityTitle)
    }
}

@MainActor
private final class LibraryTrackDragSurfaceView: NSView, NSDraggingSource {
    var onMouseDown: ((NSEvent.ModifierFlags) -> Void)?
    var onDoubleClick: (() -> Void)?
    var payloadProvider: (() -> [UUID])?
    private var mouseDownPoint: NSPoint?
    private var activeSession: NSDraggingSession?
    private let iconView = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        wantsLayer = true
        let symbol = NSImage(
            systemSymbolName: "line.3.horizontal",
            accessibilityDescription: "Drag Track"
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        )
        iconView.image = symbol
        iconView.contentTintColor = .tertiaryLabelColor
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = "Click and drag to a Library Folder"
    }

    func configureAccessibility(_ title: String) {
        setAccessibilityLabel("Drag Track \(title)")
        setAccessibilityHelp("Click and drag to a Library Folder")
    }

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            mouseDownPoint = nil
            onDoubleClick?()
            return
        }
        onMouseDown?(event.modifierFlags)
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard activeSession == nil, let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        let distance = hypot(point.x - start.x, point.y - start.y)
        guard distance >= 3 else { return }
        mouseDownPoint = nil
        beginDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        NSCursor.openHand.set()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // Let enclosing AppKit views (the SwiftUI Table host) own the menu.
        if let own = super.menu(for: event) { return own }
        var candidate = superview
        while let view = candidate {
            if let menu = view.menu(for: event) { return menu }
            candidate = view.superview
        }
        return nil
    }

    private func beginDrag(with event: NSEvent) {
        guard let ids = payloadProvider?(), !ids.isEmpty else { return }
        let payload = LibraryTrackDragPayload(trackIDs: ids)
        guard let data = try? JSONEncoder().encode(payload),
              let json = String(data: data, encoding: .utf8) else { return }

        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(json, forType: .string)
        pasteboardItem.setData(
            data,
            forType: NSPasteboard.PasteboardType(UTType.libraryTrackIDs.identifier)
        )
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let image = iconView.image ?? NSImage(size: NSSize(width: 18, height: 18))
        draggingItem.setDraggingFrame(
            NSRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18),
            contents: image
        )
        NSCursor.closedHand.set()
        let session = beginDraggingSession(
            with: [draggingItem],
            event: event,
            source: self
        )
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
        activeSession = session
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move] : []
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        activeSession = nil
        NSCursor.openHand.set()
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
                    .foregroundStyle(MixperColors.warning.foreground.color)
                    .help("Low confidence — enter the BPM you want here or in Track Inspector")
            }
            if row.analysis?.bpmLocked == true {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Manual BPM lock")
            }
            if let match {
                let palette = matchPalette(match)
                Text(matchLabel(match))
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(palette.surface.color, in: Capsule())
                    .foregroundStyle(palette.foreground.color)
                    .help(matchHelp(match))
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

    private func matchPalette(_ match: BeatGrid.FixedBandMatch) -> StatusColors {
        switch match {
        case .exact: return MixperColors.success
        case .halved, .doubled: return MixperColors.warning
        }
    }

    private func matchHelp(_ match: BeatGrid.FixedBandMatch) -> String {
        switch match {
        case .exact: return "Matched the BPM band."
        case .halved, .doubled: return "Matched at half or double the BPM."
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
                    .foregroundStyle(MixperColors.error.foreground.color)
                Text("Failed")
                    .font(.caption)
                    .foregroundStyle(MixperColors.error.foreground.color)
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
        if row.isLowConfidence { return MixperColors.warning.foreground.color }
        if row.analysisJob?.state == .queued || row.analysisJob?.state == .running {
            return MixperColors.info.foreground.color
        }
        if row.analysis == nil { return .secondary }
        return .primary
    }
}
