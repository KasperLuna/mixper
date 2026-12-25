import XCTest
@testable import FitnessPlaylistApp

@MainActor
final class WaveformEditorViewModelTests: XCTestCase {
    private let playlistID = UUID()
    private let entryID = UUID()

    private func makeTrack(duration: Double, id: UUID = UUID()) -> Track {
        Track(
            id: id,
            contentSHA256: "sha-\(id.uuidString)",
            title: "Track",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((duration * 44_100).rounded()),
            sampleRate: 44_100,
            channelCount: 2,
            storageMode: .reference(URL(fileURLWithPath: "/tmp/track.wav")),
            sourcePath: URL(fileURLWithPath: "/tmp/track.wav"),
            status: .present,
            missingSince: nil,
            importedAt: Date(timeIntervalSince1970: 0),
            bpmTag: nil
        )
    }

    private func makePeaks(bucketCount: Int = 40) -> WaveformPeaks {
        let minima = [Int16](repeating: -10_000, count: bucketCount)
        let maxima = [Int16](repeating: 10_000, count: bucketCount)
        return WaveformPeaks(
            contentSHA256: "peaks",
            resolvedPeaksPerSecond: 20,
            channels: 1,
            encoding: WaveformPeaks.encoding,
            data: WaveformPeaks.encode(minima: minima, maxima: maxima),
            generatedFromSHA256: "peaks"
        )
    }

