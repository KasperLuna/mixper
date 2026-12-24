import XCTest
@testable import FitnessPlaylistApp

final class LiveTraversalTests: XCTestCase {
    private let rate = 100.0

    private func makeTrack(
        id: UUID = UUID(),
        title: String = "Track",
        artist: String = "Artist",
        sampleRate: Double? = nil
    ) -> Track {
        let url = URL(fileURLWithPath: "/tmp/\(id.uuidString).wav")
        return Track(
            id: id,
            contentSHA256: id.uuidString,
            title: title,
            artist: artist,
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: 100_000,
            sampleRate: sampleRate ?? rate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: .present,
            missingSince: nil,
            importedAt: Date(timeIntervalSinceReferenceDate: 0),
            bpmTag: nil
        )
    }

    private func makeItem(
        sourceItemID: UUID = UUID(),
        trackID: UUID?,
        isSilence: Bool = false,
        durationSeconds: Double,
        inFrame: Int64 = 0,
        outFrame: Int64 = 0,
        segmentID: UUID? = nil
    ) -> ResolvedItem {
        ResolvedItem(
            sourceItemID: sourceItemID,
            trackID: trackID,
            url: nil,
            isSilence: isSilence,
            durationSeconds: durationSeconds,
            inFrame: inFrame,
            outFrame: outFrame,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            transitionOutSeconds: 0,
            gainDB: 0,
            segmentID: segmentID
        )
    }

    private func makeSection(
        id: UUID = UUID(),
        itemID: UUID,
        start: Double,
        end: Double? = nil,
        tag: CueTag = .none,
        note: String = ""
    ) -> SongSection {
        SongSection(
            id: id,
            playlistItemID: itemID,
            startSeconds: start,
            endSeconds: end,
            tag: tag,
            note: note
        )
    }

    func testMakeMapsTopLevelBlockChildAndSilence() {
        let topID = UUID()
        let childID = UUID()
        let blockID = UUID()
        let finalID = UUID()

        let topTrackID = UUID()
        let childTrackID = UUID()
        let finalTrackID = UUID()
        let tracks: [UUID: Track] = [
            topTrackID: makeTrack(id: topTrackID, title: "Top Track", artist: "Top Artist"),
            childTrackID: makeTrack(id: childTrackID, title: "Child Track", artist: "Child Artist"),
            finalTrackID: makeTrack(id: finalTrackID, title: "Final Track", artist: "Final Artist")
        ]

        let program = [
            makeItem(
                sourceItemID: topID,
                trackID: topTrackID,
                durationSeconds: 10,
                inFrame: 100,
                outFrame: 1100
            ),
            makeItem(
                sourceItemID: childID,
                trackID: childTrackID,
                durationSeconds: 5,
                inFrame: 200,
                outFrame: 700,
                segmentID: blockID
            ),
            makeItem(
                sourceItemID: blockID,
                trackID: nil,
                isSilence: true,
                durationSeconds: 3,
                segmentID: blockID
            ),
            makeItem(
                sourceItemID: finalID,
                trackID: finalTrackID,
                durationSeconds: 4,
                inFrame: 300,
                outFrame: 700
            )
        ]

        let details: [UUID: SongDetail] = [
            topID: SongDetail(
                playlistItemID: topID,
                titleOverride: "Custom Title",
                subtitle: "Custom Subtitle",
                brief: "Custom Brief"
            )
        ]
        let sections: [UUID: [SongSection]] = [
            topID: [makeSection(itemID: topID, start: 2, end: 4, tag: .steady)]
        ]

        let traversal = LiveTraversal.make(
            program: program,
            tracks: tracks,
            details: details,
            sections: sections,
            segmentNames: [blockID: "Block A"]
        )

        XCTAssertEqual(traversal.entries.map(\.resolvedIndex), [0, 1, 2, 3])
        XCTAssertEqual(traversal.entries.map(\.sourceItemID), [topID, childID, blockID, finalID])
        XCTAssertEqual(traversal.entries.map(\.segmentID), [nil, blockID, blockID, nil])
        XCTAssertEqual(traversal.entries.map(\.segmentName), [nil, "Block A", "Block A", nil])

        XCTAssertEqual(traversal.entries[0].title, "Custom Title")
        XCTAssertEqual(traversal.entries[0].subtitle, "Custom Subtitle")
        XCTAssertEqual(traversal.entries[0].brief, "Custom Brief")
        XCTAssertEqual(traversal.entries[0].cues.count, 1)

        XCTAssertEqual(traversal.entries[1].title, "Child Track")
        XCTAssertEqual(traversal.entries[1].subtitle, "Child Artist")
        XCTAssertEqual(traversal.entries[1].brief, "")

        XCTAssertTrue(traversal.entries[2].isSilence)
        XCTAssertEqual(traversal.entries[2].title, "Silence")
        XCTAssertEqual(traversal.entries[2].subtitle, "Block A")
        XCTAssertEqual(traversal.entries[2].brief, "")
        XCTAssertEqual(traversal.entries[2].cues, [])

        XCTAssertEqual(traversal.entries[0].audibleStartSeconds, 1)
        XCTAssertEqual(traversal.entries[0].audibleEndSeconds, 11)
        XCTAssertEqual(traversal.entries[1].audibleStartSeconds, 2)
        XCTAssertEqual(traversal.entries[1].audibleEndSeconds, 7)
        XCTAssertEqual(traversal.entries[2].audibleStartSeconds, 0)
        XCTAssertEqual(traversal.entries[2].audibleEndSeconds, 3)

        XCTAssertEqual(traversal.nextPlayableEntry(after: 0)?.resolvedIndex, 1)
        XCTAssertEqual(traversal.nextPlayableEntry(after: 1)?.resolvedIndex, 3)
        XCTAssertEqual(traversal.nextPlayableEntry(after: 2)?.resolvedIndex, 3)
        XCTAssertNil(traversal.nextPlayableEntry(after: 3))
    }

