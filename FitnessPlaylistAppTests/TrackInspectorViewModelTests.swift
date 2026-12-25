import XCTest
import GRDB
@testable import FitnessPlaylistApp

@MainActor
final class TrackInspectorViewModelTests: XCTestCase {
    private final class FakePreviewEngine: PlaybackControlling {
        var onInterruption: ((Interruption) -> Void)?
        var currentPositionSeconds: Double = 0
        var currentItemIndex: Int = 0
        var programDurationSeconds: Double = 0
        var loaded: [[ResolvedItem]] = []
        var playCount = 0
        var pauseCount = 0
        var startAtCalls: [(Int, Double)] = []

        func load(program: [ResolvedItem], startAt index: Int) {
            loaded.append(program)
            currentItemIndex = index
            currentPositionSeconds = 0
        }
        func play() { playCount += 1 }
        func pause() { pauseCount += 1 }
        func duck(_ on: Bool) {}
        func jumpToItem(_ index: Int) { currentItemIndex = index }
        func restartCurrentItem() { currentPositionSeconds = 0 }
        func startAt(itemIndex: Int, positionSeconds: Double) {
            startAtCalls.append((itemIndex, positionSeconds))
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
        }
    }

    private var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let libraryRepository: LibraryRepository
        let playlistRepository: PlaylistRepository
        let root: URL
        let libraryRoot: URL
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistInspector-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            libraryRepository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlistRepository: PlaylistRepository(store: store),
            root: root,
            libraryRoot: libraryRoot
        )
    }

    private func sourceFixture(_ name: String, into environment: Environment) throws -> URL {
        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(
            at: fixturesDirectory.appendingPathComponent(name),
            to: destination
        )
        return destination
    }

    private func insertAnalysis(
        into store: LibraryStore,
        track: Track,
        bpmDetected: Double?,
        bpmEffective: Double? = nil,
        state: String = "measured_high",
        locked: Bool = false,
        analyzerVersion: String = "fixture-analysis-v1"
    ) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (
                    content_sha256, analyzer_version, bpm_tag, bpm_detected,
                    bpm_effective, bpm_state, bpm_locked, octave_ambiguous,
                    integrated_lufs, true_peak_dbtp, applied_gain_db,
                    peak_limited, loudness_shortfall_lu, analyzed_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    track.contentSHA256,
                    analyzerVersion,
                    track.bpmTag,
                    bpmDetected,
                    bpmEffective ?? bpmDetected,
                    state,
                    locked ? 1 : 0,
                    0,
                    -14.0,
                    -1.0,
                    0.0,
                    0,
                    0.0,
                    Int64(Date().timeIntervalSince1970)
                ]
            )
        }
    }

    private func insertPeaks(into store: LibraryStore, track: Track) throws {
        let data = WaveformPeaks.encode(
            minima: [Int16](repeating: -1000, count: 100),
            maxima: [Int16](repeating: 1000, count: 100)
        )
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO waveform_peaks (
                    content_sha256, resolved_peaks_per_second, channels,
                    encoding, data, generated_from_sha256
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_sha256, resolved_peaks_per_second) DO UPDATE SET
                    channels = excluded.channels,
                    encoding = excluded.encoding,
                    data = excluded.data,
                    generated_from_sha256 = excluded.generated_from_sha256
                """,
                arguments: [
                    track.contentSHA256,
                    WaveformPeaks.defaultPeaksPerSecond,
                    1,
                    WaveformPeaks.encoding,
                    data,
                    track.contentSHA256
                ]
            )
        }
    }

    private func duration(of track: Track) -> Double {
        Double(track.durationFrames) / track.sampleRate
    }

    private func makeInspector(
        environment: Environment,
        trackID: UUID,
        focus: TrackInspectorFocus = .info,
        openedFromPlaylist: Bool = false
    ) -> TrackInspectorViewModel {
        TrackInspectorViewModel(
            store: environment.store,
            repository: environment.libraryRepository,
            trackID: trackID,
            focus: focus,
            openedFromPlaylist: openedFromPlaylist
        )
    }

    private func makeLibrary(environment: Environment) -> LibraryViewModel {
        LibraryViewModel(
            store: environment.store,
            repository: environment.libraryRepository,
            playlistRepository: environment.playlistRepository,
            importer: environment.importer
        )
    }

    // MARK: - Tests

    func testMetadataEditPersistsAndDoesNotTouchSourceFile() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        let originalData = try Data(contentsOf: source)
        let originalAttributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let originalModified = try XCTUnwrap(originalAttributes[.modificationDate] as? Date)

        let vm = makeInspector(environment: env, trackID: track.id)
        var tracksChanged = 0
        vm.onTracksChanged = { tracksChanged += 1 }

        vm.saveMetadata(title: "Warehouse Anthem", artist: "DJ Test", genre: "House")

        XCTAssertEqual(tracksChanged, 1)
        XCTAssertEqual(vm.track?.title, "Warehouse Anthem")
        XCTAssertEqual(vm.track?.artist, "DJ Test")
        XCTAssertEqual(vm.track?.genre, "House")

        let saved = try XCTUnwrap(try env.libraryRepository.loadTrack(id: track.id))
        XCTAssertEqual(saved.title, "Warehouse Anthem")
        XCTAssertEqual(saved.artist, "DJ Test")
        XCTAssertEqual(saved.genre, "House")

        let reloaded = makeInspector(environment: env, trackID: track.id)
        XCTAssertEqual(reloaded.track?.title, "Warehouse Anthem")
        XCTAssertEqual(reloaded.track?.artist, "DJ Test")
        XCTAssertEqual(reloaded.track?.genre, "House")

        XCTAssertEqual(try Data(contentsOf: source), originalData)
        let updatedAttributes = try FileManager.default.attributesOfItem(atPath: source.path)
        XCTAssertEqual(
            updatedAttributes[.modificationDate] as? Date,
            originalModified,
            "editing metadata must not touch the source audio file"
        )
    }

    func testManualBPMCorrectionPersistsAcrossReload() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        try insertAnalysis(
            into: env.store,
            track: track,
            bpmDetected: 120,
            state: "measured_low"
        )

        let vm = makeInspector(environment: env, trackID: track.id)
        XCTAssertEqual(try XCTUnwrap(vm.effectiveBPM), 120, accuracy: 1e-9)
        XCTAssertEqual(vm.confidence, .low)
        XCTAssertTrue(vm.isLowConfidence)

        var tracksChanged = 0
        vm.onTracksChanged = { tracksChanged += 1 }
        vm.setManualBPM(126)

        XCTAssertEqual(tracksChanged, 1)
        XCTAssertEqual(try XCTUnwrap(vm.effectiveBPM), 126, accuracy: 1e-9)
        XCTAssertEqual(vm.analysis?.bpmEffective ?? 0, 126, accuracy: 1e-9)
        XCTAssertEqual(vm.analysis?.bpmDetected ?? 0, 120, accuracy: 1e-9)
        XCTAssertEqual(vm.analysis?.bpmLocked, true)
        XCTAssertFalse(vm.isLowConfidence)

        let reloaded = makeInspector(environment: env, trackID: track.id)
        XCTAssertEqual(try XCTUnwrap(reloaded.effectiveBPM), 126, accuracy: 1e-9)
        XCTAssertEqual(reloaded.analysis?.bpmLocked, true)
        XCTAssertEqual(reloaded.analysis?.bpmDetected ?? 0, 120, accuracy: 1e-9)

        let library = makeLibrary(environment: env)
        let libraryRow = try XCTUnwrap(library.rows.first { $0.id == track.id })
        XCTAssertEqual(try XCTUnwrap(libraryRow.effectiveBPM), 126, accuracy: 1e-9)
        XCTAssertEqual(libraryRow.analysis?.bpmLocked, true)

        library.updateBPM(trackID: track.id, bpm: 128)
        let afterInline = makeInspector(environment: env, trackID: track.id)
        XCTAssertEqual(try XCTUnwrap(afterInline.effectiveBPM), 128, accuracy: 1e-9)
        XCTAssertEqual(afterInline.analysis?.bpmLocked, true)
    }

    func testSegmentAddNormalizesSplitsOverlapAndPersists() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        let total = duration(of: track)
        let existing = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: total * 0.1,
            endSeconds: total * 0.6,
            name: "Build",
            tag: .build
        )
        try env.libraryRepository.saveSegments(trackID: track.id, segments: [existing])

        let vm = makeInspector(environment: env, trackID: track.id)
        var segmentUpdates: [(UUID, [TrackSegment])] = []
        var tracksChanged = 0
        vm.onSegmentsChanged = { segmentUpdates.append(($0, $1)) }
        vm.onTracksChanged = { tracksChanged += 1 }

        vm.addSegment(
            name: "Drop",
            tag: .drop,
            range: TimeRange(start: total * 0.3, end: total * 0.4)
        )

        let saved = try env.libraryRepository.loadSegments(trackID: track.id)
        XCTAssertEqual(saved.count, 3)
        XCTAssertEqual(saved[0].id, existing.id)
        XCTAssertEqual(saved[0].startSeconds, total * 0.1, accuracy: 1e-9)
        XCTAssertEqual(saved[0].endSeconds, total * 0.3, accuracy: 1e-9)
        XCTAssertEqual(saved[0].name, "Build")
        XCTAssertEqual(saved[1].startSeconds, total * 0.3, accuracy: 1e-9)
        XCTAssertEqual(saved[1].endSeconds, total * 0.4, accuracy: 1e-9)
        XCTAssertEqual(saved[1].name, "Drop")
        XCTAssertEqual(saved[1].tag, .drop)
        XCTAssertEqual(saved[2].startSeconds, total * 0.4, accuracy: 1e-9)
        XCTAssertEqual(saved[2].endSeconds, total * 0.6, accuracy: 1e-9)
        XCTAssertEqual(saved[2].name, "Build")
        XCTAssertEqual(saved[2].tag, .build)
        XCTAssertNotEqual(saved[2].id, existing.id)

        XCTAssertEqual(vm.segments, saved)
        XCTAssertEqual(segmentUpdates.count, 1)
        XCTAssertEqual(segmentUpdates.first?.0, track.id)
        XCTAssertEqual(segmentUpdates.first?.1, saved)
        XCTAssertEqual(tracksChanged, 1)

        let reloaded = makeInspector(environment: env, trackID: track.id)
        XCTAssertEqual(reloaded.segments, saved)

        vm.addSegment(
            name: "Outro",
            tag: .other,
            range: TimeRange(start: total * 0.9, end: total * 1.5)
        )
        let clamped = try env.libraryRepository.loadSegments(trackID: track.id)
        XCTAssertEqual(clamped.last?.name, "Outro")
        XCTAssertEqual(clamped.last?.endSeconds ?? 0, total, accuracy: 1e-9)
    }

    func testSegmentRenameRecolorDeleteUpdatesSharedTrack() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        let total = duration(of: track)
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: total * 0.1,
            endSeconds: total * 0.3,
            name: "Build",
            tag: .build
        )
        try env.libraryRepository.saveSegments(trackID: track.id, segments: [segment])

        let vm = makeInspector(environment: env, trackID: track.id)
        let library = makeLibrary(environment: env)
        var segmentUpdates: [(UUID, [TrackSegment])] = []
        var tracksChanged = 0
        vm.onSegmentsChanged = { segmentUpdates.append(($0, $1)) }
        vm.onTracksChanged = { tracksChanged += 1 }

        vm.renameSegment(segmentID: segment.id, name: "Peak Build")
        XCTAssertEqual(vm.segments.first?.name, "Peak Build")
        XCTAssertEqual(
            try env.libraryRepository.loadSegments(trackID: track.id).first?.name,
            "Peak Build"
        )
        XCTAssertEqual(library.segments(for: track.id).first?.name, "Peak Build")

        vm.recolorSegment(segmentID: segment.id, tag: .drop)
        XCTAssertEqual(vm.segments.first?.tag, .drop)
        XCTAssertEqual(
            try env.libraryRepository.loadSegments(trackID: track.id).first?.tag,
            .drop
        )
        XCTAssertEqual(library.segments(for: track.id).first?.tag, .drop)

        vm.deleteSegment(segmentID: segment.id)
        XCTAssertTrue(vm.segments.isEmpty)
        XCTAssertTrue(try env.libraryRepository.loadSegments(trackID: track.id).isEmpty)
        XCTAssertTrue(library.segments(for: track.id).isEmpty)

        XCTAssertEqual(segmentUpdates.count, 3)
        XCTAssertTrue(segmentUpdates.allSatisfy { $0.0 == track.id })
        XCTAssertEqual(segmentUpdates.map { $0.1.count }, [1, 1, 0])
        XCTAssertEqual(tracksChanged, 3)

        let reloaded = makeInspector(environment: env, trackID: track.id)
        XCTAssertTrue(reloaded.segments.isEmpty)
    }

    func testInspectorShowsSharedSegmentHintWhenOpenedFromPlaylist() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)

        let fromLibrary = makeInspector(environment: env, trackID: track.id, focus: .info)
        XCTAssertFalse(fromLibrary.openedFromPlaylist)
        XCTAssertFalse(fromLibrary.showsSharedSegmentHint)
        XCTAssertNil(fromLibrary.sharedSegmentHint)
        XCTAssertFalse(fromLibrary.focusOnSegments)
        XCTAssertEqual(fromLibrary.waveformEditor.interactionMode, .segmentOnly)

        let editSegments = makeInspector(environment: env, trackID: track.id, focus: .segments)
        XCTAssertTrue(editSegments.focusOnSegments)
        XCTAssertEqual(editSegments.waveformEditor.interactionMode, .segmentOnly)
        XCTAssertFalse(editSegments.showsSharedSegmentHint)

        let fromPlaylist = makeInspector(
            environment: env,
            trackID: track.id,
            focus: .segments,
            openedFromPlaylist: true
        )
        XCTAssertTrue(fromPlaylist.openedFromPlaylist)
        XCTAssertTrue(fromPlaylist.showsSharedSegmentHint)
        XCTAssertEqual(
            fromPlaylist.sharedSegmentHint,
            "Segments are shared by every Playlist that uses this Track."
        )
        XCTAssertTrue(fromPlaylist.focusOnSegments)
    }

    func testDeletingSelectedSegmentClearsWaveformSelection() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        let total = duration(of: track)
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: total * 0.2,
            endSeconds: total * 0.4,
            name: "Build",
            tag: .build
        )
        try env.libraryRepository.saveSegments(trackID: track.id, segments: [segment])

        let vm = makeInspector(environment: env, trackID: track.id)
        vm.selectSegment(id: segment.id)
        XCTAssertEqual(vm.selectedSegmentID, segment.id)
        XCTAssertEqual(
            vm.waveformEditor.selection,
            TimeRange(start: segment.startSeconds, end: segment.endSeconds)
        )

        vm.deleteSegment(segmentID: segment.id)

        XCTAssertTrue(vm.segments.isEmpty)
        XCTAssertNil(vm.selectedSegmentID)
        XCTAssertNil(vm.waveformEditor.selection)
        XCTAssertNil(vm.waveformEditor.selectionDragCompleted)
        XCTAssertNil(vm.waveformEditor.selectionPopover)
    }

    func testReloadWhenTrackNotFoundClearsSelection() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        let total = duration(of: track)
        let segment = TrackSegment(
            id: UUID(),
            trackID: track.id,
            startSeconds: total * 0.1,
            endSeconds: total * 0.3,
            name: "Drop",
            tag: .drop
        )
        try env.libraryRepository.saveSegments(trackID: track.id, segments: [segment])

        let vm = makeInspector(environment: env, trackID: track.id)
        vm.selectSegment(id: segment.id)
        XCTAssertNotNil(vm.waveformEditor.selection)

        try env.store.dbWriter.write { db in
            try db.execute(
                sql: "DELETE FROM track WHERE id = ?",
                arguments: [track.id.uuidString]
            )
        }
        vm.reload()

        XCTAssertNil(vm.track)
        XCTAssertNil(vm.selectedSegmentID)
        XCTAssertNil(vm.waveformEditor.selection)
        XCTAssertNil(vm.waveformEditor.selectionDragCompleted)
        XCTAssertNil(vm.waveformEditor.selectionPopover)
    }

    func testDragCompletionEventWaitsForPointerUp() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        try insertPeaks(into: env.store, track: track)

        let vm = makeInspector(environment: env, trackID: track.id)
        XCTAssertTrue(vm.waveformEditor.isWaveformReady)
        var longTrack = track
        longTrack.durationFrames = Int64(track.sampleRate * 100)
        vm.waveformEditor.track = longTrack

        vm.waveformEditor.pointerDown(atNormalizedX: 0.2)
        vm.waveformEditor.pointerMove(toNormalizedX: 0.6)
        XCTAssertNotNil(vm.waveformEditor.selection)
        XCTAssertNil(vm.waveformEditor.selectionDragCompleted)

        vm.waveformEditor.pointerUp(atNormalizedX: 0.6)
        let completed = try XCTUnwrap(vm.waveformEditor.selectionDragCompleted)
        XCTAssertEqual(completed.range, vm.waveformEditor.selection)
        XCTAssertNil(vm.waveformEditor.selectionPopover)
    }

    func testInspectorPreviewPlaybackMovesPlayheadAndRestartsAtEnd() throws {
        let env = try makeEnvironment()
        let source = try sourceFixture("tone.wav", into: env)
        let track = try env.importer.importFile(at: source, mode: .reference)
        try insertPeaks(into: env.store, track: track)
        let engine = FakePreviewEngine()
        let vm = TrackInspectorViewModel(
            store: env.store,
            repository: env.libraryRepository,
            trackID: track.id,
            playbackEngine: engine
        )

        XCTAssertEqual(engine.loaded.last?.count, 1)
        XCTAssertEqual(engine.loaded.last?.first?.trackID, track.id)
        XCTAssertTrue(vm.canPreviewPlayback)
        XCTAssertFalse(vm.isPlaying)

        vm.togglePreviewPlayback()
        XCTAssertTrue(vm.isPlaying)
        XCTAssertEqual(engine.playCount, 1)

        let duration = vm.durationSeconds
        let midpoint = duration * 0.5
        let quarter = duration * 0.25
        engine.currentPositionSeconds = midpoint
        vm.tickPreview()
        XCTAssertEqual(vm.waveformEditor.playheadSourceSeconds, midpoint, accuracy: 0.01)

        vm.waveformEditor.seek(toSourceTime: quarter)
        XCTAssertEqual(engine.startAtCalls.last?.0, 0)
        XCTAssertEqual(engine.startAtCalls.last?.1 ?? -1, quarter, accuracy: 0.01)
        XCTAssertTrue(vm.isPlaying)

        vm.stopPreview()
        XCTAssertFalse(vm.isPlaying)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)

        vm.togglePreviewPlayback()
        XCTAssertTrue(vm.isPlaying)
        engine.currentPositionSeconds = duration
        vm.tickPreview()
        XCTAssertFalse(vm.isPlaying)
        XCTAssertEqual(vm.waveformEditor.playheadSourceSeconds, duration, accuracy: 0.01)

        let startsBeforeRestart = engine.startAtCalls.count
        vm.togglePreviewPlayback()
        XCTAssertTrue(vm.isPlaying)
        XCTAssertEqual(engine.startAtCalls.count, startsBeforeRestart + 1)
        XCTAssertEqual(engine.startAtCalls.last?.1 ?? -1, 0, accuracy: 1e-9)
    }
}
