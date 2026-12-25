import Foundation
import Combine

enum TrackInspectorError: Error, Equatable {
    case trackNotFound(UUID)
    case invalidBPM
    case emptySegmentName
    case invalidSegmentRange
}

/// Track Inspector state: metadata, BPM readout/correction, analysis values,
/// waveform/peaks, and track-level Segments shared by every Playlist.
@MainActor
final class TrackInspectorViewModel: ObservableObject {
    @Published private(set) var track: Track?
    @Published private(set) var analysis: AudioAnalysis?
    @Published private(set) var segments: [TrackSegment] = []
    @Published private(set) var peaks: WaveformPeaks?
    @Published private(set) var folders: [LibraryFolder] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var isPlaying: Bool = false
    @Published var selectedSegmentID: UUID?

    let trackID: UUID
    let focus: TrackInspectorFocus
    let openedFromPlaylist: Bool
    let waveformEditor: WaveformEditorViewModel

    var onTracksChanged: (() -> Void)?
    var onSegmentsChanged: ((UUID, [TrackSegment]) -> Void)?

    static let sharedSegmentHintText = "Segments are shared by every Playlist that uses this Track."

    private let store: LibraryStore
    private let repository: LibraryRepository
    private let analysisStore: LibraryAnalysisStore
    private let manualBPMStore: ManualBPMEditStore
    private let playbackEngine: PlaybackControlling?
    private var previewLoadedTrackID: UUID?
    private var waveformPlayheadCancellable: AnyCancellable?
    private var isSyncingPlayhead = false

    init(
        store: LibraryStore,
        repository: LibraryRepository,
        trackID: UUID,
        focus: TrackInspectorFocus = .info,
        openedFromPlaylist: Bool = false,
        playbackEngine: PlaybackControlling? = nil
    ) {
        self.store = store
        self.repository = repository
        self.trackID = trackID
        self.focus = focus
        self.openedFromPlaylist = openedFromPlaylist
        self.playbackEngine = playbackEngine
        let analysisStore = LibraryAnalysisStore(store: store)
        self.analysisStore = analysisStore
        self.manualBPMStore = ManualBPMEditStore(
            repository: repository,
            analysisStore: analysisStore
        )
        self.waveformEditor = WaveformEditorViewModel(interactionMode: .segmentOnly)
        waveformPlayheadCancellable = waveformEditor.$playheadSourceSeconds
            .dropFirst()
            .sink { [weak self] source in
                self?.waveformPlayheadDidChange(source)
            }
        reload()
    }

    // MARK: - Derived state

    var focusOnSegments: Bool {
        focus == .segments
    }

    var showsSharedSegmentHint: Bool {
        openedFromPlaylist
    }

    var sharedSegmentHint: String? {
        openedFromPlaylist ? Self.sharedSegmentHintText : nil
    }