    func testTitleFallsBackToTrackTitleThenTrackThenUntitled() {
        let overrideID = UUID()
        let emptyOverrideID = UUID()
        let missingTrackID = UUID()
        let blankTitleID = UUID()

        let overrideTrackID = UUID()
        let emptyOverrideTrackID = UUID()
        let blankTitleTrackID = UUID()

        let tracks: [UUID: Track] = [
            overrideTrackID: makeTrack(id: overrideTrackID, title: "Library Title", artist: "Library Artist"),
            emptyOverrideTrackID: makeTrack(id: emptyOverrideTrackID, title: "Fallback Title", artist: "Fallback Artist"),
            blankTitleTrackID: makeTrack(id: blankTitleTrackID, title: "", artist: "Blank Artist")
        ]

        let program = [
            makeItem(sourceItemID: overrideID, trackID: overrideTrackID, durationSeconds: 1),
            makeItem(sourceItemID: emptyOverrideID, trackID: emptyOverrideTrackID, durationSeconds: 1),
            makeItem(sourceItemID: missingTrackID, trackID: UUID(), durationSeconds: 1),
            makeItem(sourceItemID: blankTitleID, trackID: blankTitleTrackID, durationSeconds: 1)
        ]

        let details: [UUID: SongDetail] = [
            overrideID: SongDetail(
                playlistItemID: overrideID,
                titleOverride: "Override Title",
                subtitle: "Override Subtitle",
                brief: ""
            ),
            emptyOverrideID: SongDetail(
                playlistItemID: emptyOverrideID,
                titleOverride: "",
                subtitle: "",
                brief: "Brief"
            )
        ]

        let traversal = LiveTraversal.make(
            program: program,
            tracks: tracks,
            details: details,
            sections: [:],
            segmentNames: [:]
        )

        XCTAssertEqual(traversal.entries[0].title, "Override Title")
        XCTAssertEqual(traversal.entries[0].subtitle, "Override Subtitle")

        XCTAssertEqual(traversal.entries[1].title, "Fallback Title")
        XCTAssertEqual(traversal.entries[1].subtitle, "Fallback Artist")
        XCTAssertEqual(traversal.entries[1].brief, "Brief")

        XCTAssertEqual(traversal.entries[2].title, "Track")
        XCTAssertEqual(traversal.entries[2].subtitle, "")

        XCTAssertEqual(traversal.entries[3].title, "Untitled")
        XCTAssertEqual(traversal.entries[3].subtitle, "Blank Artist")
    }

