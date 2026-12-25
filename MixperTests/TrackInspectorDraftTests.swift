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
}
