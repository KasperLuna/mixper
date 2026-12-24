import Foundation
import Combine

/// Library browser: search over title/artist/album, fixed-BPM band filtering
/// via the shared `BeatGrid.fixedBandMatch` (so ×2/÷2 matches carry a visible
/// match kind, never presented as exact), and the no-BPM/unmeasured grouping.
///
/// The SwiftUI view owns virtualization (`List`/`Table`); this view model only
/// holds the already-resolved row array and cheap predicates, so a 10⁴+ library
/// never re-derives BPM relationships per frame.
@MainActor
final class LibraryViewModel: ObservableObject {
    struct Row: Identifiable, Equatable {
        let track: Track
        var analysis: AudioAnalysis? = nil
        var artworkURL: URL? = nil

        var id: UUID { track.id }

        var bpmState: BPMState { analysis?.bpmState ?? .unmeasured }
        var isUnmeasuredLike: Bool {
            guard let analysis else { return true }
            switch analysis.bpmState {
            case .unmeasured, .noBPM: return true
            case .measured: return false
            }
        }
    }

    @Published var allRows: [Row]
    @Published var searchText = ""
    /// `nil` disables the fixed-BPM band filter.
    @Published var targetBPM: Double? = nil
    @Published var tolerance: Double = 2
    @Published private(set) var analyzingTrackIDs: Set<UUID> = []
    @Published private(set) var errorMessages: [UUID: String] = [:]

    private let repository: BuildRepository?
    private let artworkRoot: URL?

    init(rows: [Row] = [], repository: BuildRepository? = nil, artworkRoot: URL? = nil) {
        self.allRows = rows
        self.repository = repository
        self.artworkRoot = artworkRoot
    }

    /// Loads the library through the repository so a managed-copy track resolves
    /// to its in-library URL, and artwork comes from the Task 2 disk cache.
    convenience init(repository: BuildRepository, artworkRoot: URL?) throws {
        self.init(rows: [], repository: repository, artworkRoot: artworkRoot)
        try reload()
    }

    /// Re-reads tracks + latest analyses. Used after import and launch
    /// reconciliation so `Track.status` changes and new rows reach the UI.
    func reload() throws {
        guard let repository else { return }
        let tracks = try repository.loadTracks()
        let analyses = try repository.loadLatestAnalyses()
        let cache = artworkRoot.map { ArtworkCache(libraryRoot: $0) }
        allRows = tracks.map { track in
            Row(
                track: track,
                analysis: analyses[track.contentSHA256],
                artworkURL: cache?.cachedURL(contentSHA256: track.contentSHA256)
            )
        }
    }

    // MARK: - Import / launch reconciliation

    /// Import surface logic: batch-import, enqueue fresh tracks for analysis,
    /// refresh rows, and return names/reasons for anything undecodable.
    func importFiles(
        _ urls: [URL],
        mode: StorageModeChoice,
        importer: Importer,
        analysisQueue: AnalysisQueue?
    ) async -> ImportSummary {
        let report = importer.importBatch(at: urls, mode: mode)
        try? reload()
        if let analysisQueue, !report.importedTrackIDs.isEmpty {
            analysisQueue.enqueue(trackIDs: report.importedTrackIDs, priority: .batch)
        }
        return ImportSummary(
            importedTrackIDs: report.importedTrackIDs,
            duplicateTrackIDs: report.duplicatesByHash,
            undecodable: report.undecodable.map { (url: $0.0, reason: $0.1) }
        )
    }

    /// Reads the reconcile report (persisted `Track.status`) and refreshes rows.
    @discardableResult
    func reconcileLibrary(using importer: Importer) throws -> ReconciliationReport {
        let report = try importer.reconcile()
        try reload()
        return report
    }

    // MARK: - Filtering

    func matchKind(for row: Row) -> BeatGrid.FixedBandMatch? {
        guard let targetBPM, let analysis = row.analysis else { return nil }
        return BeatGrid.fixedBandMatch(analysis, targetBPM: targetBPM, tolerance: tolerance)
    }

    func searchFilteredRows() -> [Row] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return allRows }
        return allRows.filter { row in
            row.track.title.lowercased().contains(needle)
                || row.track.artist.lowercased().contains(needle)
                || (row.track.album ?? "").lowercased().contains(needle)
        }
    }

    /// Rows inside the target band (exact or octave-equivalent). Empty when no
    /// target is set.
    func bandMatchedRows() -> [Row] {
        guard targetBPM != nil else { return [] }
        return searchFilteredRows().filter { matchKind(for: $0) != nil }
    }

    /// noBPM + unmeasured stay visible in their own grouping even while a band
    /// filter is active; they are never folded into band results.
    func unmeasuredRows() -> [Row] {
        searchFilteredRows().filter(\.isUnmeasuredLike)
    }

    /// What a non-filtering library list shows: every search match.
    func visibleRows() -> [Row] {
        searchFilteredRows()
    }

    // MARK: - Analysis callbacks (delivered off-main by AnalysisQueue)

    /// Hop to the main actor before publishing UI state. Wire as
    /// `queue.onProgress = viewModel.handleAnalysisProgress`.
    nonisolated func handleAnalysisProgress(trackID: UUID, analysis: AudioAnalysis?) {
        Task { @MainActor in
            self.applyAnalysis(trackID: trackID, analysis: analysis)
        }
    }

    nonisolated func handleAnalysisError(trackID: UUID, error: Error) {
        Task { @MainActor in
            self.markAnalysisError(trackID: trackID, error: error)
        }
    }

    /// Records the error kind only (no messages/paths) for the row badge.
    func markAnalysisError(trackID: UUID, error: Error) {
        analyzingTrackIDs.remove(trackID)
        errorMessages[trackID] = String(describing: type(of: error))
    }

    func applyAnalysis(trackID: UUID, analysis: AudioAnalysis?) {
        guard let index = allRows.firstIndex(where: { $0.track.id == trackID }) else { return }
        if let analysis {
            allRows[index].analysis = analysis
            analyzingTrackIDs.remove(trackID)
            errorMessages[trackID] = nil
        } else {
            analyzingTrackIDs.insert(trackID)
        }
    }
}
