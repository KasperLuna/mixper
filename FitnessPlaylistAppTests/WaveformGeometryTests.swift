import XCTest
import CoreGraphics
@testable import FitnessPlaylistApp

final class WaveformGeometryTests: XCTestCase {
    private let playlistID = UUID()
    private let entryID = UUID()
    private let trackID = UUID()

    func testSourceTimeMappingClampsAndNormalizes() {
        let geometry = WaveformGeometry(duration: 100)
        XCTAssertEqual(geometry.sourceTime(atNormalizedX: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(geometry.sourceTime(atNormalizedX: 0.25), 25, accuracy: 1e-9)
        XCTAssertEqual(geometry.sourceTime(atNormalizedX: 1), 100, accuracy: 1e-9)
        XCTAssertEqual(geometry.sourceTime(atNormalizedX: -0.5), 0, accuracy: 1e-9)
        XCTAssertEqual(geometry.sourceTime(atNormalizedX: 1.5), 100, accuracy: 1e-9)

        XCTAssertEqual(geometry.normalizedX(forSourceTime: 0), 0, accuracy: 1e-9)
        XCTAssertEqual(geometry.normalizedX(forSourceTime: 25), 0.25, accuracy: 1e-9)
        XCTAssertEqual(geometry.normalizedX(forSourceTime: 100), 1, accuracy: 1e-9)
        XCTAssertEqual(geometry.normalizedX(forSourceTime: -10), 0, accuracy: 1e-9)
        XCTAssertEqual(geometry.normalizedX(forSourceTime: 250), 1, accuracy: 1e-9)

        let empty = WaveformGeometry(duration: 0)
        XCTAssertEqual(empty.sourceTime(atNormalizedX: 0.5), 0, accuracy: 1e-9)
        XCTAssertEqual(empty.normalizedX(forSourceTime: 10), 0, accuracy: 1e-9)
    }

    func testSelectionOrdersEndpointsAndClampsToDuration() {
        let geometry = WaveformGeometry(duration: 100)
        XCTAssertEqual(geometry.selection(from: 0.2, to: 0.6), TimeRange(start: 20, end: 60))
        XCTAssertEqual(geometry.selection(from: 0.8, to: 0.1), TimeRange(start: 10, end: 80))
        XCTAssertEqual(geometry.selection(from: -1, to: 2), TimeRange(start: 0, end: 100))
        XCTAssertEqual(TimeRange(start: 10, end: 20).duration, 10, accuracy: 1e-9)
    }

    func testHitTestPrefersCuePointThenRangeThenSegment() {
        let geometry = WaveformGeometry(duration: 100)
        let segment = TrackSegment(
            id: UUID(),
            trackID: trackID,
            startSeconds: 0,
            endSeconds: 100,
            name: "Whole",
            tag: .steady
        )
        let rangeCue = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: 10,
            endSeconds: 60,
            text: "Build range",
            tag: .build
        )
        let pointCue = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: 30,
            endSeconds: nil,
            text: "Drop now",
            tag: .drop
        )
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            kind: .hardCut,
            startSeconds: 70,
            endSeconds: 90,
            gainDB: 0
        )

        let atPoint = geometry.hitTest(
            point: CGPoint(x: 0.30, y: 0.5),
            segments: [segment],
            cues: [rangeCue, pointCue],
            edits: [cut]
        )
        XCTAssertEqual(atPoint, .cuePoint(pointCue.id))

        let nearPoint = geometry.hitTest(
            point: CGPoint(x: 0.31, y: 0.5),
            segments: [segment],
            cues: [rangeCue, pointCue],
            edits: [cut]
        )
        XCTAssertEqual(nearPoint, .cuePoint(pointCue.id))

        let atRange = geometry.hitTest(
            point: CGPoint(x: 0.15, y: 0.5),
            segments: [segment],
            cues: [rangeCue, pointCue],
            edits: [cut]
        )
        XCTAssertEqual(atRange, .cueRange(rangeCue.id))

        let atEdit = geometry.hitTest(
            point: CGPoint(x: 0.80, y: 0.5),
            segments: [segment],
            cues: [rangeCue, pointCue],
            edits: [cut]
        )
        XCTAssertEqual(atEdit, .edit(cut.id))

        let atSegment = geometry.hitTest(
            point: CGPoint(x: 0.80, y: 0.5),
            segments: [segment],
            cues: [rangeCue, pointCue],
            edits: []
        )
        XCTAssertEqual(atSegment, .segment(segment.id))

        XCTAssertNil(
            geometry.hitTest(
                point: CGPoint(x: 0.80, y: 0.5),
                segments: [],
                cues: [],
                edits: []
            )
        )
    }

    func testOverlayClassifiesCutsLevelsSegmentsAndDimmedCues() {
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            kind: .hardCut,
            startSeconds: 30,
            endSeconds: 40,
            gainDB: 0
        )
        let level = PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            kind: .level,
            startSeconds: 50,
            endSeconds: 60,
            gainDB: 3
        )
        let segment = TrackSegment(
            id: UUID(),
            trackID: trackID,
            startSeconds: 0,
            endSeconds: 25,
            name: "Warm up",
            tag: .low
        )
        let pointInCut = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: 35,
            endSeconds: nil,
            text: "inside",
            tag: .drop
        )
        let pointOutside = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: 45,
            endSeconds: nil,
            text: "outside",
            tag: .drop
        )
        let rangeInCut = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: 32,
            endSeconds: 38,
            text: "range in",
            tag: .build
        )
        let rangeCrossing = PlaylistCue(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            startSeconds: 35,
            endSeconds: 50,
            text: "range cross",
            tag: .build
        )

        let overlay = WaveformGeometry.overlay(
            duration: 100,
            segments: [segment],
            cues: [pointInCut, pointOutside, rangeInCut, rangeCrossing],
            edits: [cut, level]
        )

        XCTAssertEqual(overlay.cutSpans.map(\.range), [TimeRange(start: 30, end: 40)])
        XCTAssertEqual(overlay.cutSpans.first?.id, cut.id)
        XCTAssertEqual(overlay.levelSpans.map(\.range), [TimeRange(start: 50, end: 60)])
        XCTAssertEqual(overlay.levelSpans.first?.gainDB, 3)
        XCTAssertEqual(overlay.levelSpans.map(\.id), [level.id])
        XCTAssertEqual(
            overlay.segments,
            [WaveformOverlay.SegmentBand(
                id: segment.id,
                range: TimeRange(start: 0, end: 25),
                name: "Warm up",
                tag: .low
            )]
        )

        let markers = Dictionary(uniqueKeysWithValues: overlay.cues.map { ($0.id, $0) })
        XCTAssertEqual(markers[pointInCut.id]?.isDimmed, true)
        XCTAssertEqual(markers[pointOutside.id]?.isDimmed, false)
        XCTAssertEqual(markers[rangeInCut.id]?.isDimmed, true)
        XCTAssertEqual(markers[rangeCrossing.id]?.isDimmed, false)
        XCTAssertEqual(markers[pointInCut.id]?.isRange, false)
        XCTAssertEqual(markers[rangeCrossing.id]?.isRange, true)
        XCTAssertEqual(markers[pointInCut.id]?.tag, .drop)
        XCTAssertEqual(markers[pointInCut.id]?.text, "inside")
    }
}
