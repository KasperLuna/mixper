import XCTest
@testable import Mixper

final class TrackInspectorDraftTests: XCTestCase {
    private func makeTrack(
        title: String = "Warmup",
        artist: String = "Coach",
        genre: String? = "House",
        comment: String = "Steady opener",
        playCount: Int = 7
    ) -> Track {
        var track = Track(
            id: UUID(),
            contentSHA256: "abc",
            title: title,
            artist: artist,
            album: nil,
            year: nil,
            genre: genre,
            durationFrames: 44_100,
            sampleRate: 44_100,
            channelCount: 2,
            storageMode: .reference(URL(fileURLWithPath: "/tmp/warmup.wav")),
            sourcePath: URL(fileURLWithPath: "/tmp/warmup.wav"),
            status: .present,
            missingSince: nil,
            importedAt: Date(timeIntervalSince1970: 0),
            bpmTag: nil
        )
        track.comment = comment
        track.playCount = playCount
        return track
    }

    private func makeAnalysis(
        bpmTag: Double? = nil,
        bpmDetected: Double? = 120,
        bpmEffective: Double? = nil,
        bpmState: BPMState = .measured(confidence: .high),
        bpmLocked: Bool = false,
        octaveAmbiguous: Bool = false
    ) -> AudioAnalysis {
        AudioAnalysis(
            contentSHA256: "abc",
            analyzerVersion: "test",
            bpmTag: bpmTag,
            bpmDetected: bpmDetected,
            bpmEffective: bpmEffective,
            bpmState: bpmState,
            bpmLocked: bpmLocked,
            octaveAmbiguous: octaveAmbiguous,
            integratedLUFS: -14,
            truePeakDBTP: -1,
            appliedGainDB: 0,
            peakLimited: false,
            loudnessShortfallLU: 0
        )
    }

    func testInitFromNilTrackAndAnalysis() {
        let draft = TrackInspectorDraft(track: nil, analysis: nil)
        XCTAssertEqual(draft.title, "")
        XCTAssertEqual(draft.artist, "")
        XCTAssertEqual(draft.genre, "")
        XCTAssertEqual(draft.comment, "")
        XCTAssertEqual(draft.playCountText, "0")
        XCTAssertEqual(draft.bpmText, "")
    }

    func testInitFromTrackAndMeasuredAnalysisUsesEffectiveBPM() {
        var track = makeTrack()
        track.comment = "Steady opener"
        let analysis = makeAnalysis(bpmDetected: 120, bpmEffective: 124)
        let draft = TrackInspectorDraft(track: track, analysis: analysis)
        XCTAssertEqual(draft.title, "Warmup")
        XCTAssertEqual(draft.artist, "Coach")
        XCTAssertEqual(draft.genre, "House")
        XCTAssertEqual(draft.comment, "Steady opener")
        XCTAssertEqual(draft.playCountText, "7")
        XCTAssertEqual(draft.bpmText, "124")
    }

    func testInitFallsBackToDetectedBPMOnlyWhenMeasured() {
        let track = makeTrack()
        let detectedOnly = makeAnalysis(bpmDetected: 128, bpmEffective: nil)
        XCTAssertEqual(TrackInspectorDraft(track: track, analysis: detectedOnly).bpmText, "128")

        let unmeasured = makeAnalysis(bpmDetected: 128, bpmEffective: 128, bpmState: .unmeasured)
        XCTAssertEqual(TrackInspectorDraft(track: track, analysis: unmeasured).bpmText, "")

        let noBPM = makeAnalysis(bpmDetected: 128, bpmEffective: 128, bpmState: .noBPM)
        XCTAssertEqual(TrackInspectorDraft(track: track, analysis: noBPM).bpmText, "")
    }