    private func makeCue(
        start: Double,
        end: Double? = nil,
        text: String = "cue",
        tag: AnnotationTag? = .drop
    ) -> PlaylistCue {
        PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: start,
            endSeconds: end,
            text: text,
            tag: tag
        )
    }

    private func makeEdit(
        kind: PlaylistEditKind,
        start: Double,
        end: Double?,
        gainDB: Double = 0
    ) -> PlaylistEdit {
        PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            kind: kind,
            startSeconds: start,
            endSeconds: end,
            gainDB: gainDB
        )
    }

    private func makeViewModel(
        duration: Double = 100,
        peaks: WaveformPeaks? = nil,
        includePeaks: Bool = true,
        segments: [TrackSegment] = [],
        cues: [PlaylistCue] = [],
        edits: [PlaylistEdit] = []
    ) -> WaveformEditorViewModel {
        WaveformEditorViewModel(
            track: makeTrack(duration: duration),
            peaks: includePeaks ? (peaks ?? makePeaks()) : peaks,
            segments: segments,
            cues: cues,
            edits: edits
        )
    }

    func testClickMovesPlayheadAndSmallDragDoesNotSelect() {
        let vm = makeViewModel()

        vm.pointerDown(atNormalizedX: 0.25)
        XCTAssertEqual(vm.playheadSourceSeconds, 25, accuracy: 1e-9)
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)

        vm.pointerMove(toNormalizedX: 0.265)
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)

        vm.pointerUp(atNormalizedX: 0.265)
        XCTAssertEqual(vm.playheadSourceSeconds, 26.5, accuracy: 1e-9)
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)

        vm.pointerDown(atNormalizedX: 0.5)
        vm.pointerUp(atNormalizedX: 0.5)
        XCTAssertEqual(vm.playheadSourceSeconds, 50, accuracy: 1e-9)
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)
    }

    func testDragSetsSelectedSourceRangeAnchoredToGeometry() throws {
        let vm = makeViewModel()

        vm.pointerDown(atNormalizedX: 0.2)
        vm.pointerMove(toNormalizedX: 0.6)
        XCTAssertEqual(vm.selection, TimeRange(start: 20, end: 60))
        XCTAssertNil(vm.selectionPopover)

        vm.pointerUp(atNormalizedX: 0.6)
        XCTAssertEqual(vm.selection, TimeRange(start: 20, end: 60))
        let forward = try XCTUnwrap(vm.selectionPopover)
        XCTAssertEqual(forward.range, TimeRange(start: 20, end: 60))
        XCTAssertEqual(
            forward.anchorNormalizedX,
            vm.geometry.normalizedX(forSourceTime: 40),
            accuracy: 1e-9
        )
        XCTAssertEqual(
            vm.selection,
            vm.geometry.selection(from: 0.2, to: 0.6)
        )

        vm.pointerDown(atNormalizedX: 0.7)
        vm.pointerMove(toNormalizedX: 0.3)
        vm.pointerUp(atNormalizedX: 0.3)
        XCTAssertEqual(vm.selection, TimeRange(start: 30, end: 70))
        let reverse = try XCTUnwrap(vm.selectionPopover)
        XCTAssertEqual(reverse.range, TimeRange(start: 30, end: 70))
        XCTAssertEqual(reverse.anchorNormalizedX, 0.5, accuracy: 1e-9)
        XCTAssertEqual(vm.selection, vm.geometry.selection(from: 0.7, to: 0.3))

        vm.clearSelection()
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)
    }

    func testCutSpanZebraAndMarkersClassifiedDimmed() {
        let cut = makeEdit(kind: .hardCut, start: 30, end: 40)
        let level = makeEdit(kind: .level, start: 50, end: 60, gainDB: 3)
        let pointInCut = makeCue(start: 35, text: "inside cut")
        let pointOutside = makeCue(start: 45, text: "outside cut")
        let rangeInCut = makeCue(start: 32, end: 38, text: "range inside cut")
        let rangeCrossing = makeCue(start: 35, end: 50, text: "range crossing cut")

        let vm = makeViewModel(
            cues: [pointInCut, pointOutside, rangeInCut, rangeCrossing],
            edits: [cut, level]
        )
        let overlay = vm.overlays

        XCTAssertEqual(overlay.cutSpans.count, 1)
        XCTAssertEqual(overlay.cutSpans.first?.range, TimeRange(start: 30, end: 40))
        XCTAssertEqual(overlay.cutSpans.first?.id, cut.id)
        XCTAssertEqual(overlay.levelSpans.count, 1)
        XCTAssertEqual(overlay.levelSpans.first?.range, TimeRange(start: 50, end: 60))
        XCTAssertEqual(overlay.levelSpans.first?.gainDB, 3)
        XCTAssertEqual(overlay.levelSpans.first?.id, level.id)
        XCTAssertEqual(vm.sourceDuration, 100, accuracy: 1e-9)
        XCTAssertEqual(vm.geometry.normalizedX(forSourceTime: 35), 0.35, accuracy: 1e-9)

        let markers = Dictionary(uniqueKeysWithValues: overlay.cues.map { ($0.id, $0) })
        XCTAssertEqual(markers[pointInCut.id]?.isDimmed, true)
        XCTAssertEqual(markers[pointOutside.id]?.isDimmed, false)
        XCTAssertEqual(markers[rangeInCut.id]?.isDimmed, true)
        XCTAssertEqual(markers[rangeCrossing.id]?.isDimmed, false)
    }

    func testSegmentOnlyModeDoesNotEmitPlaylistPopover() {
        let vm = makeViewModel()
        vm.interactionMode = .segmentOnly

        vm.pointerDown(atNormalizedX: 0.1)
        vm.pointerMove(toNormalizedX: 0.5)
        XCTAssertEqual(vm.selection, TimeRange(start: 10, end: 50))
        XCTAssertNil(vm.selectionPopover)

        vm.pointerUp(atNormalizedX: 0.5)
        XCTAssertEqual(vm.selection, TimeRange(start: 10, end: 50))
        XCTAssertNil(vm.selectionPopover)
    }

    func testScrubIntoCutSnapsToNearestPlayableEdge() {
        let cut = makeEdit(kind: .hardCut, start: 30, end: 40)
        let vm = makeViewModel(edits: [cut])

        XCTAssertEqual(vm.sourceTimeForScrub(atNormalizedX: 0.2), 20, accuracy: 1e-9)
        XCTAssertEqual(vm.sourceTimeForScrub(atNormalizedX: 0.31), 30, accuracy: 1e-9)
        XCTAssertEqual(vm.sourceTimeForScrub(atNormalizedX: 0.35), 40, accuracy: 1e-9)
        XCTAssertEqual(vm.sourceTimeForScrub(sourceTime: 35), 40, accuracy: 1e-9)
        XCTAssertEqual(vm.sourceTimeForScrub(sourceTime: 60), 60, accuracy: 1e-9)

        vm.pointerDown(atNormalizedX: 0.35)
        XCTAssertEqual(vm.playheadSourceSeconds, 40, accuracy: 1e-9)
        vm.pointerUp(atNormalizedX: 0.35)
        XCTAssertEqual(vm.playheadSourceSeconds, 40, accuracy: 1e-9)
        XCTAssertNil(vm.selection)
    }

    func testEffectiveProgressUsesEffectiveTimeAcrossCuts() {
        let cut = makeEdit(kind: .hardCut, start: 30, end: 40)
        let vm = makeViewModel(edits: [cut])

        vm.playheadSourceSeconds = 0
        XCTAssertEqual(vm.effectiveProgress, 0, accuracy: 1e-9)
        vm.playheadSourceSeconds = 20
        XCTAssertEqual(vm.effectiveProgress, 20.0 / 90.0, accuracy: 1e-9)
        vm.playheadSourceSeconds = 40
        XCTAssertEqual(vm.effectiveProgress, 30.0 / 90.0, accuracy: 1e-9)
        vm.playheadSourceSeconds = 35
        XCTAssertEqual(vm.effectiveProgress, 30.0 / 90.0, accuracy: 1e-9)
        vm.playheadSourceSeconds = 100
        XCTAssertEqual(vm.effectiveProgress, 1, accuracy: 1e-9)

        let plain = makeViewModel()
        plain.playheadSourceSeconds = 50
        XCTAssertEqual(plain.effectiveProgress, 0.5, accuracy: 1e-9)
    }

    func testWaveformReadinessRequiresUsablePeaks() {
        let noPeaks = makeViewModel(includePeaks: false)
        XCTAssertFalse(noPeaks.isWaveformReady)
        XCTAssertFalse(noPeaks.canAnnotate)

        let emptyData = WaveformPeaks(
            contentSHA256: "empty",
            resolvedPeaksPerSecond: 20,
            channels: 1,
            encoding: WaveformPeaks.encoding,
            data: Data(),
            generatedFromSHA256: "empty"
        )
        let emptyPeaks = makeViewModel(peaks: emptyData)
        XCTAssertFalse(emptyPeaks.isWaveformReady)
        XCTAssertFalse(emptyPeaks.canAnnotate)

        let zeroResolution = WaveformPeaks(
            contentSHA256: "zero",
            resolvedPeaksPerSecond: 0,
            channels: 1,
            encoding: WaveformPeaks.encoding,
            data: makePeaks().data,
            generatedFromSHA256: "zero"
        )
        let zeroPeaks = makeViewModel(peaks: zeroResolution)
        XCTAssertFalse(zeroPeaks.isWaveformReady)
        XCTAssertFalse(zeroPeaks.canAnnotate)

        let ready = makeViewModel()
        XCTAssertTrue(ready.isWaveformReady)
        XCTAssertTrue(ready.canAnnotate)

        let readOnly = makeViewModel()
        readOnly.isReadOnly = true
        XCTAssertTrue(readOnly.isWaveformReady)
        XCTAssertFalse(readOnly.canAnnotate)
    }

    func testSelectSegmentAtSetsSelectionAndReturnsSegment() {
        let segment = TrackSegment(
            id: UUID(),
            trackID: UUID(),
            startSeconds: 20,
            endSeconds: 40,
            name: "Build",
            tag: .build
        )
        let vm = makeViewModel(segments: [segment])

        let selected = vm.selectSegment(at: 0.3)
        XCTAssertEqual(selected?.id, segment.id)
        XCTAssertEqual(vm.selection, TimeRange(start: 20, end: 40))
        XCTAssertNil(vm.selectionPopover)

        XCTAssertNil(vm.selectSegment(at: 0.8))
    }

    func testReadOnlyIgnoresPointerInteractions() {
        let vm = makeViewModel()
        vm.isReadOnly = true
        vm.playheadSourceSeconds = 12

        vm.pointerDown(atNormalizedX: 0.2)
        vm.pointerMove(toNormalizedX: 0.6)
        vm.pointerUp(atNormalizedX: 0.6)

        XCTAssertEqual(vm.playheadSourceSeconds, 12, accuracy: 1e-9)
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)
    }

    func testScrubOnlyModeDragMovesPlayheadWithoutRangeSelection() {
        let vm = makeViewModel()
        vm.allowsRangeSelection = false

        vm.pointerDown(atNormalizedX: 0.2)
        vm.pointerMove(toNormalizedX: 0.6)
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)
        XCTAssertEqual(vm.playheadSourceSeconds, 60, accuracy: 1e-9)

        vm.pointerUp(atNormalizedX: 0.6)
        XCTAssertNil(vm.selection)
        XCTAssertNil(vm.selectionPopover)
        XCTAssertNil(vm.selectionDragCompleted)
        XCTAssertEqual(vm.playheadSourceSeconds, 60, accuracy: 1e-9)
    }

    func testSelectionManipulationMovesAndResizesWithoutMovingPlayhead() throws {
        let vm = makeViewModel()
        vm.selectSourceRange(TimeRange(start: 20, end: 30))
        vm.playheadSourceSeconds = 7

        XCTAssertTrue(vm.beginSelectionManipulation(atNormalizedX: 0.25, edgeToleranceNormalizedX: 0.02))
        XCTAssertTrue(vm.isManipulatingSelection)
        vm.updateSelectionManipulation(toNormalizedX: 0.35)
        XCTAssertEqual(vm.selection, TimeRange(start: 30, end: 40))
        XCTAssertEqual(vm.playheadSourceSeconds, 7, accuracy: 1e-9)
        let moved = try XCTUnwrap(vm.endSelectionManipulation())
        XCTAssertEqual(moved, TimeRange(start: 30, end: 40))
        XCTAssertFalse(vm.isManipulatingSelection)

        // Start edge drag goes from 30 to 35 while end stays 40.
        XCTAssertTrue(vm.beginSelectionManipulation(atNormalizedX: 0.30, edgeToleranceNormalizedX: 0.02))
        vm.updateSelectionManipulation(toNormalizedX: 0.35)
        XCTAssertEqual(vm.selection, TimeRange(start: 35, end: 40))
        _ = vm.endSelectionManipulation()

        // End edge drag beyond track clamps to duration.
        XCTAssertTrue(vm.beginSelectionManipulation(atNormalizedX: 0.40, edgeToleranceNormalizedX: 0.02))
        vm.updateSelectionManipulation(toNormalizedX: 1.5)
        XCTAssertEqual(vm.selection, TimeRange(start: 35, end: 100))
        _ = vm.endSelectionManipulation()
        XCTAssertEqual(vm.playheadSourceSeconds, 7, accuracy: 1e-9)
    }

    func testPointSelectionMovesAndOutsideClickDoesNotManipulate() throws {
        let vm = makeViewModel()
        vm.selectSourceRange(TimeRange(start: 40, end: 40))
        XCTAssertFalse(vm.beginSelectionManipulation(atNormalizedX: 0.8, edgeToleranceNormalizedX: 0.02))
        XCTAssertFalse(vm.isManipulatingSelection)

        XCTAssertTrue(vm.beginSelectionManipulation(atNormalizedX: 0.4, edgeToleranceNormalizedX: 0.02))
        vm.updateSelectionManipulation(toNormalizedX: 0.55)
        XCTAssertEqual(vm.selection?.start ?? -1, 55, accuracy: 1e-9)
        XCTAssertEqual(vm.selection?.end ?? -1, 55, accuracy: 1e-9)
        let moved = try XCTUnwrap(vm.endSelectionManipulation())
        XCTAssertEqual(moved.start, 55, accuracy: 1e-9)
        XCTAssertEqual(moved.end, 55, accuracy: 1e-9)

        // A no-op click keeps/returns nil and never reports a change.
        vm.selectSourceRange(TimeRange(start: 20, end: 30))
        XCTAssertTrue(vm.beginSelectionManipulation(atNormalizedX: 0.25, edgeToleranceNormalizedX: 0.02))
        XCTAssertNil(vm.endSelectionManipulation())
        XCTAssertEqual(vm.selection, TimeRange(start: 20, end: 30))
    }

    func testHoverCursorModesMatchManipulationHitAreas() {
        let vm = makeViewModel()
        vm.selectSourceRange(TimeRange(start: 20, end: 30))
        XCTAssertEqual(
            vm.hoverSelectionManipulationMode(atNormalizedX: 0.25, edgeToleranceNormalizedX: 0.02),
            .move
        )
        XCTAssertEqual(
            vm.hoverSelectionManipulationMode(atNormalizedX: 0.20, edgeToleranceNormalizedX: 0.02),
            .resizeStart
        )
        XCTAssertEqual(
            vm.hoverSelectionManipulationMode(atNormalizedX: 0.30, edgeToleranceNormalizedX: 0.02),
            .resizeEnd
        )
        XCTAssertNil(
            vm.hoverSelectionManipulationMode(atNormalizedX: 0.80, edgeToleranceNormalizedX: 0.02)
        )
        // Point ranges only show the move cursor on the point itself.
        vm.selectSourceRange(TimeRange(start: 40, end: 40))
        XCTAssertEqual(
            vm.hoverSelectionManipulationMode(atNormalizedX: 0.40, edgeToleranceNormalizedX: 0.02),
            .move
        )
        XCTAssertNil(
            vm.hoverSelectionManipulationMode(atNormalizedX: 0.45, edgeToleranceNormalizedX: 0.02)
        )
        vm.selectSourceRange(TimeRange(start: 20, end: 30))
        XCTAssertTrue(vm.beginSelectionManipulation(atNormalizedX: 0.20, edgeToleranceNormalizedX: 0.02))
        XCTAssertEqual(vm.activeSelectionManipulationMode, .resizeStart)
        vm.isReadOnly = true
        XCTAssertNil(
            vm.hoverSelectionManipulationMode(atNormalizedX: 0.25, edgeToleranceNormalizedX: 0.02)
        )
    }
}
