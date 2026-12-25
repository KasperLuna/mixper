import XCTest
@testable import Mixper

final class ImportFeedbackTests: XCTestCase {
    private func failure(_ name: String, _ reason: String) -> (url: URL, reason: String) {
        (URL(fileURLWithPath: "/tmp/\(name)"), reason)
    }

    func testEmptySummaryReportsNoNewAudioFiles() {
        let summary = ImportSummary()

        XCTAssertFalse(summary.hasNewTracks)
        XCTAssertEqual(summary.resultLines, ["No new audio files found."])
        XCTAssertEqual(summary.feedbackTitle, "Import finished")
        XCTAssertEqual(summary.feedbackLines, ["No new audio files found."])
        XCTAssertTrue(summary.failureLines.isEmpty)
    }

    func testCombinedSuccessCounts() {
        let summary = ImportSummary(
            importedTrackIDs: [UUID(), UUID()],
            revivedTrackIDs: [UUID()],
            duplicateTrackIDs: [UUID(), UUID(), UUID()]
        )

        XCTAssertTrue(summary.hasNewTracks)
        XCTAssertEqual(
            summary.resultLines,
            [
                "Added 2 Tracks.",
                "Restored 1 deleted Track.",
                "Skipped 3 duplicate files."
            ]
        )
        XCTAssertEqual(summary.feedbackTitle, "Import finished")
        XCTAssertEqual(summary.feedbackLines, summary.resultLines)
    }

    func testSingularCounts() {
        let summary = ImportSummary(
            importedTrackIDs: [UUID()],
            revivedTrackIDs: [UUID()],
            duplicateTrackIDs: [UUID()]
        )

        XCTAssertEqual(
            summary.resultLines,
            [
                "Added 1 Track.",
                "Restored 1 deleted Track.",
                "Skipped 1 duplicate file."
            ]
        )
    }

    func testDuplicateOnlySummaryIsNotNewTracks() {
        let summary = ImportSummary(duplicateTrackIDs: [UUID(), UUID()])

        XCTAssertFalse(summary.hasNewTracks)
        XCTAssertEqual(summary.resultLines, ["Skipped 2 duplicate files."])
        XCTAssertEqual(summary.feedbackTitle, "Import finished")
        XCTAssertEqual(summary.feedbackLines, ["Skipped 2 duplicate files."])
    }

    func testFailuresCombinedWithSuccessKeepFailureLinesUnchanged() {
        let summary = ImportSummary(
            importedTrackIDs: [UUID()],
            undecodable: [failure("clip.wav", "not a supported audio file")]
        )

        XCTAssertEqual(summary.failureLines, ["clip.wav: not a supported audio file"])
        XCTAssertEqual(summary.resultLines, ["Added 1 Track."])
        XCTAssertEqual(summary.feedbackTitle, "Import finished with issues")
        XCTAssertEqual(
            summary.feedbackLines,
            [
                "Added 1 Track.",
                "Could not import clip.wav: not a supported audio file"
            ]
        )
    }

    func testFailuresOnlySummaryStillReportsOutcome() {
        let summary = ImportSummary(
            undecodable: [failure("clip.wav", "not a supported audio file")]
        )

        XCTAssertFalse(summary.hasNewTracks)
        XCTAssertEqual(
            summary.feedbackLines,
            [
                "No new audio files found.",
                "Could not import clip.wav: not a supported audio file"
            ]
        )
    }
}