    func testHasUnsavedChangesDetectsEachField() {
        let track = makeTrack()
        let analysis = makeAnalysis(bpmDetected: 120)
        let saved = TrackInspectorDraft(track: track, analysis: analysis)
        XCTAssertFalse(saved.hasUnsavedChanges(comparedTo: saved))

        var edited = saved
        edited.title = "Changed"
        XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: saved))

        edited = saved
        edited.artist = "Changed"
        XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: saved))

        edited = saved
        edited.genre = "Techno"
        XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: saved))

        edited = saved
        edited.comment = "Changed"
        XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: saved))

        edited = saved
        edited.playCountText = "8"
        XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: saved))

        edited = saved
        edited.bpmText = "126"
        XCTAssertTrue(edited.hasUnsavedChanges(comparedTo: saved))
    }

    func testParsedPlayCountValidatesWholeNonNegativeNumbers() {
        var draft = TrackInspectorDraft(track: nil, analysis: nil)
        draft.playCountText = " 12 "
        XCTAssertEqual(draft.parsedPlayCount, 12)
        draft.playCountText = "0"
        XCTAssertEqual(draft.parsedPlayCount, 0)
        draft.playCountText = "-1"
        XCTAssertNil(draft.parsedPlayCount)
        draft.playCountText = "1.5"
        XCTAssertNil(draft.parsedPlayCount)
        draft.playCountText = "abc"
        XCTAssertNil(draft.parsedPlayCount)
        draft.playCountText = ""
        XCTAssertNil(draft.parsedPlayCount)
    }

    func testParsedBPMValidatesPositiveFiniteNumbers() {
        var draft = TrackInspectorDraft(track: nil, analysis: nil)
        draft.bpmText = " 128 "
        XCTAssertEqual(draft.parsedBPM, 128)
        draft.bpmText = "128.5"
        XCTAssertEqual(draft.parsedBPM, 128.5)
        draft.bpmText = "0"
        XCTAssertNil(draft.parsedBPM)
        draft.bpmText = "-120"
        XCTAssertNil(draft.parsedBPM)
        draft.bpmText = "fast"
        XCTAssertNil(draft.parsedBPM)
        draft.bpmText = ""
        XCTAssertNil(draft.parsedBPM)
        draft.bpmText = "nan"
        XCTAssertNil(draft.parsedBPM)
    }

    func testInitHandlesMissingGenreAndComment() {
        let track = makeTrack(genre: nil, comment: "")
        let draft = TrackInspectorDraft(track: track, analysis: nil)
        XCTAssertEqual(draft.genre, "")
        XCTAssertEqual(draft.comment, "")
    }

    func testParsedValuesRejectNonIntegerAndOversizedInput() {
        var draft = TrackInspectorDraft(track: nil, analysis: nil)
        draft.bpmText = "1e309"
        XCTAssertNil(draft.parsedBPM)
        draft.bpmText = "128.5.2"
        XCTAssertNil(draft.parsedBPM)
        draft.bpmText = "12e1"
        XCTAssertEqual(draft.parsedBPM ?? 0, 120, accuracy: 1e-9)
        draft.playCountText = "999999999999999999999999999999"
        XCTAssertNil(draft.parsedPlayCount)
    }

    func testClearingSavedBPMIsInvalidButEmptyToEmptyIsAllowed() {
        let saved = TrackInspectorDraft(track: makeTrack(), analysis: makeAnalysis(bpmDetected: 120))
        var cleared = saved
        cleared.bpmText = ""
        XCTAssertTrue(cleared.bpmChanged(comparedTo: saved))
        XCTAssertTrue(cleared.hasInvalidBPM(comparedTo: saved))
        XCTAssertTrue(cleared.hasUnsavedChanges(comparedTo: saved))

        let noBPM = TrackInspectorDraft(
            track: makeTrack(),
            analysis: makeAnalysis(bpmDetected: nil, bpmState: .noBPM)
        )
        var stillEmpty = noBPM
        stillEmpty.bpmText = ""
        XCTAssertFalse(stillEmpty.hasInvalidBPM(comparedTo: noBPM))
        XCTAssertFalse(stillEmpty.hasUnsavedChanges(comparedTo: noBPM))

        var invalid = saved
        invalid.bpmText = "fast"
        XCTAssertTrue(invalid.hasInvalidBPM(comparedTo: saved))
    }

    func testNumericallyEqualBPMIsNotAChange() {
        let saved = TrackInspectorDraft(track: makeTrack(), analysis: makeAnalysis(bpmDetected: 120))
        var equivalent = saved
        equivalent.bpmText = "120.0"
        XCTAssertFalse(equivalent.bpmChanged(comparedTo: saved))
        XCTAssertFalse(equivalent.hasUnsavedChanges(comparedTo: saved))

        equivalent.bpmText = "120.00"
        XCTAssertFalse(equivalent.bpmChanged(comparedTo: saved))

        equivalent.bpmText = "121"
        XCTAssertTrue(equivalent.bpmChanged(comparedTo: saved))
        XCTAssertTrue(equivalent.hasUnsavedChanges(comparedTo: saved))
    }

    func testChangedFieldDetectionAndMergePreserveOnlyFailedFields() {
        let saved = TrackInspectorDraft(track: makeTrack(), analysis: makeAnalysis(bpmDetected: 120))
        var draft = saved
        draft.title = "Edited title"
        draft.comment = "Edited comment"
        draft.playCountText = "9"
        draft.bpmText = "126"
        XCTAssertTrue(draft.metadataChanged(comparedTo: saved))
        XCTAssertTrue(draft.commentChanged(comparedTo: saved))
        XCTAssertEqual(draft.playCountText, "9")

        let synced = TrackInspectorDraft(
            track: makeTrack(title: "Edited title", comment: "Edited comment", playCount: 9),
            analysis: makeAnalysis(bpmDetected: 126)
        )

        let allSaved = draft.mergingAfterSave(synced: synced, saved: saved, failedFields: [])
        XCTAssertEqual(allSaved.draft, synced)
        XCTAssertEqual(allSaved.savedDraft, synced)
        XCTAssertFalse(allSaved.draft.hasUnsavedChanges(comparedTo: allSaved.savedDraft))

        let commentFailed = draft.mergingAfterSave(
            synced: synced,
            saved: saved,
            failedFields: [.comment]
        )
        XCTAssertEqual(commentFailed.draft.title, "Edited title")
        XCTAssertEqual(commentFailed.draft.comment, "Edited comment")
        XCTAssertEqual(commentFailed.savedDraft.comment, saved.comment)
        XCTAssertTrue(commentFailed.draft.hasUnsavedChanges(comparedTo: commentFailed.savedDraft))

        let allFailed = draft.mergingAfterSave(
            synced: saved,
            saved: saved,
            failedFields: [.metadata, .comment, .playCount, .bpm]
        )
        XCTAssertEqual(allFailed.draft, draft)
        XCTAssertEqual(allFailed.savedDraft, saved)
    }

    func testPartialSuccessReloadPreservesFailedDraftEdits() {
        let saved = TrackInspectorDraft(
            track: makeTrack(title: "Old title", comment: "Old comment", playCount: 7),
            analysis: makeAnalysis(bpmDetected: 120)
        )
        var draft = saved
        draft.title = "New title"
        draft.comment = "New comment"
        draft.playCountText = "9"

        // Metadata persisted, then comment save failed: persisted snapshot has
        // only the metadata and play-count reload still pending/failed.
        let partialSynced = TrackInspectorDraft(
            track: makeTrack(title: "New title", comment: "Old comment", playCount: 7),
            analysis: makeAnalysis(bpmDetected: 120)
        )
        let afterFailure = draft.mergingAfterSave(
            synced: partialSynced,
            saved: saved,
            failedFields: [.comment, .playCount]
        )
        XCTAssertEqual(afterFailure.draft.title, "New title")
        XCTAssertEqual(afterFailure.savedDraft.title, "New title")
        XCTAssertEqual(afterFailure.draft.comment, "New comment")
        XCTAssertEqual(afterFailure.savedDraft.comment, "Old comment")
        XCTAssertEqual(afterFailure.draft.playCountText, "9")
        XCTAssertEqual(afterFailure.savedDraft.playCountText, "7")
        XCTAssertTrue(afterFailure.draft.hasUnsavedChanges(comparedTo: afterFailure.savedDraft))

        // The reload's onChange must not overwrite the failed comment edit.
        let afterOnChange = afterFailure.draft.syncingFromPersisted(
            partialSynced,
            saved: afterFailure.savedDraft
        )
        XCTAssertEqual(afterOnChange.draft.title, "New title")
        XCTAssertEqual(afterOnChange.savedDraft.title, "New title")
        XCTAssertEqual(afterOnChange.draft.comment, "New comment")
        XCTAssertEqual(afterOnChange.savedDraft.comment, "Old comment")
        XCTAssertEqual(afterOnChange.draft.playCountText, "9")
        XCTAssertEqual(afterOnChange.savedDraft.playCountText, "7")
        XCTAssertTrue(afterOnChange.draft.hasUnsavedChanges(comparedTo: afterOnChange.savedDraft))
    }

    func testExternalReloadPreservesDirtyEditsAndUpdatesCleanFields() {
        let saved = TrackInspectorDraft(
            track: makeTrack(title: "Old title", comment: "Old comment", playCount: 7),
            analysis: makeAnalysis(bpmDetected: 120)
        )
        var draft = saved
        draft.title = "Unsaved title"
        let synced = TrackInspectorDraft(
            track: makeTrack(title: "Old title", comment: "External comment", playCount: 8),
            analysis: makeAnalysis(bpmDetected: 124)
        )
        let merged = draft.syncingFromPersisted(synced, saved: saved)
        XCTAssertEqual(merged.draft.title, "Unsaved title")
        XCTAssertEqual(merged.savedDraft.title, "Old title")
        XCTAssertEqual(merged.draft.comment, "External comment")
        XCTAssertEqual(merged.savedDraft.comment, "External comment")
        XCTAssertEqual(merged.draft.playCountText, "8")
        XCTAssertEqual(merged.draft.bpmText, "124")
        XCTAssertTrue(merged.draft.hasUnsavedChanges(comparedTo: merged.savedDraft))
    }
}
