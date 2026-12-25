import XCTest
@testable import Mixper

final class PlaylistTimingTests: XCTestCase {
    private let p = UUID()
    private let e = UUID()

    func testTimeMappingSkipsCutsAndCueLabelsShowBothTimes() {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 40, gainDB: 0)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cut])
        XCTAssertEqual(m.effectiveDuration, 90)
        XCTAssertEqual(m.effectiveTime(forSourceTime: 50), 40)
        XCTAssertNil(m.effectiveTime(forSourceTime: 35))
        XCTAssertEqual(m.sourceTime(forEffectiveTime: 40), 50)
        XCTAssertEqual(m.nearestPlayableSourceTime(to: 35), 40)
        let shifted = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 50, endSeconds: nil, text: "go", tag: .drop)
        XCTAssertEqual(PlaylistTiming.cueLabel(shifted, mapping: m).editText, "0:50 → effective 0:40")
        XCTAssertEqual(PlaylistTiming.cueLabel(shifted, mapping: m).liveText, "0:40")
    }

    func testMappingMultipleCutsAndRoundTrip() {
        let cutA = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 10, endSeconds: 20, gainDB: 0)
        let cutB = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 50, endSeconds: 70, gainDB: 0)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cutA, cutB])
        XCTAssertEqual(m.audibleRanges, [0..<10, 20..<50, 70..<100])
        XCTAssertEqual(m.effectiveDuration, 70)
        XCTAssertEqual(PlaylistTiming.effectiveDuration(trackDuration: 100, edits: [cutA, cutB]), 70)
        XCTAssertEqual(m.effectiveTime(forSourceTime: 0), 0)
        XCTAssertEqual(m.effectiveTime(forSourceTime: 10), nil)
        XCTAssertEqual(m.effectiveTime(forSourceTime: 20), 10)
        XCTAssertEqual(m.effectiveTime(forSourceTime: 50), nil)
        XCTAssertEqual(m.effectiveTime(forSourceTime: 70), 40)
        XCTAssertEqual(m.effectiveTime(forSourceTime: 100), 70)
        XCTAssertEqual(m.sourceTime(forEffectiveTime: 0), 0)
        XCTAssertEqual(m.sourceTime(forEffectiveTime: 10), 20)
        XCTAssertEqual(m.sourceTime(forEffectiveTime: 30), 40)
        XCTAssertEqual(m.sourceTime(forEffectiveTime: 40), 70)
        XCTAssertEqual(m.sourceTime(forEffectiveTime: 70), 100)
        XCTAssertTrue(m.isInCut(10))
        XCTAssertTrue(m.isInCut(19.9))
        XCTAssertFalse(m.isInCut(20))
        XCTAssertFalse(m.isInCut(0))
    }

    func testNearestPlayableSourceTimeSnapsEdgesAndKeepsPlayableTimes() {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 40, gainDB: 0)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cut])
        XCTAssertEqual(m.nearestPlayableSourceTime(to: 35), 40)
        XCTAssertEqual(m.nearestPlayableSourceTime(to: 31), 30)
        XCTAssertEqual(m.nearestPlayableSourceTime(to: 39), 40)
        XCTAssertEqual(m.nearestPlayableSourceTime(to: 25), 25)
        XCTAssertEqual(m.nearestPlayableSourceTime(to: 60), 60)
    }

    func testMappingIgnoresLevelEdits() {
        let level = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .level, startSeconds: 10, endSeconds: 20, gainDB: 3)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [level])
        XCTAssertEqual(m.effectiveDuration, 100)
        XCTAssertEqual(m.audibleRanges, [0..<100])
    }

    func testJoinOverlapDefaultsAndModes() {
        XCTAssertEqual(PlaylistTiming.joinOverlap(join: .crossfade1s, outgoingEffectiveDuration: 20, incomingEffectiveDuration: 20), 1)
        XCTAssertEqual(PlaylistTiming.joinOverlap(join: .crossfade1s, outgoingEffectiveDuration: 0.5, incomingEffectiveDuration: 20), 0.5)
        let fadeOutIn = Join(mode: .fadeOutIn, outSeconds: 2, inSeconds: 3, beatSnap: false)
        XCTAssertEqual(PlaylistTiming.joinOverlap(join: fadeOutIn, outgoingEffectiveDuration: 20, incomingEffectiveDuration: 20), 0)
        let hardCut = Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        XCTAssertEqual(PlaylistTiming.joinOverlap(join: hardCut, outgoingEffectiveDuration: 20, incomingEffectiveDuration: 20), 0)
        let longer = Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        XCTAssertEqual(PlaylistTiming.joinOverlap(join: longer, outgoingEffectiveDuration: 20, incomingEffectiveDuration: 1.5), 1.5)
    }

    func testMainWallClockDurationSumsMainMinusOnlyMainToMainCrossfade() {
        let walkIn = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .walkIn, position: 0, titleOverride: nil, subtitle: "", brief: "", join: .crossfade1s)
        let mainA = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .main, position: 1, titleOverride: nil, subtitle: "", brief: "", join: .crossfade1s)
        let mainB = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .main, position: 2, titleOverride: nil, subtitle: "", brief: "", join: .crossfade1s)
        let mainC = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .main, position: 3, titleOverride: nil, subtitle: "", brief: "", join: .crossfade1s)
        let walkOut = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .walkOut, position: 4, titleOverride: nil, subtitle: "", brief: "", join: .crossfade1s)

        // Walk-in->Main and Main->walk-out overlaps are excluded from class time.
        let durations: [UUID: Double] = [
            walkIn.id: 30,
            mainA.id: 60,
            mainB.id: 40,
            mainC.id: 20,
            walkOut.id: 25
        ]
        // mainA->mainB crossfade 1s; mainB->mainC hard cut 0s; sum = 120 - 1 = 119.
        var entries = [walkIn, mainA, mainB, mainC, walkOut]
        entries[2].join = Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        let total = PlaylistTiming.mainWallClockDuration(entries: entries, effectiveDurations: durations)
        XCTAssertEqual(total, 119, accuracy: 1e-9)
    }

    func testMainWallClockDurationUsesOrderByPositionAndDefaultsToZeroWithoutMains() {
        let mainB = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .main, position: 2, titleOverride: nil, subtitle: "", brief: "", join: .crossfade1s)
        let mainA = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .main, position: 1, titleOverride: nil, subtitle: "", brief: "", join: Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false))
        XCTAssertEqual(
            PlaylistTiming.mainWallClockDuration(
                entries: [mainB, mainA],
                effectiveDurations: [mainA.id: 10, mainB.id: 10]
            ),
            18,
            accuracy: 1e-9
        )
        let walkIn = PlaylistEntry(id: UUID(), playlistID: p, trackID: UUID(), role: .walkIn, position: 0, titleOverride: nil, subtitle: "", brief: "", join: .crossfade1s)
        XCTAssertEqual(
            PlaylistTiming.mainWallClockDuration(entries: [walkIn], effectiveDurations: [walkIn.id: 30]),
            0
        )
    }

    func testCueLabelRangeShiftedAfterCut() {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 40, gainDB: 0)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cut])

        let shiftedRange = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 50, endSeconds: 70, text: "a", tag: nil)
        let label = PlaylistTiming.cueLabel(shiftedRange, mapping: m)
        XCTAssertFalse(label.isInCut)
        XCTAssertEqual(label.sourceText, "0:50–1:10")
        XCTAssertEqual(label.effectiveText, "0:40–1:00")
        XCTAssertEqual(label.editText, "0:50–1:10 → effective 0:40–1:00")
        XCTAssertEqual(label.liveText, "0:40–1:00")
    }

    func testCueLabelRangeSpanningCutShowsEffectiveSpan() {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 40, gainDB: 0)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cut])
        let cue = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 20, endSeconds: 50, text: "span", tag: .build)
        let label = PlaylistTiming.cueLabel(cue, mapping: m)
        XCTAssertFalse(label.isInCut)
        XCTAssertEqual(label.sourceText, "0:20–0:50")
        XCTAssertEqual(label.effectiveText, "0:20–0:40")
        XCTAssertEqual(label.editText, "0:20–0:50 → effective 0:20–0:40")
        XCTAssertEqual(label.liveText, "0:20–0:40")
    }

    func testCueLabelFullyInCutShowsInCut() {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 40, gainDB: 0)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cut])

        let point = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 35, endSeconds: nil, text: "p", tag: nil)
        let pointLabel = PlaylistTiming.cueLabel(point, mapping: m)
        XCTAssertTrue(pointLabel.isInCut)
        XCTAssertNil(pointLabel.effectiveText)
        XCTAssertEqual(pointLabel.sourceText, "0:35")
        XCTAssertEqual(pointLabel.editText, "0:35 · Inside a Hard Cut")
        XCTAssertEqual(pointLabel.liveText, "Inside a Hard Cut")

        let range = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 32, endSeconds: 38, text: "r", tag: nil)
        let rangeLabel = PlaylistTiming.cueLabel(range, mapping: m)
        XCTAssertTrue(rangeLabel.isInCut)
        XCTAssertNil(rangeLabel.effectiveText)
        XCTAssertEqual(rangeLabel.sourceText, "0:32–0:38")
        XCTAssertEqual(rangeLabel.editText, "0:32–0:38 · Inside a Hard Cut")
        XCTAssertEqual(rangeLabel.liveText, "Inside a Hard Cut")
    }

    func testCueLabelUnaffectedPointHasSourceOnlyEditText() {
        let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 40, gainDB: 0)
        let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cut])
        let cue = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: nil, text: "a", tag: nil)
        let label = PlaylistTiming.cueLabel(cue, mapping: m)
        XCTAssertFalse(label.isInCut)
        XCTAssertEqual(label.sourceText, "0:10")
        XCTAssertEqual(label.effectiveText, "0:10")
        XCTAssertEqual(label.editText, "0:10")
        XCTAssertEqual(label.liveText, "0:10")
    }


    func testMainWallClockDurationUsesChunkBoundariesAndResolvedJoin() {
        let mainA = PlaylistEntry(
            id: UUID(),
            playlistID: p,
            trackID: UUID(),
            role: .main,
            position: 0,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        )
        let mainB = PlaylistEntry(
            id: UUID(),
            playlistID: p,
            trackID: UUID(),
            role: .main,
            position: 1,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        let total = PlaylistTiming.mainWallClockDuration(
            entries: [mainA, mainB],
            effectiveDurations: [mainA.id: 4, mainB.id: 4],
            chunkBoundaries: [
                mainA.id: PlaylistChunkBoundaries(firstChunkDuration: 3.5, lastChunkDuration: 0.5),
                mainB.id: PlaylistChunkBoundaries(firstChunkDuration: 4, lastChunkDuration: 4)
            ]
        )
        XCTAssertEqual(total, 7.5, accuracy: 1e-9)

        let beatSnapped = PlaylistTiming.resolvedJoin(
            Join(mode: .crossfade, outSeconds: 4, inSeconds: 4, beatSnap: true),
            beats: [
                Beat(timeSeconds: 0, isDownbeat: true),
                Beat(timeSeconds: 0.46875, isDownbeat: false)
            ]
        )
        XCTAssertEqual(beatSnapped.outSeconds, 4.21875, accuracy: 1e-9)
        XCTAssertEqual(
            PlaylistTiming.resolvedJoin(
                Join(mode: .crossfade, outSeconds: 4, inSeconds: 4, beatSnap: true),
                beats: []
            ).outSeconds,
            4,
            accuracy: 1e-9
        )
    }
}
