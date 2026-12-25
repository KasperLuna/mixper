import Foundation
import Combine
import AppKit
import UniformTypeIdentifiers
import GRDB

enum LibrarySortField: String, CaseIterable, Equatable {
    case title
    case artist
    case duration
    case bpm
    case genre
    case analysis

    var label: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .duration: return "Duration"
        case .bpm: return "BPM"
        case .genre: return "Genre"
        case .analysis: return "Analysis"
        }
    }
}

struct LibrarySort: Equatable {
    var field: LibrarySortField
    var ascending: Bool

    init(field: LibrarySortField = .title, ascending: Bool = true) {
        self.field = field
        self.ascending = ascending
    }
}

/// Fixed-BPM band filter. Matching delegates to `BeatGrid.fixedBandMatch` so
/// exact and octave-equivalent matches stay explicit.
struct BPMFilter: Equatable {
    var targetBPM: Double
    var tolerance: Double

    init(targetBPM: Double, tolerance: Double = 2) {
        self.targetBPM = targetBPM
        self.tolerance = tolerance
    }
}

enum LibraryFolderFilter: Equatable {
    case all
    case unfiled
    case folder(UUID)
    case deleted
}

enum TrackInspectorFocus: Equatable {
    case info
    case segments
}

struct LibraryRow: Identifiable, Equatable {
    var track: Track
    var analysis: AudioAnalysis?
    var analysisJob: AnalysisJob?
    var segmentsCount: Int = 0

    var id: UUID { track.id }

    var durationSeconds: Double {
        guard track.sampleRate.isFinite, track.sampleRate > 0, track.durationFrames > 0 else {
            return 0
        }
        let seconds = Double(track.durationFrames) / track.sampleRate
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    var effectiveBPM: Double? {
        guard let analysis else { return nil }
        switch analysis.bpmState {
        case .unmeasured, .noBPM:
            return nil
        case .measured:
            return analysis.bpmEffective ?? analysis.bpmDetected
        }
    }

    var confidence: Confidence? {
        guard let analysis else { return nil }
        if case let .measured(confidence) = analysis.bpmState { return confidence }
        return nil
    }

    var isLowConfidence: Bool {
        guard let analysis, !analysis.bpmLocked else { return false }
        if case .measured(confidence: .low) = analysis.bpmState { return true }
        return false
    }

    var isOctaveAmbiguous: Bool {
        guard let analysis, !analysis.bpmLocked else { return false }
        return analysis.octaveAmbiguous
    }

    var isDeleted: Bool {
        track.status == .deleted
    }

    var isUnavailable: Bool {
        track.status == .missing
    }

    var isMissingFile: Bool {
        !TrackFileAccess.canReveal(track)
    }

    var failureReason: String? {
        guard let analysisJob, case let .failed(reason) = analysisJob.state else { return nil }
        return reason
    }

    // Sort keys used by the SwiftUI Table header comparators.
    var sortTitle: String { track.title.lowercased() }
    var sortArtist: String { track.artist.lowercased() }
    var sortDuration: Double { durationSeconds }
    var sortBPM: Double { effectiveBPM ?? -1 }
    var sortGenre: String { (track.genre ?? "").lowercased() }
    var sortAnalysis: Int {
        if let analysisJob {
            switch analysisJob.state {
            case .running: return 0
            case .queued: return 1
            case .failed: return 5
            case .completed: break
            }
        }
        guard let analysis else { return 6 }
        switch analysis.bpmState {
        case .measured: return 2
        case .noBPM: return 3
        case .unmeasured: return 4
        }
    }

    var analysisStatusText: String {
        if let analysisJob {
            switch analysisJob.state {
            case .running:
                if analysisJob.stage == .saving { return "Saving analysis…" }
                return "Analyzing \(analysisJob.stage.displayName)…"
            case .queued:
                if let position = analysisJob.queuePosition {
                    return "Waiting #\(position)"
                }
                return "Waiting"
            case .failed:
                return "Failed"
            case .completed:
                break
            }
        }
        guard let analysis else { return "Waiting" }
        switch analysis.bpmState {
        case .noBPM:
            return "BPM: none found"
        case .unmeasured:
            return "Not analyzed yet"
        case .measured:
            if isLowConfidence { return "Low confidence" }
            return "Ready"
        }
    }
}

extension AnalysisStage {
    var displayName: String {
        switch self {
        case .waveform: return "Waveform"
        case .bpm: return "BPM"
        case .loudness: return "Loudness"
        case .saving: return "Saving"
        }
    }
}

struct PendingTrackDeletion: Identifiable, Equatable {
    let id = UUID()
    var tracks: [Track]
    var affectedPlaylists: [Playlist]

    var title: String {
        tracks.count == 1
            ? "Delete “\(tracks[0].title)”?"
            : "Delete \(tracks.count) Tracks?"
    }

