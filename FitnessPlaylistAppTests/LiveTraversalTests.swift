import XCTest
@testable import FitnessPlaylistApp

final class LiveTraversalTests: XCTestCase {
    private let rate = 100.0

    private func makeTrack(
        id: UUID = UUID(),
        title: String = "Track",
        artist: String = "Artist",
        durationSeconds: Double,
        status: Track.Status = .present,
        sampleRate: Double? = nil
    ) -> Track {
        let sampleRate = sampleRate ?? rate
        let url = URL(fileURLWithPath: "/tmp/\(id.uuidString).wav")
        return Track(
            id: id,
            contentSHA256: id.uuidString,
            title: title,
            artist: artist,
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * sampleRate).rounded()),
            sampleRate: sampleRate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: status,
            missingSince: nil,
            importedAt: Date(timeIntervalSinceReferenceDate: 0),
            bpmTag: nil
        )
    }

    private func makePlaylist() -> Playlist {
        Playlist(
            id: UUID(),
            name: "Class",
            autoNormalize: true,
            createdAt: Date(timeIntervalSinceReferenceDate: 0),
            updatedAt: Date(timeIntervalSinceReferenceDate: 0)
        )
    }

    private func makeEntry(
        playlistID: UUID,
        trackID: UUID,
        role: PlaylistEntryRole = .main,
        position: Int,
        join: Join = .crossfade1s,
        titleOverride: String? = nil,
        subtitle: String = "",
        brief: String = ""
    ) -> PlaylistEntry {
        PlaylistEntry(
            id: UUID(),
            playlistID: playlistID,
            trackID: trackID,
            role: role,
            position: position,
            titleOverride: titleOverride,
            subtitle: subtitle,
            brief: brief,
            join: join
        )
    }

    private func makeCue(
        playlistID: UUID,
        entryID: UUID,
        start: Double,
        end: Double? = nil,
        text: String = "Cue",
        tag: AnnotationTag? = .build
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

    private func makeCut(
        playlistID: UUID,
        entryID: UUID,
        start: Double,
        end: Double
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

    private func build(
        playlist: Playlist,
        entries: [PlaylistEntry],
        tracks: [Track],
        cues: [PlaylistCue] = [],
        edits: [PlaylistEdit] = [],
        skipUnavailable: Bool = false
    ) -> PlaybackProgram {
        PlaybackProgramBuilder.build(
            playlist: playlist,
            entries: entries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            segments: [:],
            cues: cues,
            edits: edits,
            analyses: [:],
            skipUnavailable: skipUnavailable
        )
    }

    func testMapsChunkIndexToLogicalEntryAndEffectiveCue() throws {
        let playlist = makePlaylist()
        let track = makeTrack(title: "Main", durationSeconds: 60)
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 10, end: 20)
        let cue = makeCue(playlistID: playlist.id, entryID: entry.id, start: 5, end: 25)

        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            cues: [cue],
            edits: [cut]
        )
        XCTAssertEqual(program.items.count, 2, "cut splits entry into two chunks")

        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)

        XCTAssertEqual(traversal.entry(forChunkIndex: 0)?.id, entry.id)
        XCTAssertEqual(traversal.entry(forChunkIndex: 1)?.id, entry.id)
        XCTAssertNil(traversal.entry(forChunkIndex: 2))

        let location = try XCTUnwrap(
            traversal.effectivePosition(forChunkIndex: 1, localPositionSeconds: 2)
        )
        XCTAssertEqual(location.entry.id, entry.id)
        XCTAssertEqual(location.effectivePosition, 12, accuracy: 1e-9)
        XCTAssertEqual(
            traversal.sourceSeconds(entryID: entry.id, effectivePosition: 12),
            22,
            accuracy: 1e-9
        )

        let liveCue = try XCTUnwrap(traversal.entry(forChunkIndex: 0)?.cues.first)
        XCTAssertEqual(liveCue.id, cue.id)
        XCTAssertEqual(liveCue.effectiveRanges.count, 2)
        XCTAssertEqual(liveCue.effectiveRanges[0].lowerBound, 5, accuracy: 1e-9)
        XCTAssertEqual(liveCue.effectiveRanges[0].upperBound, 10, accuracy: 1e-9)
        XCTAssertEqual(liveCue.effectiveRanges[1].lowerBound, 10, accuracy: 1e-9)
        XCTAssertEqual(liveCue.effectiveRanges[1].upperBound, 15, accuracy: 1e-9)

        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 12)?.id,
            cue.id
        )
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 7)?.id,
            cue.id
        )
        XCTAssertEqual(
            traversal.position(forChunkIndex: 1, localPositionSeconds: 2),
            12,
            accuracy: 1e-9
        )
    }

    func testActivePointCueStaysUntilNextCue() throws {
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 100)
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let range = makeCue(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 10,
            end: 30,
            text: "Range"
        )
        let point = makeCue(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 20,
            text: "Point"
        )
        let next = makeCue(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 40,
            end: 60,
            text: "Next"
        )
        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            cues: [range, point, next]
        )
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)

        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 15)?.id,
            range.id
        )
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 25)?.id,
            point.id
        )
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 35)?.id,
            point.id
        )
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 39.9)?.id,
            point.id
        )
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 40)?.id,
            next.id
        )
        XCTAssertNil(traversal.activeCue(entryID: entry.id, effectivePosition: 65))
    }

    func testRangeCueClippedByCutAndInCutCueExcluded() throws {
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 100)
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 10, end: 20)
        let clipped = makeCue(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 5,
            end: 25,
            text: "Clipped"
        )
        let inCutRange = makeCue(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 11,
            end: 19,
            text: "In cut range"
        )
        let inCutPoint = makeCue(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 15,
            text: "In cut point"
        )
        let afterCutPoint = makeCue(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 30,
            text: "After cut"
        )
        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            cues: [clipped, inCutRange, inCutPoint, afterCutPoint],
            edits: [cut]
        )
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)
        let live = try XCTUnwrap(traversal.entry(forChunkIndex: 0))

        XCTAssertEqual(Set(live.cues.map(\.id)), Set([clipped.id, afterCutPoint.id]))
        let clippedCue = try XCTUnwrap(live.cues.first { $0.id == clipped.id })
        XCTAssertEqual(clippedCue.effectiveRanges.count, 2)
        XCTAssertEqual(clippedCue.effectiveRanges[0], 5..<10)
        XCTAssertEqual(clippedCue.effectiveRanges[1], 10..<15)
        let afterCue = try XCTUnwrap(live.cues.first { $0.id == afterCutPoint.id })
        XCTAssertEqual(afterCue.startEffectiveSeconds, 20, accuracy: 1e-9)
        XCTAssertTrue(afterCue.effectiveRanges.isEmpty)

        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 7)?.id,
            clipped.id
        )
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 12)?.id,
            clipped.id
        )
        XCTAssertNil(traversal.activeCue(entryID: entry.id, effectivePosition: 15))
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 20)?.id,
            afterCutPoint.id
        )
        XCTAssertEqual(
            traversal.activeCue(entryID: entry.id, effectivePosition: 24)?.id,
            afterCutPoint.id
        )
    }

    func testNextCueAndNextSongUsingEffectiveTime() throws {
        let playlist = makePlaylist()
        let trackA = makeTrack(title: "First Song", durationSeconds: 100)
        let trackB = makeTrack(title: "Second Song", durationSeconds: 30)
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        let cut = makeCut(playlistID: playlist.id, entryID: entryA.id, start: 10, end: 20)
        let early = makeCue(playlistID: playlist.id, entryID: entryA.id, start: 5, text: "Early")
        let mid = makeCue(playlistID: playlist.id, entryID: entryA.id, start: 25, text: "Mid")
        let late = makeCue(playlistID: playlist.id, entryID: entryA.id, start: 35, text: "Late")

        let program = build(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            cues: [early, mid, late],
            edits: [cut]
        )
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)

        // Effective 10 is source 20 (cut 10–20 removed). Mid is source 25 ->
        // effective 15.
        XCTAssertEqual(
            traversal.nextCue(entryID: entryA.id, effectivePosition: 10)?.id,
            mid.id
        )
        XCTAssertEqual(
            traversal.nextCue(entryID: entryA.id, effectivePosition: 15)?.id,
            late.id
        )
        // Late is source 35 -> effective 25.
        XCTAssertNil(traversal.nextCue(entryID: entryA.id, effectivePosition: 25))
        XCTAssertEqual(
            traversal.nextPlayableEntry(after: entryA.id)?.id,
            entryB.id
        )
        XCTAssertEqual(
            traversal.nextPlayableEntry(after: entryA.id)?.title,
            "Second Song"
        )
        XCTAssertNil(traversal.nextPlayableEntry(after: entryB.id))
    }

    func testWalkInClockShowsUpcomingMainAndWalkOutShowsZero() {
        let playlist = makePlaylist()
        let walkInTrack = makeTrack(durationSeconds: 30)
        let mainATrack = makeTrack(durationSeconds: 60)
        let mainBTrack = makeTrack(durationSeconds: 40)
        let walkOutTrack = makeTrack(durationSeconds: 25)
        let walkIn = makeEntry(
            playlistID: playlist.id,
            trackID: walkInTrack.id,
            role: .walkIn,
            position: 0
        )
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: mainATrack.id,
            role: .main,
            position: 1
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: mainBTrack.id,
            role: .main,
            position: 2
        )
        let walkOut = makeEntry(
            playlistID: playlist.id,
            trackID: walkOutTrack.id,
            role: .walkOut,
            position: 3
        )
        let program = build(
            playlist: playlist,
            entries: [walkIn, mainA, mainB, walkOut],
            tracks: [walkInTrack, mainATrack, mainBTrack, walkOutTrack]
        )
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)

        // Main total = 60 + 40 - 1s Main→Main crossfade = 99.
        XCTAssertEqual(
            traversal.classRemaining(entryID: walkIn.id, effectivePosition: 10),
            99,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: mainA.id, effectivePosition: 20),
            79,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: mainB.id, effectivePosition: 5),
            35,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: walkOut.id, effectivePosition: 5),
            0,
            accuracy: 1e-9
        )
    }

    func testMainClassRemainingExcludesWalkAndCrossfadeOverlap() {
        let playlist = makePlaylist()
        let walkInTrack = makeTrack(durationSeconds: 30)
        let mainATrack = makeTrack(durationSeconds: 60)
        let mainBTrack = makeTrack(durationSeconds: 40)
        let walkOutTrack = makeTrack(durationSeconds: 25)
        let walkIn = makeEntry(
            playlistID: playlist.id,
            trackID: walkInTrack.id,
            role: .walkIn,
            position: 0
        )
        let crossfade2 = Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: mainATrack.id,
            role: .main,
            position: 1,
            join: crossfade2
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: mainBTrack.id,
            role: .main,
            position: 2,
            join: .crossfade1s
        )
        let walkOut = makeEntry(
            playlistID: playlist.id,
            trackID: walkOutTrack.id,
            role: .walkOut,
            position: 3
        )
        let cutA = makeCut(playlistID: playlist.id, entryID: mainA.id, start: 0, end: 10)
        let program = build(
            playlist: playlist,
            entries: [walkIn, mainA, mainB, walkOut],
            tracks: [walkInTrack, mainATrack, mainBTrack, walkOutTrack],
            edits: [cutA]
        )
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)

        // Main A effective 50 + Main B effective 40 - 2s overlap = 88.
        // Walk-in/walk-out durations and their boundary joins are excluded.
        XCTAssertEqual(
            traversal.classRemaining(entryID: walkIn.id, effectivePosition: 0),
            88,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: mainA.id, effectivePosition: 10),
            78,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: mainB.id, effectivePosition: 0),
            40,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: mainB.id, effectivePosition: 10),
            30,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: walkOut.id, effectivePosition: 0),
            0,
            accuracy: 1e-9
        )
    }

    func testTombstoneSkippedWhenContinuingAndRemainsInLeftList() throws {
        let playlist = makePlaylist()
        let walkInTrack = makeTrack(title: "Warmup", durationSeconds: 20)
        let mainATrack = makeTrack(title: "Main A", durationSeconds: 20)
        let missingTrack = makeTrack(
            title: "Main B",
            durationSeconds: 20,
            status: .deleted
        )
        let mainCTrack = makeTrack(title: "Main C", durationSeconds: 20)
        let walkOutTrack = makeTrack(title: "Cooldown", durationSeconds: 20)
        let walkIn = makeEntry(
            playlistID: playlist.id,
            trackID: walkInTrack.id,
            role: .walkIn,
            position: 0
        )
        let mainA = makeEntry(
            playlistID: playlist.id,
            trackID: mainATrack.id,
            role: .main,
            position: 1
        )
        let mainB = makeEntry(
            playlistID: playlist.id,
            trackID: missingTrack.id,
            role: .main,
            position: 2
        )
        let mainC = makeEntry(
            playlistID: playlist.id,
            trackID: mainCTrack.id,
            role: .main,
            position: 3
        )
        let walkOut = makeEntry(
            playlistID: playlist.id,
            trackID: walkOutTrack.id,
            role: .walkOut,
            position: 4
        )
        let allEntries = [walkIn, mainA, mainB, mainC, walkOut]
        let tracks = [walkInTrack, mainATrack, missingTrack, mainCTrack, walkOutTrack]
        let program = build(
            playlist: playlist,
            entries: allEntries,
            tracks: tracks,
            skipUnavailable: true
        )
        XCTAssertFalse(program.entries.contains { $0.id == mainB.id })

        let traversal = LiveTraversal.make(
            program: program,
            playlistEntries: allEntries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            skipUnavailable: true
        )

        XCTAssertEqual(traversal.entries.map(\.id), allEntries.map(\.id))
        let tombstone = try XCTUnwrap(traversal.entry(forEntryID: mainB.id))
        XCTAssertTrue(tombstone.isTombstone)
        XCTAssertTrue(tombstone.isSkipped)
        XCTAssertEqual(tombstone.title, "Main B")
        XCTAssertEqual(tombstone.effectiveDuration, 20, accuracy: 1e-9)
        XCTAssertTrue(tombstone.programItemIndices.isEmpty)

        let mainAOverview = try XCTUnwrap(traversal.entry(forEntryID: mainA.id))
        XCTAssertFalse(mainAOverview.isTombstone)
        XCTAssertFalse(mainAOverview.isSkipped)

        XCTAssertEqual(traversal.unavailableCount, 1)
        XCTAssertEqual(traversal.firstSequenceEntryID(), walkIn.id)
        XCTAssertEqual(
            traversal.nextPlayableEntry(after: mainA.id)?.id,
            mainC.id
        )
        XCTAssertFalse(traversal.playableEntries.contains { $0.id == mainB.id })
    }


    // MARK: - Final review fix-wave regressions

    func testChunkLocationAtBoundarySelectsNextChunkZero() throws {
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 20)
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10)
        let program = build(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            edits: [cut]
        )
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)
        // Two chunks: 5s and 10s. Effective 5 is the start of chunk 2.
        let location = try XCTUnwrap(
            traversal.chunkLocation(entryID: entry.id, effectivePosition: 5)
        )
        XCTAssertEqual(location.chunkIndex, 1)
        XCTAssertEqual(location.localPosition, 0, accuracy: 1e-9)
        let end = try XCTUnwrap(
            traversal.chunkLocation(entryID: entry.id, effectivePosition: 15)
        )
        XCTAssertEqual(end.chunkIndex, 1)
        XCTAssertEqual(end.localPosition, 10, accuracy: 1e-9)
    }

    func testClassRemainingClampsLongCrossfadeToShortEdgeChunk() throws {
        let playlist = makePlaylist()
        let trackA = makeTrack(durationSeconds: 4)
        let trackB = makeTrack(durationSeconds: 4)
        let crossfade2 = Join(mode: .crossfade, outSeconds: 2, inSeconds: 2, beatSnap: false)
        let entryA = makeEntry(
            playlistID: playlist.id,
            trackID: trackA.id,
            position: 0,
            join: crossfade2
        )
        let entryB = makeEntry(
            playlistID: playlist.id,
            trackID: trackB.id,
            position: 1,
            join: crossfade2
        )
        let cut = makeCut(playlistID: playlist.id, entryID: entryA.id, start: 2, end: 3.5)
        let program = build(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB],
            edits: [cut]
        )
        let traversal = LiveTraversal.make(program: program, skipUnavailable: true)

        XCTAssertEqual(program.mainDuration, 6.0, accuracy: 1e-9)
        XCTAssertEqual(
            traversal.classRemaining(entryID: entryA.id, effectivePosition: 0),
            6.0,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            traversal.classRemaining(entryID: entryB.id, effectivePosition: 0),
            4,
            accuracy: 1e-9
        )
    }
}