    var durationSeconds: Double {
        guard let track else { return 0 }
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

    var isNoBPM: Bool {
        guard let analysis else { return false }
        if case .noBPM = analysis.bpmState { return true }
        return false
    }

    var isManualBPMLocked: Bool {
        analysis?.bpmLocked ?? false
    }

    var isWaveformReady: Bool {
        waveformEditor.isWaveformReady
    }

    // MARK: - Loading

    func reload() {
        do {
            guard let loadedTrack = try repository.loadTrack(id: trackID) else {
                track = nil
                analysis = nil
                segments = []
                peaks = nil
                errorMessage = "Track not found."
                selectedSegmentID = nil
                stopPreview()
                loadPreviewEngine()
                syncWaveform()
                waveformEditor.clearSelection()
                return
            }
            track = loadedTrack
            analysis = try analysisStore.latestAnalysis(contentSHA256: loadedTrack.contentSHA256)
            segments = try repository.loadSegments(trackID: trackID)
            folders = try repository.loadFolders()
            peaks = try WaveformPeaks.peaks(
                for: loadedTrack.contentSHA256,
                resolvedPeaksPerSecond: WaveformPeaks.defaultPeaksPerSecond,
                in: store
            )
            errorMessage = nil
        } catch {
            errorMessage = "Could not load Track: \(error.localizedDescription)"
        }
        syncWaveform()
        reconcileSelection()
        loadPreviewEngineIfNeeded()
    }

    // MARK: - Preview playback

    var canPreviewPlayback: Bool {
        playbackEngine != nil && track?.status == .present && durationSeconds > 0
    }

    func togglePreviewPlayback() {
        guard let engine = playbackEngine, canPreviewPlayback else { return }
        if isPlaying {
            engine.pause()
            isPlaying = false
            return
        }
        if waveformEditor.playheadSourceSeconds >= durationSeconds - 1e-6 {
            applyPlayhead(0, engineSeek: true)
        }
        engine.play()
        isPlaying = true
    }

    /// Driven by the Inspector view timer while playing.
    func tickPreview() {
        guard isPlaying, let engine = playbackEngine, durationSeconds > 0 else { return }
        let position = min(max(engine.currentPositionSeconds, 0), durationSeconds)
        applyPlayhead(position, engineSeek: false)
        if position >= durationSeconds - 1e-6 {
            engine.pause()
            isPlaying = false
        }
    }

    func stopPreview() {
        guard isPlaying else { return }
        playbackEngine?.pause()
        isPlaying = false
    }

    private func loadPreviewEngineIfNeeded() {
        guard previewLoadedTrackID != track?.id || previewLoadedTrackID == nil else { return }
        loadPreviewEngine()
    }

    private func loadPreviewEngine() {
        guard let engine = playbackEngine else { return }
        guard let track, track.status == .present, durationSeconds > 0 else {
            engine.load(program: [], startAt: 0)
            previewLoadedTrackID = nil
            isPlaying = false
            return
        }
        let item = ResolvedItem(
            sourceItemID: track.id,
            trackID: track.id,
            url: TrackFileAccess.location(for: track).url,
            isSilence: false,
            durationSeconds: durationSeconds,
            inFrame: 0,
            outFrame: track.durationFrames,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            transitionOutSeconds: 0,
            gainDB: 0,
            segmentID: nil
        )
        engine.load(program: [item], startAt: 0)
        previewLoadedTrackID = track.id
        isPlaying = false
    }

    private func applyPlayhead(_ seconds: Double, engineSeek: Bool) {
        let wasSyncing = isSyncingPlayhead
        isSyncingPlayhead = true
        _ = waveformEditor.seek(toSourceTime: seconds)
        isSyncingPlayhead = wasSyncing
        if engineSeek, let engine = playbackEngine, canPreviewPlayback {
            engine.startAt(itemIndex: 0, positionSeconds: seconds)
            if isPlaying { engine.play() }
        }
    }

    private func waveformPlayheadDidChange(_ source: Double) {
        guard !isSyncingPlayhead,
              canPreviewPlayback,
              !waveformEditor.isPointerActive else { return }
        let wasPlaying = isPlaying
        playbackEngine?.startAt(itemIndex: 0, positionSeconds: source)
        if wasPlaying {
            playbackEngine?.play()
        }
    }

    /// Keeps the waveform highlight/UUID aligned with the currently persisted
    /// Segments. A deleted or externally-removed Segment can no longer leave a
    /// stale selected range behind for the add-Segment action.
    private func reconcileSelection() {
        if let selectedSegmentID, !segments.contains(where: { $0.id == selectedSegmentID }) {
            self.selectedSegmentID = nil
        }
        guard let selection = waveformEditor.selection else { return }
        if let match = segments.first(where: {
            abs($0.startSeconds - selection.start) < 0.05
                && abs($0.endSeconds - selection.end) < 0.05
        }) {
            selectedSegmentID = match.id
        } else {
            selectedSegmentID = nil
            waveformEditor.clearSelection()
        }
    }

    private func syncWaveform() {
        waveformEditor.track = track
        waveformEditor.peaks = peaks
        waveformEditor.segments = segments
        waveformEditor.cues = []
        waveformEditor.edits = []
        waveformEditor.interactionMode = .segmentOnly
    }

    // MARK: - Metadata

    @discardableResult
    func saveMetadata(title: String, artist: String, genre: String?) -> Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGenre = genre?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGenre = (trimmedGenre?.isEmpty ?? true) ? nil : trimmedGenre
        do {
            try repository.updateTrackMetadata(
                id: trackID,
                title: cleanTitle,
                artist: cleanArtist,
                genre: cleanGenre
            )
            reload()
            onTracksChanged?()
            return true
        } catch {
            errorMessage = "Could not save metadata: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Curation

    @discardableResult
    func updateComment(_ comment: String) -> Bool {
        do {
            try repository.updateComment(trackID: trackID, comment: comment)
            reload()
            onTracksChanged?()
            return true
        } catch {
            errorMessage = "Could not save comment: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func setPlayCount(_ count: Int) -> Bool {
        do {
            try repository.setPlayCount(trackID: trackID, count: count)
            reload()
            onTracksChanged?()
            return true
        } catch {
            errorMessage = "Could not update play count: \(error.localizedDescription)"
            return false
        }
    }

    func resetPlayCount() {
        setPlayCount(0)
    }

    func setFolder(_ folderID: UUID?) {
        do {
            try repository.assignFolder(trackIDs: [trackID], folderID: folderID)
            reload()
            onTracksChanged?()
        } catch {
            errorMessage = "Could not update folder: \(error.localizedDescription)"
        }
    }

    // MARK: - BPM

    @discardableResult
    func setManualBPM(_ bpm: Double) -> Bool {
        guard bpm.isFinite, bpm > 0 else {
            errorMessage = "BPM must be greater than 0."
            return false
        }
        do {
            try manualBPMStore.setManualBPM(trackID: trackID, bpm: bpm)
            reload()
            onTracksChanged?()
            return true
        } catch {
            errorMessage = "Could not update BPM: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Segments

    @discardableResult
    func addSegment(name: String, tag: AnnotationTag, range: TimeRange) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Segment name is required."
            return false
        }
        guard range.duration > 0, range.start.isFinite, range.end.isFinite else {
            errorMessage = "Segment range is invalid."
            return false
        }
        guard track != nil else {
            errorMessage = "Track not found."
            return false
        }
        let duration = durationSeconds
        guard duration > 0 else {
            errorMessage = "Track duration is unavailable."
            return false
        }
        do {
            let candidate = TrackSegment(
                id: UUID(),
                trackID: trackID,
                startSeconds: range.start,
                endSeconds: range.end,
                name: trimmed,
                tag: tag
            )
            let existing = try repository.loadSegments(trackID: trackID)
            let merged = try AnnotationRules.insertingSegment(
                candidate,
                into: existing,
                trackDuration: duration
            )
            try repository.saveSegments(trackID: trackID, segments: merged)
            reload()
            onSegmentsChanged?(trackID, segments)
            onTracksChanged?()
            return true
        } catch {
            errorMessage = "Could not add Segment: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func commitSegmentManipulation(_ range: TimeRange) -> Bool {
        guard let id = selectedSegmentID,
              var segment = segments.first(where: { $0.id == id }),
              range.duration > 0 else { return false }
        segment.startSeconds = range.start
        segment.endSeconds = range.end
        do {
            let duration = durationSeconds
            let existing = try repository.loadSegments(trackID: trackID)
            let remaining = existing.filter { $0.id != id }
            let merged = try AnnotationRules.insertingSegment(
                segment,
                into: remaining,
                trackDuration: duration
            )
            try repository.saveSegments(trackID: trackID, segments: merged)
            reload()
            onSegmentsChanged?(trackID, segments)
            onTracksChanged?()
            selectSegment(id: id)
            return true
        } catch {
            errorMessage = "Could not update Segment: \(error.localizedDescription)"
            selectSegment(id: id)
            return false
        }
    }

    func renameSegment(segmentID: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Segment name is required."
            return
        }
        updateSegments { segments in
            guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return }
            segments[index].name = trimmed
        }
    }

    func recolorSegment(segmentID: UUID, tag: AnnotationTag) {
        updateSegments { segments in
            guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return }
            segments[index].tag = tag
        }
    }

    func deleteSegment(segmentID: UUID) {
        updateSegments { segments in
            segments.removeAll { $0.id == segmentID }
        }
    }

    private func updateSegments(_ mutate: (inout [TrackSegment]) -> Void) {
        do {
            var current = try repository.loadSegments(trackID: trackID)
            mutate(&current)
            try repository.saveSegments(trackID: trackID, segments: current)
            reload()
            onSegmentsChanged?(trackID, segments)
            onTracksChanged?()
        } catch {
            errorMessage = "Could not update Segments: \(error.localizedDescription)"
        }
    }

    func selectSegment(id: UUID) {
        guard let segment = segments.first(where: { $0.id == id }) else { return }
        selectedSegmentID = id
        waveformEditor.selection = TimeRange(
            start: segment.startSeconds,
            end: segment.endSeconds
        )
        waveformEditor.selectionPopover = nil
    }

    func clearSelection() {
        selectedSegmentID = nil
        waveformEditor.clearSelection()
    }
}