    var message: String {
        var lines = [
            "The Track is removed from the Track Library and Playlist entries become unavailable. Audio files are kept and can be restored from Deleted."
        ]
        if affectedPlaylists.isEmpty {
            lines.append("No Playlists are affected.")
        } else {
            lines.append(
                "Affected Playlists (entries become unavailable): "
                    + affectedPlaylists.map(\.name).joined(separator: ", ")
            )
        }
        return lines.joined(separator: "\n\n")
    }
}

struct PendingRestoreMismatch: Identifiable, Equatable {
    let id = UUID()
    let trackID: UUID
    let candidateURL: URL
}

/// Loads and persists analysis rows and manual BPM corrections. The analysis
/// queue owns detector writes; this side path only locks the effective BPM and
/// keeps `bpm_locked` set so a later reanalysis preserves the user's number.
struct LibraryAnalysisStore {
    let store: LibraryStore

    func loadLatestAnalyses() throws -> [String: AudioAnalysis] {
        try store.dbWriter.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT * FROM audio_analysis
                ORDER BY COALESCE(analyzed_at, -1) DESC, rowid DESC
                """
            )
            var result: [String: AudioAnalysis] = [:]
            for row in rows {
                let hash: String = row["content_sha256"]
                if result[hash] == nil {
                    result[hash] = Self.analysis(from: row)
                }
            }
            return result
        }
    }

    func latestAnalysis(contentSHA256: String) throws -> AudioAnalysis? {
        try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                SELECT * FROM audio_analysis
                WHERE content_sha256 = ?
                ORDER BY COALESCE(analyzed_at, -1) DESC, rowid DESC
                LIMIT 1
                """,
                arguments: [contentSHA256]
            ) else { return nil }
            return Self.analysis(from: row)
        }
    }

    func persistManualBPM(_ analysis: AudioAnalysis) throws {
        let encodedState = Self.encoded(analysis.bpmState)
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE audio_analysis
                SET bpm_effective = ?, bpm_state = ?, bpm_locked = ?,
                    octave_ambiguous = ?
                WHERE content_sha256 = ?
                """,
                arguments: [
                    analysis.bpmEffective,
                    encodedState,
                    analysis.bpmLocked ? 1 : 0,
                    analysis.octaveAmbiguous ? 1 : 0,
                    analysis.contentSHA256
                ]
            )
            let changed = try Int.fetchOne(db, sql: "SELECT changes()") ?? 0
            guard changed == 0 else { return }
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (
                    content_sha256, analyzer_version, bpm_tag, bpm_effective,
                    bpm_state, bpm_locked, octave_ambiguous, analyzed_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    analysis.contentSHA256,
                    analysis.analyzerVersion.isEmpty ? "manual" : analysis.analyzerVersion,
                    analysis.bpmTag,
                    analysis.bpmEffective,
                    encodedState,
                    analysis.bpmLocked ? 1 : 0,
                    analysis.octaveAmbiguous ? 1 : 0,
                    Int64(Date().timeIntervalSince1970)
                ]
            )
        }
    }

    static func analysis(from row: Row) -> AudioAnalysis {
        let stateRaw: String = row["bpm_state"]
        let bpmLockedRaw: Int64 = row["bpm_locked"]
        let octaveRaw: Int64 = row["octave_ambiguous"]
        let peakLimitedRaw: Int64 = row["peak_limited"]
        let bpmTag: Double? = row["bpm_tag"]
        let bpmDetected: Double? = row["bpm_detected"]
        let bpmEffective: Double? = row["bpm_effective"]
        let integratedLUFS: Double? = row["integrated_lufs"]
        let truePeakDBTP: Double? = row["true_peak_dbtp"]
        let appliedGainDB: Double? = row["applied_gain_db"]
        let loudnessShortfallLU: Double? = row["loudness_shortfall_lu"]
        return AudioAnalysis(
            contentSHA256: row["content_sha256"],
            analyzerVersion: row["analyzer_version"],
            bpmTag: bpmTag,
            bpmDetected: bpmDetected,
            bpmEffective: bpmEffective,
            bpmState: decoded(stateRaw),
            bpmLocked: bpmLockedRaw != 0,
            octaveAmbiguous: octaveRaw != 0,
            integratedLUFS: integratedLUFS,
            truePeakDBTP: truePeakDBTP,
            appliedGainDB: appliedGainDB,
            peakLimited: peakLimitedRaw != 0,
            loudnessShortfallLU: loudnessShortfallLU
        )
    }

    static func encoded(_ state: BPMState) -> String {
        switch state {
        case .unmeasured:
            return "unmeasured"
        case .noBPM:
            return "no_bpm"
        case let .measured(confidence):
            switch confidence {
            case .high: return "measured_high"
            case .medium: return "measured_medium"
            case .low: return "measured_low"
            }
        }
    }

    static func decoded(_ raw: String) -> BPMState {
        switch raw {
        case "measured_high": return .measured(confidence: .high)
        case "measured_medium": return .measured(confidence: .medium)
        case "measured_low": return .measured(confidence: .low)
        case "no_bpm": return .noBPM
        default: return .unmeasured
        }
    }
}

struct DownloadValidationError: Error, Equatable, LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

struct DownloadInput: Equatable {
    let urls: [URL]
    let destinationFolder: URL
}

enum DownloadStartOutcome: Equatable {
    case started
    case cancelled
    case failed(String)
}

/// Library browser and Track Library actions. Uses `BeatGrid.fixedBandMatch`
/// for BPM-band filtering and `BeatGrid.lockEffectiveBPM` for inline manual BPM
/// corrections; all Track/Segment mutations go through the shared repositories.
@MainActor
final class LibraryViewModel: ObservableObject {
    @Published var rows: [LibraryRow] = []
    @Published var searchText: String = ""
    @Published var sort: LibrarySort = LibrarySort()
    @Published var bpmFilter: BPMFilter?
    @Published var folderFilter: LibraryFolderFilter = .all
    @Published private(set) var folders: [LibraryFolder] = []
    @Published var selection: Set<UUID> = []
    private var selectionAnchorID: UUID?
    @Published private(set) var sourceFolders: [SourceFolder] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var pendingDeletion: PendingTrackDeletion?
    @Published private(set) var pendingRestoreMismatch: PendingRestoreMismatch?
    @Published private(set) var pendingReAdd: PendingReAddRequest?
    @Published private(set) var addNotice: String?
    @Published private(set) var lastImportSummary: ImportSummary?
    @Published private(set) var errorMessage: String?

    /// Task 7 attaches the Track Inspector here without restructuring Library.
    var onOpenInspector: ((UUID, TrackInspectorFocus) -> Void)?
    var onPlaylistsChanged: (() -> Void)?

    let repository: LibraryRepository
    let playlistRepository: PlaylistRepository
    let importer: Importer
    let analysisQueue: AnalysisQueue?
    let analysisMonitor: AnalysisMonitor?
    let sourceFolderCoordinator: SourceFolderCoordinator?
    let downloadQueue: DownloadQueue
    let downloadTools: DownloadToolsModel

    private let analysisStore: LibraryAnalysisStore
    private let manualBPMStore: ManualBPMEditStore
    private let restoreService: TrackRestoreService
    private let revealHandler: (Track) -> Void
    private let locateURLProvider: ((Track) -> URL?)?
    private var monitorCancellable: AnyCancellable?

    init(
        store: LibraryStore,
        repository: LibraryRepository,
        playlistRepository: PlaylistRepository,
        importer: Importer,
        analysisQueue: AnalysisQueue? = nil,
        analysisMonitor: AnalysisMonitor? = nil,
        sourceFolderCoordinator: SourceFolderCoordinator? = nil,
        downloadQueue: DownloadQueue? = nil,
        downloadTools: DownloadToolsModel? = nil,
        revealHandler: @escaping (Track) -> Void = { TrackFileAccess.reveal($0) },
        locateURLProvider: ((Track) -> URL?)? = nil
    ) {
        self.repository = repository
        self.playlistRepository = playlistRepository
        self.importer = importer
        self.analysisQueue = analysisQueue
        self.analysisMonitor = analysisMonitor
        self.sourceFolderCoordinator = sourceFolderCoordinator
        let resolvedDownloadQueue = downloadQueue ?? DownloadQueue()
        self.downloadQueue = resolvedDownloadQueue
        let resolvedDownloadTools = downloadTools ?? DownloadToolsModel(
            locator: InstalledToolSetLocator(
                toolsDirectory: ToolPaths.defaultToolsDirectory()
            ),
            installer: ToolInstaller(
                toolsDirectory: ToolPaths.defaultToolsDirectory(),
                downloader: URLSessionToolDownloader(),
                extractor: DittoToolArchiveExtractor()
            )
        )
        self.downloadTools = resolvedDownloadTools
        if case .checking = resolvedDownloadTools.state {
            resolvedDownloadTools.refresh()
        }
        let analysisStore = LibraryAnalysisStore(store: store)
        self.analysisStore = analysisStore
        self.manualBPMStore = ManualBPMEditStore(
            repository: repository,
            analysisStore: analysisStore
        )
        self.restoreService = TrackRestoreService(
            repository: repository,
            importer: importer
        )
        self.revealHandler = revealHandler
        self.locateURLProvider = locateURLProvider

        resolvedDownloadQueue.onFileDownloaded = { [weak self] fileURL, destinationFolder in
            self?.handleDownloadedFile(fileURL: fileURL, destinationFolder: destinationFolder)
        }
        if let analysisMonitor {
            monitorCancellable = analysisMonitor.objectWillChange.sink { [weak self] _ in
                Task { @MainActor in
                    self?.syncAnalysisJobs()
                }
            }
        }
        refresh()
    }

    // MARK: - Downloads

    var needsSourceFolderForDownload: Bool {
        sourceFolders.isEmpty
    }

    func validateDownload(
        urlsText: String,
        folderID: UUID
    ) -> Result<DownloadInput, DownloadValidationError> {
        let lines = urlsText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            let error = DownloadValidationError(message: "Enter at least one URL.")
            errorMessage = error.message
            return .failure(error)
        }
        var urls: [URL] = []
        for line in lines {
            guard let url = URL(string: line) else {
                let error = DownloadValidationError(
                    message: DownloadError.invalidURL.localizedDescription
                )
                errorMessage = error.message
                return .failure(error)
            }
            do {
                try DownloadSourceValidator.validate(url)
            } catch {
                let validationError = DownloadValidationError(
                    message: error.localizedDescription
                )
                errorMessage = validationError.message
                return .failure(validationError)
            }
            urls.append(url)
        }
        let folder = sourceFolders.first(where: { $0.id == folderID })
            ?? (try? repository.loadSourceFolder(id: folderID))
        guard let folder else {
            let error = DownloadValidationError(message: "Choose a Source Folder.")
            errorMessage = error.message
            return .failure(error)
        }
        return .success(
            DownloadInput(urls: urls, destinationFolder: folder.path)
        )
    }

    func enqueueDownload(_ input: DownloadInput) {
        errorMessage = nil
        downloadQueue.enqueue(
            urls: input.urls,
            destinationFolder: input.destinationFolder
        )
    }

    func startDownload(urlsText: String, folderID: UUID) -> String? {
        switch validateDownload(urlsText: urlsText, folderID: folderID) {
        case let .success(input):
            enqueueDownload(input)
            return nil
        case let .failure(error):
            return error.message
        }
    }

    func startDownloadAfterPreparingTools(
        urlsText: String,
        folderID: UUID
    ) async -> DownloadStartOutcome {
        let input: DownloadInput
        switch validateDownload(urlsText: urlsText, folderID: folderID) {
        case let .success(value):
            input = value
        case let .failure(error):
            return .failed(error.message)
        }
        let ready = await downloadTools.prepareForDownload()
        guard !Task.isCancelled else {
            return .cancelled
        }
        if ready {
            enqueueDownload(input)
            return .started
        }
        if case let .failed(message) = downloadTools.state {
            return .failed(message)
        }
        return .cancelled
    }

    private func handleDownloadedFile(fileURL: URL, destinationFolder: URL) {
        let folder = sourceFolders.first {
            $0.path.standardizedFileURL == destinationFolder.standardizedFileURL
        } ?? (try? repository.loadSourceFolders())?.first {
            $0.path.standardizedFileURL == destinationFolder.standardizedFileURL
        }
        guard let folder else {
            errorMessage = "Downloaded audio could not be matched to a Source Folder."
            return
        }
        Task { @MainActor in
            let report: ImportReport
            if let coordinator = self.sourceFolderCoordinator {
                report = await coordinator.importExplicitly(fileURL, folder: folder)
            } else {
                report = self.importer.importBatch(
                    at: [fileURL],
                    mode: folder.mode,
                    allowDeletedRevival: true
                )
            }
            let summary = ImportSummary(
                importedTrackIDs: report.importedTrackIDs,
                revivedTrackIDs: report.revivedTrackIDs,
                duplicateTrackIDs: report.duplicatesByHash,
                undecodable: report.undecodable.map { ($0.0, $0.1) }
            )
            self.lastImportSummary = summary
            let analyzeIDs = report.importedTrackIDs + report.revivedTrackIDs
            if !analyzeIDs.isEmpty {
                self.analysisQueue?.enqueue(trackIDs: analyzeIDs, priority: .batch)
            }
            self.refresh()
            self.onPlaylistsChanged?()
        }
    }

    // MARK: - Drag selection

    /// Clicking the drag grip selects the row unless it is already part of a
    /// multi-selection, in which case that selection is preserved.
    func selectTrackForDrag(_ trackID: UUID) {
        if !selection.contains(trackID) {
            selection = [trackID]
        }
    }

    /// Title-cell mouse-down selection. Preserves an existing multi-selection
    /// so a drag from any selected row carries the whole set; supports Command
    /// toggle and Shift range like a native table.
    func handleTrackMouseDown(_ trackID: UUID, modifiers: NSEvent.ModifierFlags) {
        let orderedIDs = visibleRows.map(\.id)
        guard let index = orderedIDs.firstIndex(of: trackID) else { return }
        if modifiers.contains(.shift),
           let anchor = selectionAnchorID,
           let anchorIndex = orderedIDs.firstIndex(of: anchor) {
            let lower = min(anchorIndex, index)
            let upper = max(anchorIndex, index)
            selection = Set(orderedIDs[lower...upper])
            return
        }
        if modifiers.contains(.command) {
            if selection.contains(trackID) {
                selection.remove(trackID)
            } else {
                selection.insert(trackID)
            }
            selectionAnchorID = trackID
            return
        }
        if !selection.contains(trackID) {
            selection = [trackID]
        }
        selectionAnchorID = trackID
    }

    /// IDs carried by a drag started from `trackID`: all selected visible rows
    /// when the dragged row is selected, otherwise only that row.
    func dragTrackIDs(for trackID: UUID) -> [UUID] {
        if selection.contains(trackID) {
            return visibleRows
                .filter { selection.contains($0.id) }
                .map(\.id)
        }
        return [trackID]
    }

    // MARK: - Rows / filtering

    var deletedTrackCount: Int {
        rows.filter(\.isDeleted).count
    }

    var hasAvailableTracks: Bool {
        rows.contains { $0.track.status == .present }
    }

    var hasActiveTrackFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || bpmFilter != nil
            || folderFilter != .all
    }

    func clearTrackFilters() {
        searchText = ""
        bpmFilter = nil
        folderFilter = .all
    }

    var visibleRows: [LibraryRow] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = rows.filter { row in
            if !needle.isEmpty {
                let haystack = [
                    row.track.title,
                    row.track.artist,
                    row.track.album ?? "",
                    row.track.genre ?? "",
                    row.track.comment
                ].joined(separator: " ").lowercased()
                if !haystack.contains(needle) { return false }
            }
            switch folderFilter {
            case .deleted:
                if !row.isDeleted { return false }
            case .all:
                if row.isDeleted { return false }
            case .unfiled:
                if row.isDeleted || row.track.folderID != nil { return false }
            case let .folder(id):
                if row.isDeleted || row.track.folderID != id { return false }
            }
            if let bpmFilter {
                guard let analysis = row.analysis,
                      BeatGrid.matchesFixedBand(
                        analysis,
                        targetBPM: bpmFilter.targetBPM,
                        tolerance: bpmFilter.tolerance
                      ) else { return false }
            }
            return true
        }
        return sorted(filtered)
    }

    func matchKind(for row: LibraryRow) -> BeatGrid.FixedBandMatch? {
        guard let bpmFilter, let analysis = row.analysis else { return nil }
        return BeatGrid.fixedBandMatch(
            analysis,
            targetBPM: bpmFilter.targetBPM,
            tolerance: bpmFilter.tolerance
        )
    }

    func refresh() {
        do {
            let tracks = try repository.loadTracks(includeUnavailable: true)
            let analyses = try analysisStore.loadLatestAnalyses()
            let segmentCounts = try loadSegmentCounts()
            let jobs = currentJobs()
            var jobsByTrack: [UUID: AnalysisJob] = [:]
            for job in jobs { jobsByTrack[job.trackID] = job }

            rows = tracks.map { track in
                LibraryRow(
                    track: track,
                    analysis: analyses[track.contentSHA256],
                    analysisJob: jobsByTrack[track.id],
                    segmentsCount: segmentCounts[track.id] ?? 0
                )
            }
            sourceFolders = try repository.loadSourceFolders()
            folders = try repository.loadFolders()
            if case let .folder(id) = folderFilter,
               !folders.contains(where: { $0.id == id }) {
                folderFilter = .all
            }
            playlists = try playlistRepository.loadPlaylists()
            selection.formIntersection(Set(rows.map(\.id)))
            if let selectionAnchorID, !selection.contains(selectionAnchorID) {
                self.selectionAnchorID = nil
            }
            errorMessage = nil
        } catch {
            errorMessage = "Could not load Track Library: \(error.localizedDescription)"
        }
    }

    // MARK: - Import

    @discardableResult
    func importFiles(urls: [URL], mode: StorageModeChoice) async -> ImportSummary {
        let report = importer.importBatch(at: urls, mode: mode)
        let summary = ImportSummary(
            importedTrackIDs: report.importedTrackIDs,
            revivedTrackIDs: report.revivedTrackIDs,
            duplicateTrackIDs: report.duplicatesByHash,
            undecodable: report.undecodable.map { (url: $0.0, reason: $0.1) }
        )
        lastImportSummary = summary
        let analyzeIDs = report.importedTrackIDs + report.revivedTrackIDs
        if let analysisQueue, !analyzeIDs.isEmpty {
            analysisQueue.enqueue(trackIDs: analyzeIDs, priority: .batch)
        }
        refresh()
        onPlaylistsChanged?()
        return summary
    }

    @discardableResult
    func importFromDrop(urls: [URL]) async -> ImportSummary {
        await importFiles(urls: urls, mode: .copyDefault)
    }

    func dismissImportSummary() {
        lastImportSummary = nil
    }

    func recordImportSummary(_ summary: ImportSummary) {
        lastImportSummary = summary
    }

    // MARK: - BPM correction

    func updateBPM(trackID: UUID, bpm: Double) {
        guard bpm.isFinite, bpm > 0 else {
            errorMessage = "BPM must be greater than 0."
            return
        }
        do {
            try manualBPMStore.setManualBPM(trackID: trackID, bpm: bpm)
            refresh()
        } catch {
            errorMessage = "Could not update BPM: \(error.localizedDescription)"
        }
    }

    // MARK: - Segments

    func segments(for trackID: UUID) -> [TrackSegment] {
        (try? repository.loadSegments(trackID: trackID)) ?? []
    }

    func segments(for row: LibraryRow) -> [TrackSegment] {
        segments(for: row.track.id)
    }

    func renameSegment(trackID: UUID, segmentID: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateSegments(trackID: trackID) { segments in
            guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return }
            segments[index].name = trimmed
        }
    }

    func recolorSegment(trackID: UUID, segmentID: UUID, tag: AnnotationTag) {
        updateSegments(trackID: trackID) { segments in
            guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return }
            segments[index].tag = tag
        }
    }

    func deleteSegment(trackID: UUID, segmentID: UUID) {
        updateSegments(trackID: trackID) { segments in
            segments.removeAll { $0.id == segmentID }
        }
    }

    private func updateSegments(trackID: UUID, _ mutate: (inout [TrackSegment]) -> Void) {
        do {
            var segments = try repository.loadSegments(trackID: trackID)
            mutate(&segments)
            try repository.saveSegments(trackID: trackID, segments: segments)
            refresh()
        } catch {
            errorMessage = "Could not update Segments: \(error.localizedDescription)"
        }
    }

    // MARK: - Library Folders / Curation

    @discardableResult
    func createFolder(name: String) -> LibraryFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Folder name is required."
            return nil
        }
        do {
            let folder = try repository.createFolder(name: trimmed)
            refresh()
            return folder
        } catch {
            errorMessage = "Could not create Folder: \(error.localizedDescription)"
            return nil
        }
    }

    func renameFolder(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try repository.renameFolder(id: id, name: trimmed)
            refresh()
        } catch {
            errorMessage = "Could not rename Folder: \(error.localizedDescription)"
        }
    }

    func deleteFolder(id: UUID) {
        do {
            try repository.deleteFolder(id: id)
            refresh()
        } catch {
            errorMessage = "Could not delete Folder: \(error.localizedDescription)"
        }
    }

    func assignTracks(_ trackIDs: [UUID], to folderID: UUID?) {
        guard !trackIDs.isEmpty else { return }
        do {
            try repository.assignFolder(trackIDs: trackIDs, folderID: folderID)
            refresh()
        } catch {
            errorMessage = "Could not move Tracks: \(error.localizedDescription)"
        }
    }

    func assignSelection(to folderID: UUID?) {
        assignTracks(Array(selection), to: folderID)
    }

    // MARK: - Add to Playlist

    func addToPlaylist(trackIDs: [UUID], playlistID: UUID) {
        guard !trackIDs.isEmpty else { return }
        do {
            let titles = trackTitles(for: trackIDs)
            let playlistName = playlists.first(where: { $0.id == playlistID })?.name
                ?? (try? playlistRepository.loadPlaylist(id: playlistID)?.name)
                ?? "Playlist"
            let assessment = try ReAddCopyPlanner.assess(
                trackIDs: trackIDs,
                playlistID: playlistID,
                trackTitles: titles,
                repository: playlistRepository
            )
            if let request = ReAddCopyPlanner.pendingRequest(
                from: assessment,
                playlistID: playlistID,
                playlistName: playlistName,
                trackIDs: trackIDs
            ) {
                pendingReAdd = request
                return
            }
            try playlistRepository.appendMainTracks(trackIDs: trackIDs, playlistID: playlistID)
            refresh()
            addNotice = ReAddCopyPlanner.duplicateNotice(
                for: assessment.alreadyInPlaylistTitles,
                playlistName: playlistName
            )
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not add Tracks to Playlist: \(error.localizedDescription)"
        }
    }

    func confirmReAdd(selections: [UUID: UUID]) {
        guard let request = pendingReAdd else { return }
        var copies: [UUID: UUID] = [:]
        for candidate in request.candidates {
            if let chosen = selections[candidate.trackID],
               candidate.occurrences.contains(where: { $0.id == chosen }) {
                copies[candidate.trackID] = chosen
            }
        }
        do {
            try playlistRepository.appendMainTracks(
                trackIDs: request.trackIDs,
                playlistID: request.playlistID,
                copies: copies
            )
            pendingReAdd = nil
            refresh()
            addNotice = ReAddCopyPlanner.duplicateNotice(
                for: request.alreadyInPlaylistTitles,
                playlistName: request.playlistName
            )
            onPlaylistsChanged?()
        } catch {
            errorMessage = "Could not add Tracks to Playlist: \(error.localizedDescription)"
        }
    }

    func cancelReAdd() {
        pendingReAdd = nil
    }

    func dismissAddNotice() {
        addNotice = nil
    }

    private func trackTitles(for trackIDs: [UUID]) -> [UUID: String] {
        var titles: [UUID: String] = [:]
        for id in trackIDs {
            if let row = rows.first(where: { $0.id == id }) {
                titles[id] = row.track.title
            } else if let track = try? repository.loadTrack(id: id) {
                titles[id] = track.title
            } else {
                titles[id] = ""
            }
        }
        return titles
    }

    func addSelectionToPlaylist(playlistID: UUID) {
        let orderedIDs = visibleRows.filter { selection.contains($0.id) }.map(\.id)
        addToPlaylist(trackIDs: orderedIDs, playlistID: playlistID)
    }

    // MARK: - Restore Deleted

    func restoreDeletedTrack(id: UUID, forceLocate: Bool = false) async {
        guard let track = try? repository.loadTrack(id: id) else {
            errorMessage = "Track not found."
            return
        }
        guard track.status == .deleted else {
            errorMessage = "Track is not deleted."
            return
        }
        if !forceLocate {
            let service = restoreService
            let candidate = await Task.detached(priority: .userInitiated) {
                service.locateCandidate(for: track)
            }.value
            if let candidate {
                await finishRestore(trackID: id, candidateURL: candidate)
                return
            }
        }
        let url: URL?
        if let locateURLProvider {
            url = locateURLProvider(track)
        } else {
            url = Self.openLocatePanel(for: track)
        }
        guard let url else { return }
        await finishRestore(trackID: id, candidateURL: url)
    }

    func restoreDeletedTracks(ids: [UUID]) async {
        var restoredAny = false
        var unresolved: [String] = []
        for id in ids {
            guard let track = try? repository.loadTrack(id: id),
                  track.status == .deleted else { continue }
            let service = restoreService
            guard let candidate = await Task.detached(priority: .userInitiated, operation: {
                service.locateCandidate(for: track)
            }).value else {
                unresolved.append(track.title.isEmpty ? "Untitled" : track.title)
                continue
            }
            let outcome = service.restore(trackID: id, using: candidate)
            switch outcome {
            case .restored(let restored):
                restoredAny = true
                selection.remove(restored.id)
            case .contentMismatch:
                unresolved.append("\(track.title) (different file found)")
            case .failed(let reason):
                unresolved.append("\(track.title): \(reason)")
            }
        }
        if restoredAny {
            errorMessage = nil
            refresh()
            onPlaylistsChanged?()
        }
        if !unresolved.isEmpty {
            let noun = unresolved.count == 1 ? "Track" : "Tracks"
            errorMessage = "Could not restore \(unresolved.count) \(noun): "
                + unresolved.joined(separator: "; ")
                + ". Use Restore with Locate for Tracks whose audio moved."
        }
    }

    private func finishRestore(trackID: UUID, candidateURL: URL) async {
        let service = restoreService
        let outcome = service.restore(trackID: trackID, using: candidateURL)
        switch outcome {
        case .restored(let track):
            selection.remove(track.id)
            errorMessage = nil
            refresh()
            onPlaylistsChanged?()
        case .contentMismatch:
            pendingRestoreMismatch = PendingRestoreMismatch(
                trackID: trackID,
                candidateURL: candidateURL
            )
        case .failed(let reason):
            errorMessage = "Could not restore Track: \(reason)"
            refresh()
        }
    }

    func cancelRestoreMismatch() {
        pendingRestoreMismatch = nil
    }

    /// The Locate file did not match the deleted Track's content hash. The new
    /// file is imported as its own Track; the old deleted Track remains intact.
    func importMismatchedRestoreAsNewTrack() async {
        guard let prompt = pendingRestoreMismatch else { return }
        pendingRestoreMismatch = nil
        guard let track = try? repository.loadTrack(id: prompt.trackID) else { return }
        let mode: StorageModeChoice
        switch track.storageMode {
        case .managedCopy: mode = .copyDefault
        case .reference: mode = .reference
        }
        _ = await importFiles(urls: [prompt.candidateURL], mode: mode)
        onPlaylistsChanged?()
    }

    // MARK: - Delete

    func deleteSelection() {
        let selected = rows.filter { selection.contains($0.id) }
        guard !selected.isEmpty else { return }
        do {
            let selectedIDs = Set(selected.map(\.id))
            let snapshots = try playlistRepository.loadAllSnapshots()
            let affected = snapshots
                .filter { snapshot in
                    snapshot.entries.contains { selectedIDs.contains($0.trackID) }
                }
                .map(\.playlist)
            pendingDeletion = PendingTrackDeletion(
                tracks: selected.map(\.track),
                affectedPlaylists: affected
            )
        } catch {
            errorMessage = "Could not prepare deletion: \(error.localizedDescription)"
        }
    }

    func cancelDeleteSelection() {
        pendingDeletion = nil
    }

    func confirmDeleteSelection() {
        guard let request = pendingDeletion else { return }
        pendingDeletion = nil
        var failures: [String] = []
        for track in request.tracks {
            do {
                try repository.markTrackDeleted(id: track.id)
            } catch {
                let title = track.title.isEmpty ? track.sourcePath.lastPathComponent : track.title
                failures.append("\(title): \(error.localizedDescription)")
            }
        }
        selection.subtract(Set(request.tracks.map(\.id)))
        if !failures.isEmpty {
            errorMessage = "Could not delete: " + failures.joined(separator: "; ")
        }
        refresh()
        onPlaylistsChanged?()
    }

    // MARK: - Locate / reveal

    func locate(trackID: UUID) {
        guard let track = try? repository.loadTrack(id: trackID) else { return }
        guard let url = locateURLProvider?(track) ?? Self.openLocatePanel(for: track) else { return }
        let mode: StorageModeChoice
        switch track.storageMode {
        case .managedCopy: mode = .copyDefault
        case .reference: mode = .reference
        }
        relink(trackID: trackID, to: url, mode: mode)
    }

    @discardableResult
    func relink(trackID: UUID, to url: URL, mode: StorageModeChoice) -> Bool {
        do {
            try repository.updateTrackAfterLocate(id: trackID, url: url, mode: mode)
            refresh()
            return true
        } catch {
            errorMessage = "Could not locate Track: \(error.localizedDescription)"
            return false
        }
    }

    func reveal(trackID: UUID) {
        guard let track = try? repository.loadTrack(id: trackID) else { return }
        revealHandler(track)
    }

    // MARK: - Inspector routing (Task 7)

    func openInspector(trackID: UUID, focus: TrackInspectorFocus) {
        onOpenInspector?(trackID, focus)
    }

    // MARK: - Source folders

    func addSourceFolder(url: URL, mode: StorageModeChoice) async {
        guard let sourceFolderCoordinator else {
            errorMessage = "Source Folders are unavailable."
            return
        }
        do {
            try await sourceFolderCoordinator.addFolder(url: url, mode: mode)
            refresh()
        } catch {
            errorMessage = "Could not add Source Folder: \(error.localizedDescription)"
        }
    }

    func removeSourceFolder(id: UUID) {
        guard let sourceFolderCoordinator else {
            errorMessage = "Source Folders are unavailable."
            return
        }
        do {
            try sourceFolderCoordinator.removeFolder(id: id)
            errorMessage = nil
        } catch {
            errorMessage = "Could not remove Source Folder: \(error.localizedDescription)"
        }
        refresh()
        onPlaylistsChanged?()
    }

    func scanSourceFolder(id: UUID) async {
        guard let sourceFolderCoordinator else { return }
        await sourceFolderCoordinator.scanNow(id: id)
        refresh()
    }

    // MARK: - Analysis queue

    var analysisSnapshot: AnalysisQueueSnapshot {
        analysisQueue?.snapshot()
            ?? analysisMonitor?.snapshot
            ?? AnalysisQueueSnapshot(active: 0, queued: 0, failed: 0, completedCount: 0)
    }

    var analysisJobs: [AnalysisJob] {
        currentJobs()
    }

    func retryAnalysis(trackID: UUID) {
        if let analysisMonitor {
            analysisMonitor.retry(trackID: trackID)
        } else {
            analysisQueue?.retry(trackID: trackID)
        }
        syncAnalysisJobs()
    }

    func trackTitle(for trackID: UUID) -> String {
        if let title = rows.first(where: { $0.id == trackID })?.track.title, !title.isEmpty {
            return title
        }
        if let title = try? repository.loadTrack(id: trackID)?.title, !title.isEmpty {
            return title
        }
        return String(trackID.uuidString.prefix(8))
    }

    private func currentJobs() -> [AnalysisJob] {
        analysisQueue?.jobs() ?? analysisMonitor?.jobs ?? []
    }

    private func syncAnalysisJobs() {
        let jobs = currentJobs()
        var jobsByTrack: [UUID: AnalysisJob] = [:]
        for job in jobs { jobsByTrack[job.trackID] = job }
        for index in rows.indices {
            let newJob = jobsByTrack[rows[index].id]
            if rows[index].analysisJob != newJob {
                rows[index].analysisJob = newJob
            }
        }
    }

    // MARK: - Sorting / loading helpers

    private func sorted(_ input: [LibraryRow]) -> [LibraryRow] {
        input.sorted { lhs, rhs in
            let result: Int
            switch sort.field {
            case .title:
                result = directional(compareStrings(lhs.track.title, rhs.track.title))
            case .artist:
                result = directional(compareStrings(lhs.track.artist, rhs.track.artist))
            case .duration:
                result = directional(compareNumbers(lhs.durationSeconds, rhs.durationSeconds))
            case .bpm:
                switch (lhs.effectiveBPM, rhs.effectiveBPM) {
                case let (left?, right?):
                    result = directional(compareNumbers(left, right))
                case (nil, nil):
                    result = 0
                case (nil, _):
                    result = 1
                case (_, nil):
                    result = -1
                }
            case .genre:
                result = directional(compareStrings(lhs.track.genre ?? "", rhs.track.genre ?? ""))
            case .analysis:
                result = directional(compareNumbers(
                    Double(analysisRank(lhs)),
                    Double(analysisRank(rhs))
                ))
            }
            if result != 0 { return result < 0 }
            if lhs.track.importedAt != rhs.track.importedAt {
                return lhs.track.importedAt < rhs.track.importedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func directional(_ result: Int) -> Int {
        sort.ascending ? result : -result
    }

    private func compareStrings(_ lhs: String, _ rhs: String) -> Int {
        switch lhs.localizedCaseInsensitiveCompare(rhs) {
        case .orderedAscending: return -1
        case .orderedDescending: return 1
        case .orderedSame: return 0
        }
    }

    private func compareNumbers(_ lhs: Double, _ rhs: Double) -> Int {
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return 0
    }

    private func analysisRank(_ row: LibraryRow) -> Int {
        if let job = row.analysisJob {
            switch job.state {
            case .running: return 0
            case .queued: return 1
            case .failed: return 5
            case .completed: break
            }
        }
        guard let analysis = row.analysis else { return 6 }
        switch analysis.bpmState {
        case .measured: return 2
        case .noBPM: return 3
        case .unmeasured: return 4
        }
    }

    private func loadSegmentCounts() throws -> [UUID: Int] {
        try analysisStore.store.dbWriter.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT track_id, COUNT(*) AS count FROM track_segment GROUP BY track_id"
            )
            var counts: [UUID: Int] = [:]
            for row in rows {
                guard let id = UUID(uuidString: row["track_id"]) else { continue }
                let value: Int = row["count"]
                counts[id] = value
            }
            return counts
        }
    }

    private static func openLocatePanel(for track: Track) -> URL? {
        let panel = NSOpenPanel()
        let name = track.title.isEmpty ? track.sourcePath.lastPathComponent : track.title
        panel.title = "Locate \(name)"
        panel.prompt = "Locate"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

