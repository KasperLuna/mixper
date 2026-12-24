import XCTest
@testable import FitnessPlaylistApp

final class AnnotationRulesTests: XCTestCase {
    private let p = UUID()
    private let e = UUID()
    private let t = UUID()

    // MARK: - Cues

    func testInsertingRangeCueSplitsExistingRangesAndPreservesPoints() throws {
        let a = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: 50, text: "a", tag: .low)
        let pnt = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 25, endSeconds: nil, text: "point", tag: nil)
        let inserted = try AnnotationRules.insertingCue(
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 20, endSeconds: 40, text: "b", tag: .build),
            into: [a, pnt], entryDuration: 100
        )
        XCTAssertEqual(inserted.filter { $0.endSeconds != nil }.map(\.startSeconds), [10, 20, 40])
        XCTAssertEqual(inserted.first?.id, a.id)
        XCTAssertTrue(inserted.contains { $0.id == pnt.id })
        let left = try XCTUnwrap(inserted.first { $0.id == a.id })
        XCTAssertEqual(left.endSeconds, 20)
        let right = try XCTUnwrap(inserted.first { $0.startSeconds == 40 })
        XCTAssertNotEqual(right.id, a.id)
        XCTAssertEqual(right.endSeconds, 50)
        XCTAssertEqual(right.text, "a")
        XCTAssertEqual(right.tag, .low)
    }

    func testInsertingPointCueLeavesRangesUntouched() throws {
        let range = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: 50, text: "a", tag: .low)
        let point = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 25, endSeconds: nil, text: "point", tag: .steady)
        let inserted = try AnnotationRules.insertingCue(
            point,
            into: [range], entryDuration: 100
        )
        XCTAssertEqual(inserted.count, 2)
        XCTAssertEqual(inserted.first { $0.id == range.id }, range)
        XCTAssertTrue(inserted.contains { $0.id == point.id && $0.endSeconds == nil })
    }

    func testInsertingCueTouchingExistingRangeDoesNotSplitIt() throws {
        let existing = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: 20, text: "a", tag: .low)
        let inserted = try AnnotationRules.insertingCue(
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 20, endSeconds: 30, text: "b", tag: .build),
            into: [existing], entryDuration: 100
        )
        XCTAssertEqual(inserted.count, 2)
        XCTAssertEqual(inserted.first { $0.id == existing.id }, existing)
    }

    func testInsertingInvalidRangeCueThrows() {
        let existing = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: 20, text: "a", tag: .low)
        XCTAssertThrowsError(try AnnotationRules.insertingCue(
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 30, endSeconds: 20, text: "bad", tag: nil),
            into: [existing], entryDuration: 100
        ))
    }

    func testNormalizedCuesClampDropInvalidAndSort() {
        let cues = [
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 80, endSeconds: 120, text: "clamped", tag: .drop),
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: -5, endSeconds: nil, text: "neg point", tag: nil),
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 30, endSeconds: 30, text: "empty", tag: nil),
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 40, endSeconds: 20, text: "reversed", tag: nil),
            PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: 20, text: "ok", tag: .low)
        ]
        let normalized = AnnotationRules.normalizedCues(cues, entryDuration: 100)
        XCTAssertEqual(normalized.map(\.text), ["neg point", "ok", "clamped"])
        XCTAssertEqual(normalized.first?.startSeconds, 0)
        XCTAssertEqual(normalized.last?.endSeconds, 100)
        XCTAssertTrue(normalized.allSatisfy { $0.startSeconds >= 0 && $0.startSeconds <= 100 })
    }

    func testNormalizedCuesDropsEverythingForNonPositiveDuration() {
        let cue = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: nil, text: "a", tag: nil)
        XCTAssertTrue(AnnotationRules.normalizedCues([cue], entryDuration: 0).isEmpty)
    }

    // MARK: - Segments

    func testInsertingSegmentSplitsOverlappingRange() throws {
        let a = TrackSegment(id: UUID(), trackID: t, startSeconds: 10, endSeconds: 50, name: "a", tag: .low)
        let inserted = try AnnotationRules.insertingSegment(
            TrackSegment(id: UUID(), trackID: t, startSeconds: 20, endSeconds: 40, name: "b", tag: .build),
            into: [a], trackDuration: 100
        )
        XCTAssertEqual(inserted.map(\.startSeconds), [10, 20, 40])
        XCTAssertEqual(inserted.first?.id, a.id)
        XCTAssertEqual(inserted.first?.endSeconds, 20)
        XCTAssertEqual(inserted.first?.name, "a")
        XCTAssertEqual(inserted.last?.endSeconds, 50)
        XCTAssertNotEqual(inserted.last?.id, a.id)
        XCTAssertEqual(inserted.last?.tag, .low)
    }

    func testNormalizedSegmentsClampDropInvalidAndSort() {
        let segments = [
            TrackSegment(id: UUID(), trackID: t, startSeconds: 60, endSeconds: 200, name: "clamped", tag: .other),
            TrackSegment(id: UUID(), trackID: t, startSeconds: 20, endSeconds: 20, name: "empty", tag: .other),
            TrackSegment(id: UUID(), trackID: t, startSeconds: 9, endSeconds: 30, name: "ok", tag: .build)
        ]
        let normalized = AnnotationRules.normalizedSegments(segments, trackDuration: 100)
        XCTAssertEqual(normalized.map(\.name), ["ok", "clamped"])
        XCTAssertEqual(normalized.first?.startSeconds, 9)
        XCTAssertEqual(normalized.last?.endSeconds, 100)
    }

    func testInsertingInvalidSegmentThrows() {
        XCTAssertThrowsError(try AnnotationRules.insertingSegment(
            TrackSegment(id: UUID(), trackID: t, startSeconds: 30, endSeconds: 10, name: "bad", tag: .low),
            into: [], trackDuration: 100
        ))
    }

    // MARK: - Edits

    func testHardCutsCannotOverlap() {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 10, endSeconds: 20, gainDB: 0)
        XCTAssertThrowsError(try AnnotationRules.insertingHardCut(
            PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 15, endSeconds: 25, gainDB: 0),
            into: [cut], entryDuration: 100
        ))
    }

    func testAdjacentHardCutsAreAllowed() throws {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 10, endSeconds: 20, gainDB: 0)
        let inserted = try AnnotationRules.insertingHardCut(
            PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 20, endSeconds: 30, gainDB: 0),
            into: [cut], entryDuration: 100
        )
        XCTAssertEqual(inserted.filter { $0.kind == .hardCut }.map(\.startSeconds), [10, 20])
    }

    func testNormalizedEditsDropsInvalidHardCutAndClampsLevelGain() {
        let edits = [
            PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 10, endSeconds: nil, gainDB: 0),
            PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 30, gainDB: 0),
            PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .level, startSeconds: 0, endSeconds: nil, gainDB: 99),
            PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: -5, endSeconds: 120, gainDB: 0)
        ]
        let normalized = AnnotationRules.normalizedEdits(edits, entryDuration: 100)
        XCTAssertEqual(normalized.count, 2)
        let hardCut = normalized.first { $0.kind == .hardCut }
        XCTAssertEqual(hardCut?.startSeconds, 0)
        XCTAssertEqual(hardCut?.endSeconds, 100)
        let level = normalized.first { $0.kind == .level }
        XCTAssertNil(level?.endSeconds)
        XCTAssertEqual(level?.startSeconds, 0)
        XCTAssertEqual(level?.gainDB, 12)
    }

    func testClampedLevelGainRoundsToHalfStepAndClamps() {
        XCTAssertEqual(AnnotationRules.clampedLevelGain(0), 0)
        XCTAssertEqual(AnnotationRules.clampedLevelGain(0.24), 0)
        XCTAssertEqual(AnnotationRules.clampedLevelGain(0.26), 0.5)
        XCTAssertEqual(AnnotationRules.clampedLevelGain(1.25), 1.5)
        XCTAssertEqual(AnnotationRules.clampedLevelGain(-1.24), -1)
        XCTAssertEqual(AnnotationRules.clampedLevelGain(-20), -12)
        XCTAssertEqual(AnnotationRules.clampedLevelGain(20), 12)
        XCTAssertEqual(AnnotationRules.clampedLevelGain(.nan), 0)
    }
}
