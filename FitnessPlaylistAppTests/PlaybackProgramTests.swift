import XCTest
@testable import FitnessPlaylistApp

final class PlaybackProgramTests: XCTestCase {
    private let rate = 48_000.0

    private func makeTrack(
        id: UUID = UUID(),
        durationSeconds: Double = 20,
        sampleRate: Double? = nil,
        status: Track.Status = .present
    ) -> Track {
        let sampleRate = sampleRate ?? rate
        let url = URL(fileURLWithPath: "/tmp/\(id.uuidString).wav")
        let frameBase = sampleRate.isFinite ? sampleRate : rate
        return Track(
            id: id,
            contentSHA256: id.uuidString,
            title: "Track \(id.uuidString.prefix(4))",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * frameBase).rounded()),
            sampleRate: sampleRate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: status,
            missingSince: nil,
            importedAt: Date(timeIntervalSince1970: 0),
            bpmTag: nil
        )
    }

    private func makePlaylist(autoNormalize: Bool = true) -> Playlist {
        Playlist(
            id: UUID(),
            name: "Class",
            autoNormalize: autoNormalize,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func makeEntry(
        playlistID: UUID,
        trackID: UUID,
        role: PlaylistEntryRole = .main,
        position: Int,
        join: Join = .crossfade1s
    ) -> PlaylistEntry {
        PlaylistEntry(
            id: UUID(),
            playlistID: playlistID,
            trackID: trackID,
            role: role,
            position: position,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: join
        )
    }

    private func makeAnalysis(
        appliedGainDB: Double,
        truePeakDBTP: Double? = -10,
        integratedLUFS: Double? = -20
    ) -> AudioAnalysis {
        AudioAnalysis(
            contentSHA256: "hash",
            analyzerVersion: "test",
            bpmTag: nil,
            bpmDetected: nil,
            bpmEffective: nil,
            bpmState: .unmeasured,
            bpmLocked: false,
            octaveAmbiguous: false,
            integratedLUFS: integratedLUFS,
            truePeakDBTP: truePeakDBTP,
            appliedGainDB: appliedGainDB,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
    }

    private func makeCut(
        playlistID: UUID,
        entryID: UUID,
        start: Double,
        end: Double?
    ) -> PlaylistEdit {
        PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            kind: .hardCut,
            startSeconds: start,
            endSeconds: end,
            gainDB: 0
        )
    }

    private func makeLevel(
        playlistID: UUID,
        entryID: UUID,
        start: Double,
        end: Double?,
        gainDB: Double
    ) -> PlaylistEdit {
        PlaylistEdit(
            id: UUID(),
            playlistID: playlistID,
            entryID: entryID,
            kind: .level,
            startSeconds: start,
            endSeconds: end,
            gainDB: gainDB
        )
    }

    private func build(
        playlist: Playlist,
        entries: [PlaylistEntry],
        tracks: [Track],
        segments: [UUID: [TrackSegment]] = [:],
        cues: [PlaylistCue] = [],
        edits: [PlaylistEdit] = [],
        analyses: [UUID: AudioAnalysis] = [:],
        beatsByTrack: [UUID: [Beat]] = [:],
        skipUnavailable: Bool = false
    ) -> PlaybackProgram {
        let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        return PlaybackProgramBuilder.build(
            playlist: playlist,
            entries: entries,
            tracks: tracksByID,
            segments: segments,
            cues: cues,
            edits: edits,
            analyses: analyses,
            beatsByTrack: beatsByTrack,
            skipUnavailable: skipUnavailable
        )
    }

    // MARK: - Joins and durations

    func testDefaultJoinIsOneSecondCrossfadeBetweenEveryConsecutivePair() {
        let playlist = makePlaylist()
        let tracks = [makeTrack(), makeTrack(), makeTrack()]
        let entries = [
            makeEntry(playlistID: playlist.id, trackID: tracks[0].id, role: .walkIn, position: 0),
            makeEntry(playlistID: playlist.id, trackID: tracks[1].id, role: .main, position: 1),
            makeEntry(playlistID: playlist.id, trackID: tracks[2].id, role: .walkOut, position: 2)
        ]

        let program = build(playlist: playlist, entries: entries, tracks: tracks)

        XCTAssertEqual(program.entries.count, 3)
        XCTAssertEqual(program.items.count, 3)
        XCTAssertEqual(program.items[0].transitionOutSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].transitionOutSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(program.items[2].transitionOutSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].fadeInSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].fadeInSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(program.items[2].fadeInSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].fadeOutSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].fadeOutSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(program.items[2].fadeOutSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 58, accuracy: 1e-9)
        XCTAssertEqual(program.mainDuration, 20, accuracy: 1e-9)
    }

    func testCrossfadeUsesAudibleTailAndHeadWhenEntryHasEdgeCuts() {
        let playlist = makePlaylist()
        let track1 = makeTrack(durationSeconds: 20)
        let track2 = makeTrack(durationSeconds: 20)
        let entry1 = makeEntry(playlistID: playlist.id, trackID: track1.id, position: 0)
        let entry2 = makeEntry(playlistID: playlist.id, trackID: track2.id, position: 1)
        let edits = [
            makeCut(playlistID: playlist.id, entryID: entry1.id, start: 17, end: 20),
            makeCut(playlistID: playlist.id, entryID: entry2.id, start: 0, end: 3)
        ]

        let program = build(playlist: playlist, entries: [entry1, entry2], tracks: [track1, track2], edits: edits)

        XCTAssertEqual(program.items.count, 2)
        XCTAssertEqual(program.items[0].outFrame, Int64(17 * rate))
        XCTAssertEqual(program.items[1].inFrame, Int64(3 * rate))
        XCTAssertEqual(program.items[0].durationSeconds, 17, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].durationSeconds, 17, accuracy: 1e-9)
        XCTAssertEqual(program.entries[0].effectiveDuration, 17, accuracy: 1e-9)
        XCTAssertEqual(program.entries[1].effectiveDuration, 17, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].transitionOutSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 33, accuracy: 1e-9)
    }

    func testCrossfadeOverlapClampsToShortChunk() {
        let playlist = makePlaylist()
        let tracks = [makeTrack(durationSeconds: 0.5), makeTrack(durationSeconds: 20)]
        let entries = [
            makeEntry(playlistID: playlist.id, trackID: tracks[0].id, position: 0),
            makeEntry(playlistID: playlist.id, trackID: tracks[1].id, position: 1)
        ]

        let program = build(playlist: playlist, entries: entries, tracks: tracks)

        XCTAssertEqual(program.items[0].transitionOutSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].fadeOutSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].fadeInSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 20, accuracy: 1e-9)
        XCTAssertEqual(program.mainDuration, 20, accuracy: 1e-9)
    }

    func testMainDurationExcludesNonPlayableTombstoneWhenNotSkipping() {
        let playlist = makePlaylist()
        let trackA = makeTrack()
        let trackTombstone = makeTrack(status: .deleted)
        let trackC = makeTrack()
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryTombstone = makeEntry(playlistID: playlist.id, trackID: trackTombstone.id, position: 1)
        let entryC = makeEntry(playlistID: playlist.id, trackID: trackC.id, position: 2)

        let program = build(
            playlist: playlist,
            entries: [entryA, entryTombstone, entryC],
            tracks: [trackA, trackTombstone, trackC],
            skipUnavailable: false
        )

        XCTAssertEqual(program.entries.map(\.id), [entryA.id, entryTombstone.id, entryC.id])
        XCTAssertTrue(program.entries[1].programItemIndices.isEmpty)
        XCTAssertEqual(program.mainDuration, 39, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 39, accuracy: 1e-9)
    }

    func testMainDurationIgnoresFullyCutMain() {
        let playlist = makePlaylist()
        let trackA = makeTrack()
        let trackB = makeTrack()
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        let cut = makeCut(playlistID: playlist.id, entryID: entryA.id, start: 0, end: 20)

        let program = build(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [cut]
        )

        XCTAssertTrue(program.entries[0].programItemIndices.isEmpty)
        XCTAssertEqual(program.entries[1].programItemIndices, [0])
        XCTAssertEqual(program.mainDuration, 20, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 20, accuracy: 1e-9)
    }

    func testMainDurationClampsOverlapAfterHardCutLeavesShortLastChunk() {
        let playlist = makePlaylist()
        let trackA = makeTrack()
        let trackB = makeTrack()
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        let cut = makeCut(playlistID: playlist.id, entryID: entryA.id, start: 10, end: 19.5)

        let program = build(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [cut]
        )

        XCTAssertEqual(program.entries[0].programItemIndices, [0, 1])
        XCTAssertEqual(program.items[1].durationSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].transitionOutSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[2].fadeInSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.mainDuration, 30, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 30, accuracy: 1e-9)
    }

    func testMainDurationClampsOverlapAfterLevelSplitsShortLastChunk() {
        let playlist = makePlaylist()
        let trackA = makeTrack()
        let trackB = makeTrack()
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        let level = makeLevel(playlistID: playlist.id, entryID: entryA.id, start: 19.5, end: 20, gainDB: 3)

        let program = build(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [level]
        )

        XCTAssertEqual(program.entries[0].programItemIndices, [0, 1])
        XCTAssertEqual(program.items[1].durationSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].transitionOutSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[2].fadeInSeconds, 0.5, accuracy: 1e-9)
        XCTAssertEqual(program.mainDuration, 39.5, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 39.5, accuracy: 1e-9)
    }

    func testFadeOutInDoesNotReduceDuration() {
        let playlist = makePlaylist()
        let tracks = [makeTrack(), makeTrack()]
        let fadeJoin = Join(mode: .fadeOutIn, outSeconds: 2, inSeconds: 3, beatSnap: false)
        let entries = [
            makeEntry(playlistID: playlist.id, trackID: tracks[0].id, position: 0, join: fadeJoin),
            makeEntry(playlistID: playlist.id, trackID: tracks[1].id, position: 1, join: .crossfade1s)
        ]

        let program = build(playlist: playlist, entries: entries, tracks: tracks)

        XCTAssertEqual(program.items[0].transitionOutSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].fadeOutSeconds, 2, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].fadeInSeconds, 3, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 40, accuracy: 1e-9)
        XCTAssertEqual(program.mainDuration, 40, accuracy: 1e-9)
    }

    func testHardCutJoinHasZeroOverlap() {
        let playlist = makePlaylist()
        let tracks = [makeTrack(), makeTrack()]
        let hardCut = Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
        let entries = [
            makeEntry(playlistID: playlist.id, trackID: tracks[0].id, position: 0, join: hardCut),
            makeEntry(playlistID: playlist.id, trackID: tracks[1].id, position: 1, join: .crossfade1s)
        ]

        let program = build(playlist: playlist, entries: entries, tracks: tracks)

        XCTAssertEqual(program.items[0].transitionOutSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].fadeOutSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].fadeInSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 40, accuracy: 1e-9)
        XCTAssertEqual(program.mainDuration, 40, accuracy: 1e-9)
    }

    func testHardCutInsideTrackProducesChunksSharingSourceItemID() throws {
        let playlist = makePlaylist()
        let track = makeTrack()
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10)

        let program = build(playlist: playlist, entries: [entry], tracks: [track], edits: [cut])

        XCTAssertEqual(program.items.count, 2)
        XCTAssertEqual(program.items[0].sourceItemID, entry.id)
        XCTAssertEqual(program.items[1].sourceItemID, entry.id)
        XCTAssertEqual(program.items[0].inFrame, 0)
        XCTAssertEqual(program.items[0].outFrame, Int64(5 * rate))
        XCTAssertEqual(program.items[1].inFrame, Int64(10 * rate))
        XCTAssertEqual(program.items[1].outFrame, Int64(20 * rate))
        XCTAssertEqual(program.items[0].durationSeconds, 5, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].durationSeconds, 10, accuracy: 1e-9)
        XCTAssertEqual(program.entries[0].effectiveDuration, 15, accuracy: 1e-9)
        XCTAssertEqual(program.entries[0].programItemIndices, [0, 1])
        XCTAssertEqual(program.programDuration, 15, accuracy: 1e-9)
        XCTAssertEqual(program.mainDuration, 15, accuracy: 1e-9)

        XCTAssertThrowsError(try AnnotationRules.insertingHardCut(
            makeCut(playlistID: playlist.id, entryID: entry.id, start: 8, end: 12),
            into: [cut],
            entryDuration: 20
        ))
    }

    // MARK: - Gain

    func testAutoNormalizeBaselinePlusLevelOffset() {
        let playlist = makePlaylist()
        let track = makeTrack()
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let gain = GainPolicy.appliedGain(integratedLUFS: -20, truePeakDBTP: -10)
        XCTAssertEqual(gain.gainDB, 4, accuracy: 1e-9)
        let analysis = makeAnalysis(appliedGainDB: gain.gainDB, truePeakDBTP: -10)
        let level = makeLevel(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10, gainDB: 1.5)

        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            edits: [level],
            analyses: [track.id: analysis]
        )

        XCTAssertEqual(program.entries[0].autoGainDB, 4, accuracy: 1e-9)
        XCTAssertEqual(program.items.count, 3)
        XCTAssertEqual(program.items[0].gainDB, 4, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].gainDB, 5.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[2].gainDB, 4, accuracy: 1e-9)
        XCTAssertEqual(program.entries[0].levelOffsets[5..<10], 1.5)
    }

    func testAutoNormalizeOffMakesLevelAbsolute() {
        let playlist = makePlaylist(autoNormalize: false)
        let track = makeTrack()
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let analysis = makeAnalysis(appliedGainDB: 4, truePeakDBTP: -10)
        let level = makeLevel(playlistID: playlist.id, entryID: entry.id, start: 0, end: nil, gainDB: 3)

        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            edits: [level],
            analyses: [track.id: analysis]
        )

        XCTAssertEqual(program.entries[0].autoGainDB, 0, accuracy: 1e-9)
        XCTAssertEqual(program.items.count, 1)
        XCTAssertEqual(program.items[0].gainDB, 3, accuracy: 1e-9)
        XCTAssertEqual(program.entries[0].levelOffsets[0..<20], 3)
    }

    func testLevelRangeSplitsChunk() {
        let playlist = makePlaylist(autoNormalize: false)
        let track = makeTrack()
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let level = makeLevel(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10, gainDB: 1.5)

        let program = build(playlist: playlist, entries: [entry], tracks: [track], edits: [level])

        XCTAssertEqual(program.items.count, 3)
        XCTAssertEqual(program.items[0].inFrame, 0)
        XCTAssertEqual(program.items[0].outFrame, Int64(5 * rate))
        XCTAssertEqual(program.items[1].inFrame, Int64(5 * rate))
        XCTAssertEqual(program.items[1].outFrame, Int64(10 * rate))
        XCTAssertEqual(program.items[2].inFrame, Int64(10 * rate))
        XCTAssertEqual(program.items[2].outFrame, Int64(20 * rate))
        XCTAssertEqual(program.items[0].gainDB, 0, accuracy: 1e-9)
        XCTAssertEqual(program.items[1].gainDB, 1.5, accuracy: 1e-9)
        XCTAssertEqual(program.items[2].gainDB, 0, accuracy: 1e-9)
        XCTAssertEqual(program.entries[0].programItemIndices, [0, 1, 2])
    }

    func testPositiveLevelGainRespectsTruePeakCeiling() {
        let playlist = makePlaylist()
        let track = makeTrack()
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let gain = GainPolicy.appliedGain(integratedLUFS: -40, truePeakDBTP: -1.6)
        XCTAssertTrue(gain.peakLimited)
        XCTAssertEqual(gain.gainDB, 0.1, accuracy: 1e-9)
        let analysis = makeAnalysis(appliedGainDB: gain.gainDB, truePeakDBTP: -1.6)
        let level = makeLevel(playlistID: playlist.id, entryID: entry.id, start: 0, end: 60, gainDB: 3)

        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            edits: [level],
            analyses: [track.id: analysis]
        )

        XCTAssertEqual(program.entries[0].autoGainDB, 0.1, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].gainDB, 0.1, accuracy: 1e-9)
    }

    // MARK: - Cues and roles

    func testProgramCueExcludesFullyCutCueAndClipsSpanningRange() {
        let playlist = makePlaylist()
        let track = makeTrack()
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10)
        let pointOK = PlaylistCue(
            id: UUID(), playlistID: playlist.id, entryID: entry.id,
            startSeconds: 2, endSeconds: nil, text: "go", tag: .drop
        )
        let pointCut = PlaylistCue(
            id: UUID(), playlistID: playlist.id, entryID: entry.id,
            startSeconds: 6, endSeconds: nil, text: "hidden", tag: nil
        )
        let fullyCut = PlaylistCue(
            id: UUID(), playlistID: playlist.id, entryID: entry.id,
            startSeconds: 6, endSeconds: 8, text: "gone", tag: .build
        )
        let spanning = PlaylistCue(
            id: UUID(), playlistID: playlist.id, entryID: entry.id,
            startSeconds: 3, endSeconds: 12, text: "span", tag: .steady
        )
        let intact = PlaylistCue(
            id: UUID(), playlistID: playlist.id, entryID: entry.id,
            startSeconds: 12, endSeconds: 15, text: "after", tag: nil
        )

        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            cues: [pointOK, pointCut, fullyCut, spanning, intact],
            edits: [cut]
        )

        let cues = program.entries[0].cues
        XCTAssertEqual(cues.map(\.id).sorted { $0.uuidString < $1.uuidString },
                       [pointOK.id, spanning.id, intact.id].sorted { $0.uuidString < $1.uuidString })
        XCTAssertNil(cues.first { $0.id == pointCut.id })
        XCTAssertNil(cues.first { $0.id == fullyCut.id })
        let projected = cues.first { $0.id == spanning.id }
        XCTAssertEqual(projected?.sourceStart, 3)
        XCTAssertEqual(projected?.sourceEnd, 12)
        XCTAssertEqual(projected?.audibleRanges, [3..<5, 10..<12])
        XCTAssertEqual(projected?.isInCut, false)
        XCTAssertFalse(cues.contains { $0.isInCut })
    }

    func testWalkRolesExcludedFromMainDuration() {
        let playlist = makePlaylist()
        let tracks = [makeTrack(durationSeconds: 30), makeTrack(durationSeconds: 60), makeTrack(durationSeconds: 40), makeTrack(durationSeconds: 25)]
        let entries = [
            makeEntry(playlistID: playlist.id, trackID: tracks[0].id, role: .walkIn, position: 0),
            makeEntry(playlistID: playlist.id, trackID: tracks[1].id, role: .main, position: 1),
            makeEntry(playlistID: playlist.id, trackID: tracks[2].id, role: .main, position: 2),
            makeEntry(playlistID: playlist.id, trackID: tracks[3].id, role: .walkOut, position: 3)
        ]

        let program = build(playlist: playlist, entries: entries, tracks: tracks)

        XCTAssertEqual(program.mainDuration, 99, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 152, accuracy: 1e-9)
    }

    func testSkipUnavailableOmitsTombstoneAndJoinsNeighbors() {
        let playlist = makePlaylist()
        let trackA = makeTrack()
        let trackB = makeTrack(status: .deleted)
        let trackC = makeTrack()
        let customJoin = Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0, join: customJoin)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1, join: .crossfade1s)
        let entryC = makeEntry(playlistID: playlist.id, trackID: trackC.id, position: 2, join: .crossfade1s)

        let program = build(
            playlist: playlist,
            entries: [entryA, entryB, entryC],
            tracks: [trackA, trackB, trackC],
            skipUnavailable: true
        )

        XCTAssertEqual(program.entries.map(\.id), [entryA.id, entryC.id])
        XCTAssertEqual(program.entries[0].programItemIndices, [0])
        XCTAssertEqual(program.entries[1].programItemIndices, [1])
        XCTAssertEqual(program.items.count, 2)
        XCTAssertEqual(program.items[0].sourceItemID, entryA.id)
        XCTAssertEqual(program.items[1].sourceItemID, entryC.id)
        XCTAssertEqual(program.items[0].transitionOutSeconds, 2, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 38, accuracy: 1e-9)
    }

    // MARK: - Analysis and edges

    func testAnalyzingTrackProducesPlayableProgramWithUnityGain() {
        let playlist = makePlaylist()
        let track = makeTrack()
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)

        let program = build(playlist: playlist, entries: [entry], tracks: [track], analyses: [:])

        XCTAssertEqual(program.items.count, 1)
        XCTAssertEqual(program.items[0].durationSeconds, 20, accuracy: 1e-9)
        XCTAssertEqual(program.items[0].gainDB, 0, accuracy: 1e-9)
        XCTAssertEqual(program.entries[0].autoGainDB, 0, accuracy: 1e-9)
        XCTAssertEqual(program.programDuration, 20, accuracy: 1e-9)
    }

    func testProgramStartAndEndHaveNoFade() {
        let playlist = makePlaylist()
        let tracks = [makeTrack(), makeTrack()]
        let fadeJoin = Join(mode: .fadeOutIn, outSeconds: 2, inSeconds: 3, beatSnap: false)
        let entries = [
            makeEntry(playlistID: playlist.id, trackID: tracks[0].id, position: 0, join: fadeJoin),
            makeEntry(playlistID: playlist.id, trackID: tracks[1].id, position: 1, join: .crossfade1s)
        ]

        let program = build(playlist: playlist, entries: entries, tracks: tracks)

        XCTAssertEqual(program.items.first?.fadeInSeconds, 0)
        XCTAssertEqual(program.items.last?.fadeOutSeconds, 0)
        XCTAssertEqual(program.items.last?.transitionOutSeconds, 0)
    }

    func testNonFiniteTrackDurationBuildsProgramSafely() {
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 20, sampleRate: .nan)
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)

        let program = build(playlist: playlist, entries: [entry], tracks: [track])

        XCTAssertTrue(program.items.isEmpty)
        XCTAssertEqual(program.entries.first?.effectiveDuration, 0)
        XCTAssertEqual(program.programDuration, 0)
    }


    // MARK: - Final review fix-wave regressions

    func testBeatSnapQuantizesCrossfadeAndFadeUsingStoredBeatsWithFallback() {
        let playlist = makePlaylist()
        let trackA = makeTrack()
        let trackB = makeTrack()
        let beats = [
            Beat(timeSeconds: 0, isDownbeat: true),
            Beat(timeSeconds: 0.46875, isDownbeat: false)
        ]
        let byteSnap = Join(mode: .crossfade, outSeconds: 4, inSeconds: 4, beatSnap: true)
        let entryA = makeEntry(
            playlistID: playlist.id,
            trackID: trackA.id,
            position: 0,
            join: byteSnap
        )
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)

        let snapped = build(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            beatsByTrack: [trackA.id: beats]
        )
        XCTAssertEqual(snapped.entries[0].join.outSeconds, 4.21875, accuracy: 1e-9)
        XCTAssertEqual(snapped.items[0].transitionOutSeconds, 4.21875, accuracy: 1e-9)
        XCTAssertEqual(snapped.mainDuration, 40 - 4.21875, accuracy: 1e-9)

        let fallback = build(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB]
        )
        XCTAssertEqual(fallback.entries[0].join.outSeconds, 4, accuracy: 1e-9)
        XCTAssertEqual(fallback.items[0].transitionOutSeconds, 4, accuracy: 1e-9)
        XCTAssertEqual(fallback.mainDuration, 36, accuracy: 1e-9)

        let fade = Join(mode: .fadeOutIn, outSeconds: 1.0, inSeconds: 1.0, beatSnap: true)
        var fadeEntry = entryA
        fadeEntry.join = fade
        let faded = build(
            playlist: playlist,
            entries: [fadeEntry, entryB],
            tracks: [trackA, trackB],
            beatsByTrack: [trackA.id: beats]
        )
        XCTAssertEqual(faded.items[0].fadeOutSeconds, 0.9375, accuracy: 1e-9)
        XCTAssertEqual(faded.items[1].fadeInSeconds, 0.9375, accuracy: 1e-9)
        XCTAssertEqual(faded.mainDuration, 40, accuracy: 1e-9)
    }
}