    func testActiveCueRuleRangePointInsideAndExpired() {
        let itemID = UUID()
        let trackID = UUID()
        let range1 = UUID()
        let point = UUID()
        let range2 = UUID()

        let sections = [
            makeSection(id: point, itemID: itemID, start: 20, tag: .drop, note: "Point"),
            makeSection(id: range2, itemID: itemID, start: 40, end: 60, tag: .build, note: "Range 2"),
            makeSection(id: range1, itemID: itemID, start: 10, end: 30, tag: .low, note: "Range 1")
        ]

        let traversal = LiveTraversal.make(
            program: [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 100, inFrame: 0, outFrame: 10_000)],
            tracks: [trackID: makeTrack(id: trackID)],
            details: [:],
            sections: [itemID: sections],
            segmentNames: [:]
        )

        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 15)?.id, range1)
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 25)?.id, point)
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 35)?.id, point)
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 45)?.id, range2)
        XCTAssertNil(traversal.activeCue(entryIndex: 0, sourceSeconds: 70))
    }

    func testActiveCuePointStaysActiveAfterRangeEndUntilNextCue() {
        let itemID = UUID()
        let trackID = UUID()
        let range = UUID()
        let point = UUID()
        let next = UUID()

        let sections = [
            makeSection(id: range, itemID: itemID, start: 10, end: 30, tag: .low, note: "Range"),
            makeSection(id: point, itemID: itemID, start: 20, tag: .drop, note: "Point"),
            makeSection(id: next, itemID: itemID, start: 40, end: 60, tag: .build, note: "Next")
        ]

        let traversal = LiveTraversal.make(
            program: [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 100, inFrame: 0, outFrame: 10_000)],
            tracks: [trackID: makeTrack(id: trackID)],
            details: [:],
            sections: [itemID: sections],
            segmentNames: [:]
        )

        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 35)?.id, point)
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 39.9)?.id, point)
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 40)?.id, next)
    }

    func testActiveCueOutsideAudibleCutNeverActive() {
        let itemID = UUID()
        let trackID = UUID()
        let earlyPoint = UUID()
        let preCutPoint = UUID()
        let atEndPoint = UUID()
        let preCutRange = UUID()
        let afterCutRange = UUID()
        let overlappingRange = UUID()

        let sections = [
            makeSection(id: earlyPoint, itemID: itemID, start: 5, tag: .low, note: "early point"),
            makeSection(id: preCutPoint, itemID: itemID, start: 9.9, tag: .steady, note: "pre cut point"),
            makeSection(id: atEndPoint, itemID: itemID, start: 60, tag: .drop, note: "at end point"),
            makeSection(id: preCutRange, itemID: itemID, start: 0, end: 8, tag: .build, note: "pre cut range"),
            makeSection(id: afterCutRange, itemID: itemID, start: 60, end: 80, tag: .break, note: "after cut range"),
            makeSection(id: overlappingRange, itemID: itemID, start: 0, end: 20, tag: .steady, note: "overlaps cut")
        ]

        let traversal = LiveTraversal.make(
            program: [makeItem(
                sourceItemID: itemID,
                trackID: trackID,
                durationSeconds: 50,
                inFrame: 1000,
                outFrame: 6000
            )],
            tracks: [trackID: makeTrack(id: trackID, sampleRate: 100)],
            details: [:],
            sections: [itemID: sections],
            segmentNames: [:]
        )

        XCTAssertEqual(traversal.entries[0].audibleStartSeconds, 10)
        XCTAssertEqual(traversal.entries[0].audibleEndSeconds, 60)

        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 15)?.id, overlappingRange)
        XCTAssertNil(traversal.activeCue(entryIndex: 0, sourceSeconds: 55))
        XCTAssertNil(traversal.activeCue(entryIndex: 0, sourceSeconds: 60))
        XCTAssertNil(traversal.activeCue(entryIndex: 0, sourceSeconds: 65))
    }

    func testActiveCueSameStartTieBreaksByIdOrder() {
        let itemID = UUID()
        let trackID = UUID()
        let lowPointID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
        let highRangeID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
        let lowRangeID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!
        let highPointID = UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!

        let sections = [
            makeSection(id: highRangeID, itemID: itemID, start: 20, end: 25, tag: .build, note: "high range"),
            makeSection(id: lowPointID, itemID: itemID, start: 20, tag: .drop, note: "low point"),
            makeSection(id: lowRangeID, itemID: itemID, start: 30, end: 35, tag: .low, note: "low range"),
            makeSection(id: highPointID, itemID: itemID, start: 30, tag: .steady, note: "high point")
        ]

        let traversal = LiveTraversal.make(
            program: [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 100, inFrame: 0, outFrame: 10_000)],
            tracks: [trackID: makeTrack(id: trackID)],
            details: [:],
            sections: [itemID: sections],
            segmentNames: [:]
        )

        let cues = traversal.entries[0].cues
        XCTAssertEqual(cues.map(\.id), [lowPointID, highRangeID, lowRangeID, highPointID])
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 22)?.id, highRangeID)
        XCTAssertNil(traversal.activeCue(entryIndex: 0, sourceSeconds: 27))
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 32)?.id, highPointID)
        XCTAssertEqual(traversal.activeCue(entryIndex: 0, sourceSeconds: 36)?.id, highPointID)
    }

    func testAudibleEndFallbackUsesStartPlusDuration() {
        let itemID = UUID()
        let trackID = UUID()
        let traversal = LiveTraversal.make(
            program: [makeItem(
                sourceItemID: itemID,
                trackID: trackID,
                durationSeconds: 2,
                inFrame: 48_000,
                outFrame: 48_000
            )],
            tracks: [trackID: makeTrack(id: trackID, sampleRate: 48_000)],
            details: [:],
            sections: [:],
            segmentNames: [:]
        )

        XCTAssertEqual(traversal.entries[0].audibleStartSeconds, 1)
        XCTAssertEqual(traversal.entries[0].audibleEndSeconds, 3)
    }

    func testNextCueSkipsUnplayableAndPastCues() {
        let itemID = UUID()
        let trackID = UUID()
        let cue5 = UUID()
        let cue12 = UUID()
        let cue20 = UUID()
        let cue70 = UUID()

        let sections = [
            makeSection(id: cue70, itemID: itemID, start: 70, tag: .drop, note: "70"),
            makeSection(id: cue12, itemID: itemID, start: 12, tag: .steady, note: "12"),
            makeSection(id: cue5, itemID: itemID, start: 5, tag: .low, note: "5"),
            makeSection(id: cue20, itemID: itemID, start: 20, tag: .build, note: "20")
        ]

        let traversal = LiveTraversal.make(
            program: [makeItem(
                sourceItemID: itemID,
                trackID: trackID,
                durationSeconds: 50,
                inFrame: 1000,
                outFrame: 6000
            )],
            tracks: [trackID: makeTrack(id: trackID, sampleRate: 100)],
            details: [:],
            sections: [itemID: sections],
            segmentNames: [:]
        )

        let entry = traversal.entries[0]
        XCTAssertEqual(entry.audibleStartSeconds, 10)
        XCTAssertEqual(entry.audibleEndSeconds, 60)

        XCTAssertEqual(traversal.nextCue(entryIndex: 0, sourceSeconds: 15)?.id, cue20)
        XCTAssertEqual(traversal.nextCue(entryIndex: 0, sourceSeconds: 10)?.id, cue12)
        XCTAssertEqual(traversal.nextCue(entryIndex: 0, sourceSeconds: 12)?.id, cue20)
        XCTAssertNil(traversal.nextCue(entryIndex: 0, sourceSeconds: 55))
    }

    func testSourceSecondsOffsetFromCut() {
        let itemID = UUID()
        let trackID = UUID()
        let traversal = LiveTraversal.make(
            program: [makeItem(
                sourceItemID: itemID,
                trackID: trackID,
                durationSeconds: 2,
                inFrame: 48_000,
                outFrame: 144_000
            )],
            tracks: [trackID: makeTrack(id: trackID, sampleRate: 48_000)],
            details: [:],
            sections: [:],
            segmentNames: [:]
        )

        XCTAssertEqual(traversal.sourceSeconds(entryIndex: 0, localPositionSeconds: 0.5), 1.5)
        XCTAssertEqual(LiveTraversal.empty.sourceSeconds(entryIndex: 0, localPositionSeconds: 5), 0)
        XCTAssertEqual(traversal.sourceSeconds(entryIndex: 5, localPositionSeconds: 0.5), 0)
    }

    func testEmptyProgramAndSilenceCues() {
        let empty = LiveTraversal.make(
            program: [],
            tracks: [:],
            details: [:],
            sections: [:],
            segmentNames: [:]
        )
        XCTAssertEqual(empty, .empty)
        XCTAssertNil(empty.entry(at: 0))
        XCTAssertNil(empty.nextPlayableEntry(after: 0))

        let segmentID = UUID()
        let silence = LiveTraversal.make(
            program: [makeItem(
                sourceItemID: segmentID,
                trackID: nil,
                isSilence: true,
                durationSeconds: 4,
                segmentID: segmentID
            )],
            tracks: [:],
            details: [:],
            sections: [segmentID: [makeSection(itemID: segmentID, start: 1, end: 2, tag: .drop, note: "ignored")]],
            segmentNames: [:]
        )
        XCTAssertEqual(silence.entries.count, 1)
        XCTAssertTrue(silence.entries[0].isSilence)
        XCTAssertEqual(silence.entries[0].cues, [])
        XCTAssertNil(silence.activeCue(entryIndex: 0, sourceSeconds: 1.5))
        XCTAssertNil(silence.nextCue(entryIndex: 0, sourceSeconds: 0))
        XCTAssertNil(silence.activeCue(entryIndex: 5, sourceSeconds: 1))
        XCTAssertNil(silence.nextCue(entryIndex: 5, sourceSeconds: 1))
    }

    func testCueEligibilityMatchesTask8CutRule() {
        let itemID = UUID()
        let trackID = UUID()
        let overlapStartID = UUID()
        let endsAtStartID = UUID()
        let pointBeforeID = UUID()
        let pointAtStartID = UUID()
        let overlapEndID = UUID()
        let startsAtEndID = UUID()
        let pointAtEndID = UUID()
        let sections = [
            makeSection(id: overlapStartID, itemID: itemID, start: 5, end: 15),
            makeSection(id: endsAtStartID, itemID: itemID, start: 5, end: 10),
            makeSection(id: pointBeforeID, itemID: itemID, start: 5),
            makeSection(id: pointAtStartID, itemID: itemID, start: 10),
            makeSection(id: overlapEndID, itemID: itemID, start: 45, end: 55),
            makeSection(id: startsAtEndID, itemID: itemID, start: 50, end: 60),
            makeSection(id: pointAtEndID, itemID: itemID, start: 50)
        ]
        let traversal = LiveTraversal.make(
            program: [makeItem(
                sourceItemID: itemID,
                trackID: trackID,
                durationSeconds: 50,
                inFrame: 1000,
                outFrame: 5000
            )],
            tracks: [trackID: makeTrack(id: trackID, sampleRate: 100)],
            details: [:],
            sections: [itemID: sections],
            segmentNames: [:]
        )
        let entry = traversal.entries[0]
        XCTAssertEqual(entry.audibleStartSeconds, 10)
        XCTAssertEqual(entry.audibleEndSeconds, 50)
        let byID = Dictionary(uniqueKeysWithValues: entry.cues.map { ($0.id, $0) })

        XCTAssertTrue(byID[overlapStartID]?.isEligible(for: entry) == true,
                      "a range starting before the cut but overlapping is eligible")
        XCTAssertFalse(byID[endsAtStartID]?.isEligible(for: entry) == true,
                       "a range ending exactly at the cut start does not overlap")
        XCTAssertFalse(byID[pointBeforeID]?.isEligible(for: entry) == true,
                       "a point before the cut start is outside")
        XCTAssertTrue(byID[pointAtStartID]?.isEligible(for: entry) == true,
                      "a point at the cut start is inside")
        XCTAssertTrue(byID[overlapEndID]?.isEligible(for: entry) == true,
                      "a range starting inside and ending past the cut is eligible")
        XCTAssertFalse(byID[startsAtEndID]?.isEligible(for: entry) == true,
                       "a range starting at the cut end is outside")
        XCTAssertFalse(byID[pointAtEndID]?.isEligible(for: entry) == true,
                       "a point at the cut end is outside")
    }

    func testNextCueTextIncludesTagAndNoteLabelWhenBothExist() {
        func cue(tag: CueTag, note: String) -> LiveCue {
            let trimmed = note.split(separator: "\n").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.first(where: { !$0.isEmpty })
            let tagLabel = tag.label
            return LiveCue(
                id: UUID(),
                startSeconds: 0,
                endSeconds: nil,
                tag: tag,
                note: note,
                label: trimmed ?? (tagLabel.isEmpty ? "Cue" : tagLabel)
            )
        }

        XCTAssertEqual(
            liveNextCueText(cue: cue(tag: .build, note: "Chorus"), remaining: "0:20"),
            "Build in 0:20 — Chorus"
        )
        XCTAssertEqual(
            liveNextCueText(cue: cue(tag: .build, note: ""), remaining: "0:20"),
            "Build in 0:20"
        )
        XCTAssertEqual(
            liveNextCueText(cue: cue(tag: .none, note: "Chorus"), remaining: "0:20"),
            "Chorus in 0:20"
        )
        XCTAssertEqual(
            liveNextCueText(cue: cue(tag: .none, note: ""), remaining: "0:20"),
            "Cue in 0:20"
        )
    }

    func testCueLabelPrecedenceAndSorting() {
        let itemID = UUID()
        let trackID = UUID()
        let earlyID = UUID()
        let lateID = UUID()
        let pointNoteID = UUID()
        let pointTagID = UUID()
        let pointNoneID = UUID()

        let sections = [
            makeSection(id: lateID, itemID: itemID, start: 30, tag: .build, note: "  \n  Late line  \nSecond line"),
            makeSection(id: pointNoneID, itemID: itemID, start: 25, tag: .none, note: ""),
            makeSection(id: earlyID, itemID: itemID, start: 5, tag: .low, note: "First\nSecond"),
            makeSection(id: pointTagID, itemID: itemID, start: 15, tag: .steady, note: "   "),
            makeSection(id: pointNoteID, itemID: itemID, start: 10, tag: .drop, note: "\n  Chorus\nVerse")
        ]

        let traversal = LiveTraversal.make(
            program: [makeItem(sourceItemID: itemID, trackID: trackID, durationSeconds: 40, inFrame: 0, outFrame: 4000)],
            tracks: [trackID: makeTrack(id: trackID)],
            details: [:],
            sections: [itemID: sections],
            segmentNames: [:]
        )

        let cues = traversal.entries[0].cues
        XCTAssertEqual(cues.map(\.id), [earlyID, pointNoteID, pointTagID, pointNoneID, lateID])
        XCTAssertEqual(cues.map(\.label), ["First", "Chorus", "Steady", "Cue", "Late line"])
    }
}
