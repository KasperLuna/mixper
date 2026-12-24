import XCTest
@testable import FitnessPlaylistApp

final class SongCueSheetTests: XCTestCase {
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

    func testNormalizedClampsAndDropsInvalid() {
        let itemID = UUID()
        let negativePointID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let clampedRangeID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let farPointID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let outOfRangeRangeID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
        let emptyRangeID = UUID(uuidString: "00000000-0000-0000-0000-000000000005")!

        let sections = [
            makeSection(id: negativePointID, itemID: itemID, start: -5, end: nil),
            makeSection(id: farPointID, itemID: itemID, start: 120, end: nil),
            makeSection(id: clampedRangeID, itemID: itemID, start: -10, end: 130),
            makeSection(id: outOfRangeRangeID, itemID: itemID, start: 110, end: 130),
            makeSection(id: emptyRangeID, itemID: itemID, start: 50, end: 50)
        ]

        let normalized = SongCueSheet.normalized(sections, trackDuration: 100)

        XCTAssertEqual(
            normalized.map(\.id),
            [negativePointID, clampedRangeID, farPointID]
        )
        XCTAssertEqual(normalized[0].startSeconds, 0)
        XCTAssertNil(normalized[0].endSeconds)
        XCTAssertEqual(normalized[1].startSeconds, 0)
        XCTAssertEqual(normalized[1].endSeconds, 100)
        XCTAssertEqual(normalized[2].startSeconds, 100)
        XCTAssertNil(normalized[2].endSeconds)
    }

    func testNormalizedDropsEverythingForNonPositiveDuration() {
        let itemID = UUID()
        let section = makeSection(itemID: itemID, start: 0, end: 10)
        XCTAssertEqual(SongCueSheet.normalized([section], trackDuration: 0), [])
        XCTAssertEqual(SongCueSheet.normalized([section], trackDuration: -5), [])
    }

    func testInsertingRangeTrimsAndSplitsExistingRanges() throws {
        let itemID = UUID()
        let rangeA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let rangeB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
        let pointInsideID = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
        let pointOutsideID = UUID(uuidString: "00000000-0000-0000-0000-00000000000D")!
        let insertedID = UUID(uuidString: "00000000-0000-0000-0000-00000000000E")!

        let pointInside = makeSection(
            id: pointInsideID,
            itemID: itemID,
            start: 35,
            end: nil,
            tag: .steady,
            note: "point inside"
        )
        let pointOutside = makeSection(
            id: pointOutsideID,
            itemID: itemID,
            start: 15,
            end: nil,
            tag: .low,
            note: "point outside"
        )
        let existing = [
            makeSection(id: rangeA, itemID: itemID, start: 10, end: 30, tag: .build, note: "build"),
            makeSection(id: rangeB, itemID: itemID, start: 25, end: 60, tag: .drop, note: "drop"),
            pointInside,
            pointOutside
        ]
        let candidate = makeSection(
            id: insertedID,
            itemID: itemID,
            start: 20,
            end: 40,
            tag: .steady,
            note: "inserted"
        )

        let result = try SongCueSheet.inserting(candidate, into: existing, trackDuration: 100)

        let ranges = result
            .filter { $0.endSeconds != nil }
            .sorted { ($0.startSeconds, $0.id.uuidString) < ($1.startSeconds, $1.id.uuidString) }
        XCTAssertEqual(ranges.count, 3)
        for (lhs, rhs) in zip(ranges, ranges.dropFirst()) {
            XCTAssertLessThanOrEqual(
                lhs.endSeconds!,
                rhs.startSeconds,
                "inserted range overlaps \(lhs) and \(rhs)"
            )
        }

        let leftA = try XCTUnwrap(result.first { $0.id == rangeA })
        XCTAssertEqual(leftA.startSeconds, 10)
        XCTAssertEqual(leftA.endSeconds, 20)
        XCTAssertEqual(leftA.tag, .build)
        XCTAssertEqual(leftA.note, "build")

        XCTAssertNil(result.first { $0.id == rangeB }, "split right piece gets a fresh identity")
        let rightB = try XCTUnwrap(
            result.first { $0.startSeconds == 40 && $0.endSeconds == 60 }
        )
        XCTAssertNotEqual(rightB.id, rangeB)
        XCTAssertNotEqual(rightB.id, insertedID)
        XCTAssertEqual(rightB.playlistItemID, itemID)
        XCTAssertEqual(rightB.tag, .drop)
        XCTAssertEqual(rightB.note, "drop")

        let inserted = try XCTUnwrap(result.first { $0.id == insertedID })
        XCTAssertEqual(inserted.startSeconds, 20)
        XCTAssertEqual(inserted.endSeconds, 40)
        XCTAssertEqual(inserted.tag, .steady)
        XCTAssertEqual(inserted.note, "inserted")

        XCTAssertEqual(result.first { $0.id == pointInsideID }, pointInside)
        XCTAssertEqual(result.first { $0.id == pointOutsideID }, pointOutside)

        let expectedOrder = result.sorted {
            ($0.startSeconds, $0.id.uuidString) < ($1.startSeconds, $1.id.uuidString)
        }
        XCTAssertEqual(result.map(\.id), expectedOrder.map(\.id))
        XCTAssertEqual(result.count, 5)
    }

    func testInsertingPointNeverModifiesRanges() throws {
        let itemID = UUID()
        let rangeID = UUID()
        let pointID = UUID()
        let range = makeSection(id: rangeID, itemID: itemID, start: 10, end: 30, tag: .build, note: "range")
        let point = makeSection(id: pointID, itemID: itemID, start: 25, end: nil, tag: .low, note: "point")

        let result = try SongCueSheet.inserting(point, into: [range], trackDuration: 100)

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.first { $0.id == rangeID }, range)
        XCTAssertEqual(result.first { $0.id == pointID }, point)
        XCTAssertEqual(result.map(\.id), [rangeID, pointID])
    }

    func testInsertingInvalidRangeThrows() {
        let itemID = UUID()

        func assertInvalid(
            _ candidate: SongSection,
            trackDuration: Double = 100,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            XCTAssertThrowsError(
                try SongCueSheet.inserting(candidate, into: [], trackDuration: trackDuration),
                file: file,
                line: line
            ) { error in
                XCTAssertEqual(error as? SongCueError, .invalidRange, file: file, line: line)
            }
        }

        assertInvalid(makeSection(itemID: itemID, start: 50, end: 50))
        assertInvalid(makeSection(itemID: itemID, start: 60, end: 40))
        assertInvalid(makeSection(itemID: itemID, start: 110, end: 130))
        assertInvalid(makeSection(itemID: itemID, start: -20, end: -10))
        assertInvalid(makeSection(itemID: itemID, start: 100, end: nil), trackDuration: 0)
        assertInvalid(makeSection(itemID: itemID, start: 0, end: 10), trackDuration: 0)
        assertInvalid(makeSection(itemID: itemID, start: 0, end: 10), trackDuration: -5)
    }

    func testCueTagLabels() throws {
        XCTAssertEqual(
            CueTag.allCases.map(\.rawValue),
            ["none", "low", "steady", "build", "drop", "break"]
        )
        XCTAssertEqual(CueTag.none.label, "")
        XCTAssertEqual(CueTag.low.label, "Low")
        XCTAssertEqual(CueTag.steady.label, "Steady")
        XCTAssertEqual(CueTag.build.label, "Build")
        XCTAssertEqual(CueTag.drop.label, "Drop")
        XCTAssertEqual(CueTag.`break`.label, "Break")

        XCTAssertEqual(CueTag.none.menuTitle, "Note only")
        XCTAssertEqual(CueTag.low.menuTitle, "Low")
        XCTAssertEqual(CueTag.steady.menuTitle, "Steady")
        XCTAssertEqual(CueTag.build.menuTitle, "Build")
        XCTAssertEqual(CueTag.drop.menuTitle, "Drop")
        XCTAssertEqual(CueTag.`break`.menuTitle, "Break")

        let encoded = try JSONEncoder().encode(CueTag.allCases)
        let rawValues = try JSONDecoder().decode([String].self, from: encoded)
        XCTAssertEqual(rawValues, ["none", "low", "steady", "build", "drop", "break"])
        let decoded = try JSONDecoder().decode([CueTag].self, from: encoded)
        XCTAssertEqual(decoded, CueTag.allCases)
    }
}
