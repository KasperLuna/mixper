import XCTest
@testable import FitnessPlaylistApp

final class SchedulerTests: XCTestCase {
    private let rate = 1_000.0

    // MARK: - Fixtures

    private func makeTrack(
        durationSeconds: Double,
        id: UUID = UUID(),
        path: String = "/tmp/scheduler-fixture.wav"
    ) -> Track {
        Track(
            id: id,
            contentSHA256: UUID().uuidString,
            title: "Track",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * rate).rounded()),
            sampleRate: rate,
            channelCount: 2,
            storageMode: .managedCopy(URL(fileURLWithPath: path)),
            sourcePath: URL(fileURLWithPath: path),
            status: .present,
            missingSince: nil,
            importedAt: Date(),
            bpmTag: nil
        )
    }

    private func makeCut(
        inFrame: Int64,
        outFrame: Int64,
        fadeIn: Double = 2,
        fadeOut: Double = 2,
        id: UUID = UUID()
    ) -> Cut {
        Cut(
            id: id,
            inFrame: inFrame,
            outFrame: outFrame,
            fadeInSeconds: fadeIn,
            fadeOutSeconds: fadeOut
        )
    }

    private func makePlaylist(id: UUID = UUID()) -> Playlist {
        Playlist(
            id: id,
            kind: .class,
            name: "Class",
            notes: "",
            templateID: nil,
            version: 1,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    private func makeItem(
        playlistID: UUID,
        position: Int,
        kind: PlaylistItem.Kind,
        id: UUID = UUID()
    ) -> PlaylistItem {
        PlaylistItem(id: id, playlistID: playlistID, position: position, kind: kind)
    }

    private func makeAnalysis(track: Track, gainDB: Double?) -> AudioAnalysis {
        AudioAnalysis(
            contentSHA256: track.contentSHA256,
            analyzerVersion: "test",
            bpmTag: nil,
            bpmDetected: nil,
            bpmEffective: nil,
            bpmState: .unmeasured,
            bpmLocked: false,
            octaveAmbiguous: false,
            integratedLUFS: nil,
            truePeakDBTP: nil,
            appliedGainDB: gainDB,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
    }

    private func entry(_ item: PlaylistItem, _ track: Track?) -> PlaylistEntry {
        PlaylistEntry(item: item, track: track)
    }

    // MARK: - Tests

    func testSegmentContainerFillsThenSilenceThenAdvances() {
        let playlist = makePlaylist()
        let first = makeTrack(durationSeconds: 20)
        let second = makeTrack(durationSeconds: 25)
        let after = makeTrack(durationSeconds: 10)

        let firstItem = makeItem(
            playlistID: playlist.id,
            position: 2,
            kind: .track(trackID: first.id, cutID: nil, transitionOutSeconds: nil)
        )
        let secondItem = makeItem(
            playlistID: playlist.id,
            position: 3,
            kind: .track(trackID: second.id, cutID: nil, transitionOutSeconds: nil)
        )
        let segmentID = UUID()
        let segmentItem = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .segment(id: segmentID, name: "Warmup", durationSeconds: 60, childIDs: [firstItem.id, secondItem.id])
        )
        let afterItem = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: after.id, cutID: nil, transitionOutSeconds: nil)
        )

        let resolved = PlaylistScheduler.resolve(
            playlist: playlist,
            items: [
                entry(segmentItem, nil),
                entry(firstItem, first),
                entry(secondItem, second),
                entry(afterItem, after)
            ],
            cuts: [:],
            analyses: [:]
        )

        XCTAssertEqual(resolved.count, 4)
        XCTAssertEqual(resolved[0].trackID, first.id)
        XCTAssertEqual(resolved[0].durationSeconds, 20, accuracy: 0.001)
        XCTAssertEqual(resolved[1].trackID, second.id)
        XCTAssertEqual(resolved[1].durationSeconds, 25, accuracy: 0.001)

        // 60 s segment filled with 45 s of tracks leaves 15 s of explicit silence.
        XCTAssertTrue(resolved[2].isSilence)
        XCTAssertNil(resolved[2].trackID)
        XCTAssertEqual(resolved[2].durationSeconds, 15, accuracy: 0.001)
        XCTAssertEqual(resolved[2].segmentID, segmentID)

        // The next top-level item follows the segment remainder.
        XCTAssertEqual(resolved[3].trackID, after.id)
        XCTAssertEqual(resolved[3].durationSeconds, 10, accuracy: 0.001)
        XCTAssertNil(resolved[3].segmentID)

        XCTAssertEqual(resolved[0].segmentID, segmentID)
        XCTAssertEqual(resolved[1].segmentID, segmentID)
    }

    func testOverrunTruncatedEphemerallyNotStored() {
        let playlist = makePlaylist()
        let longTrack = makeTrack(durationSeconds: 90)
        let cut = makeCut(inFrame: 0, outFrame: 90_000)
        let child = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: longTrack.id, cutID: cut.id, transitionOutSeconds: nil)
        )
        let segmentID = UUID()
        let segment = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .segment(id: segmentID, name: "Block", durationSeconds: 60, childIDs: [child.id])
        )
        let cuts = [cut.id: cut]

        let truncated = PlaylistScheduler.resolve(
            playlist: playlist,
            items: [entry(segment, nil), entry(child, longTrack)],
            cuts: cuts,
            analyses: [:]
        )

        XCTAssertEqual(truncated.count, 1)
        XCTAssertEqual(truncated[0].durationSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(truncated[0].outFrame, 60_000)
        XCTAssertGreaterThan(truncated[0].outFrame, truncated[0].inFrame)

        // The stored cut is never mutated by ephemeral truncation.
        XCTAssertEqual(cuts[cut.id], cut)
        XCTAssertEqual(cuts[cut.id]?.outFrame, 90_000)

        // Extending the segment restores the full 90 s of audio and leaves a
        // 30 s silence remainder (120 s container, 90 s of audio).
        let extended = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .segment(id: segmentID, name: "Block", durationSeconds: 120, childIDs: [child.id])
        )
        let restored = PlaylistScheduler.resolve(
            playlist: playlist,
            items: [entry(extended, nil), entry(child, longTrack)],
            cuts: cuts,
            analyses: [:]
        )
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(restored[0].durationSeconds, 90, accuracy: 0.001)
        XCTAssertEqual(restored[0].outFrame, 90_000)
        XCTAssertTrue(restored[1].isSilence)
        XCTAssertEqual(restored[1].durationSeconds, 30, accuracy: 0.001)
        XCTAssertEqual(restored[1].segmentID, segmentID)
    }

    func testForkOnEditLeavesOtherPlaylistUntouched() {
        let original = makeCut(inFrame: 100, outFrame: 900, fadeIn: 2, fadeOut: 1.5)
        let fork = CutGeometry.forkCutForEdit(original)

        XCTAssertNotEqual(fork.id, original.id)
        XCTAssertEqual(fork.inFrame, original.inFrame)
        XCTAssertEqual(fork.outFrame, original.outFrame)
        XCTAssertEqual(fork.fadeInSeconds, original.fadeInSeconds)
        XCTAssertEqual(fork.fadeOutSeconds, original.fadeOutSeconds)

        // Editing the fork cannot touch the original (value semantics).
        var edited = fork
        edited.outFrame = 500
        edited.fadeInSeconds = 0.5
        XCTAssertEqual(original.outFrame, 900)
        XCTAssertEqual(original.fadeInSeconds, 2)
    }

    func testCrossfadeBoundClampedToAvailableAudio() {
        let playlist = makePlaylist()
        let outgoing = makeTrack(durationSeconds: 2)
        let incoming = makeTrack(durationSeconds: 1)
        let first = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .track(trackID: outgoing.id, cutID: nil, transitionOutSeconds: 5)
        )
        let second = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: incoming.id, cutID: nil, transitionOutSeconds: 5)
        )

        let resolved = PlaylistScheduler.resolve(
            playlist: playlist,
            items: [entry(first, outgoing), entry(second, incoming)],
            cuts: [:],
            analyses: [:]
        )
        XCTAssertEqual(resolved.count, 2)
        // 5 s transition clamps to the shorter neighbour (1 s incoming).
        XCTAssertEqual(resolved[0].transitionOutSeconds, 1, accuracy: 0.000_001)
        XCTAssertEqual(resolved[1].transitionOutSeconds, 0, accuracy: 0.000_001)
        XCTAssertGreaterThan(resolved[0].outFrame, resolved[0].inFrame)
        XCTAssertGreaterThan(resolved[1].outFrame, resolved[1].inFrame)

        // The 4 s default applies when the audio is long enough.
        let tenA = makeTrack(durationSeconds: 10)
        let tenB = makeTrack(durationSeconds: 10)
        let a = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .track(trackID: tenA.id, cutID: nil, transitionOutSeconds: nil)
        )
        let b = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: tenB.id, cutID: nil, transitionOutSeconds: nil)
        )
        let defaults = PlaylistScheduler.resolve(
            playlist: playlist,
            items: [entry(a, tenA), entry(b, tenB)],
            cuts: [:],
            analyses: [:]
        )
        XCTAssertEqual(defaults[0].transitionOutSeconds, 4, accuracy: 0.000_001)

        // Cut validation rejects impossible geometry instead of producing
        // negative downstream frames.
        XCTAssertThrowsError(try CutGeometry.validate(cut: makeCut(inFrame: 500, outFrame: 500), trackFrames: 1_000))
        XCTAssertThrowsError(try CutGeometry.validate(cut: makeCut(inFrame: 0, outFrame: 1_001), trackFrames: 1_000))
        XCTAssertThrowsError(try CutGeometry.validate(cut: makeCut(inFrame: -1, outFrame: 500), trackFrames: 1_000))
        XCTAssertThrowsError(try CutGeometry.validate(cut: makeCut(inFrame: 0, outFrame: 500, fadeIn: -1), trackFrames: 1_000))
        XCTAssertNoThrow(try CutGeometry.validate(cut: makeCut(inFrame: 0, outFrame: 1_000), trackFrames: 1_000))
    }

    func testDuplicateTrackInPlaylistIsDistinctItemWithOwnCut() {
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 30)
        let firstCut = makeCut(inFrame: 0, outFrame: 10_000)
        let secondCut = makeCut(inFrame: 10_000, outFrame: 20_000)
        let first = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .track(trackID: track.id, cutID: firstCut.id, transitionOutSeconds: nil)
        )
        let second = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: track.id, cutID: secondCut.id, transitionOutSeconds: nil)
        )
        let analysis = makeAnalysis(track: track, gainDB: -3)

        let resolved = PlaylistScheduler.resolve(
            playlist: playlist,
            items: [entry(first, track), entry(second, track)],
            cuts: [firstCut.id: firstCut, secondCut.id: secondCut],
            analyses: [track.contentSHA256: analysis]
        )

        XCTAssertEqual(resolved.count, 2)
        XCTAssertEqual(resolved[0].trackID, track.id)
        XCTAssertEqual(resolved[1].trackID, track.id)
        XCTAssertNotEqual(resolved[0].sourceItemID, resolved[1].sourceItemID)
        XCTAssertEqual(resolved[0].sourceItemID, first.id)
        XCTAssertEqual(resolved[1].sourceItemID, second.id)

        XCTAssertEqual(resolved[0].inFrame, 0)
        XCTAssertEqual(resolved[0].outFrame, 10_000)
        XCTAssertEqual(resolved[1].inFrame, 10_000)
        XCTAssertEqual(resolved[1].outFrame, 20_000)
        XCTAssertEqual(resolved[0].durationSeconds, 10, accuracy: 0.001)
        XCTAssertEqual(resolved[1].durationSeconds, 10, accuracy: 0.001)
        XCTAssertEqual(resolved[0].gainDB, -3, accuracy: 0.000_001)
        XCTAssertEqual(resolved[1].gainDB, -3, accuracy: 0.000_001)
    }

    func testOrderingOperationsKeepPositionsUnique() {
        let playlist = makePlaylist()
        let a = makeItem(playlistID: playlist.id, position: 0, kind: .track(trackID: UUID(), cutID: nil, transitionOutSeconds: nil))
        let b = makeItem(playlistID: playlist.id, position: 1, kind: .track(trackID: UUID(), cutID: nil, transitionOutSeconds: nil))
        let c = makeItem(playlistID: playlist.id, position: 2, kind: .track(trackID: UUID(), cutID: nil, transitionOutSeconds: nil))

        let moved = PlaylistScheduler.move(itemID: c.id, to: 0, in: [a, b, c])
        XCTAssertEqual(moved.map(\.id), [c.id, a.id, b.id])
        XCTAssertEqual(moved.map(\.position), [0, 1, 2])

        let inserted = PlaylistScheduler.insert(a, at: 1, into: [b, c])
        XCTAssertEqual(inserted.map(\.id), [b.id, a.id, c.id])
        XCTAssertEqual(inserted.map(\.position), [0, 1, 2])

        let removed = PlaylistScheduler.remove(itemID: b.id, from: [a, b, c])
        XCTAssertEqual(removed.map(\.id), [a.id, c.id])
        XCTAssertEqual(removed.map(\.position), [0, 1])
    }

    func testResolveDiagnosticsReportEveryInvalidRow() {
        let playlist = makePlaylist()
        let healthy = makeTrack(durationSeconds: 10)
        let zero = makeTrack(durationSeconds: 0)
        let invalidCutTrack = makeTrack(durationSeconds: 10)
        let invalidCut = makeCut(inFrame: 500, outFrame: 500)

        let duplicateID = UUID()
        let duplicateFirst = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .track(trackID: healthy.id, cutID: nil, transitionOutSeconds: nil),
            id: duplicateID
        )
        let duplicateSecond = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: invalidCutTrack.id, cutID: invalidCut.id, transitionOutSeconds: nil),
            id: duplicateID
        )
        let invalidItem = makeItem(
            playlistID: playlist.id,
            position: 2,
            kind: .track(trackID: invalidCutTrack.id, cutID: invalidCut.id, transitionOutSeconds: nil)
        )
        let zeroItem = makeItem(
            playlistID: playlist.id,
            position: 3,
            kind: .track(trackID: zero.id, cutID: nil, transitionOutSeconds: nil)
        )
        let missingItem = makeItem(
            playlistID: playlist.id,
            position: 4,
            kind: .track(trackID: UUID(), cutID: nil, transitionOutSeconds: nil)
        )

        let child = makeItem(
            playlistID: playlist.id,
            position: 6,
            kind: .track(trackID: healthy.id, cutID: nil, transitionOutSeconds: nil)
        )
        let nestedID = UUID()
        let nested = makeItem(
            playlistID: playlist.id,
            position: 7,
            kind: .segment(id: nestedID, name: "Nested", durationSeconds: 5, childIDs: [])
        )
        let absentChildID = UUID()
        let segmentID = UUID()
        let segment = makeItem(
            playlistID: playlist.id,
            position: 5,
            kind: .segment(
                id: segmentID,
                name: "Block",
                durationSeconds: 20,
                childIDs: [child.id, child.id, nested.id, absentChildID]
            )
        )

        let result = PlaylistScheduler.resolveWithDiagnostics(
            playlist: playlist,
            items: [
                entry(duplicateFirst, healthy),
                entry(duplicateSecond, invalidCutTrack),
                entry(invalidItem, invalidCutTrack),
                entry(zeroItem, zero),
                entry(missingItem, nil),
                entry(segment, nil),
                entry(child, healthy),
                entry(nested, nil)
            ],
            cuts: [invalidCut.id: invalidCut],
            analyses: [:]
        )

        let kinds = result.diagnostics.map(\.kind)
        XCTAssertTrue(kinds.contains(.duplicateItemID(duplicateID)))
        XCTAssertTrue(kinds.contains(.invalidCut(itemID: invalidItem.id)))
        XCTAssertTrue(kinds.contains(.zeroFrameTrack(itemID: zeroItem.id)))
        XCTAssertTrue(kinds.contains(.missingTrack(itemID: missingItem.id)))
        XCTAssertTrue(kinds.contains(.missingTrack(itemID: absentChildID)))
        XCTAssertTrue(kinds.contains(.duplicateChildID(segmentID: segmentID, childID: child.id)))
        XCTAssertTrue(kinds.contains(.nestedSegment(itemID: nested.id)))
        XCTAssertTrue(result.diagnostics.allSatisfy { !$0.message.isEmpty })

        // Duplicate id: first row wins (one item carrying the healthy track).
        XCTAssertEqual(result.items.filter { $0.sourceItemID == duplicateID }.count, 1)
        // Invalid cut: diagnosed but still plays the whole track.
        let invalidResolved = result.items.first { $0.sourceItemID == invalidItem.id }
        XCTAssertEqual(invalidResolved?.inFrame, 0)
        XCTAssertEqual(invalidResolved?.outFrame, 10_000)
        XCTAssertEqual(invalidResolved?.durationSeconds ?? 0, 10, accuracy: 0.001)
        // Zero-frame/missing tracks produce no audio item.
        XCTAssertFalse(result.items.contains { $0.sourceItemID == zeroItem.id })
        XCTAssertFalse(result.items.contains { $0.sourceItemID == missingItem.id })
        // Only the first child survives; the segment fills 10 s and leaves 10 s silence.
        XCTAssertEqual(result.items.filter { $0.sourceItemID == child.id }.count, 1)
        let silence = result.items.last
        XCTAssertTrue(silence?.isSilence ?? false)
        XCTAssertEqual(silence?.durationSeconds ?? 0, 10, accuracy: 0.001)
        XCTAssertEqual(silence?.segmentID, segmentID)
    }

    func testInvalidSegmentDurationIsDiagnosedAndContributesNothing() {
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 10)
        let child = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: track.id, cutID: nil, transitionOutSeconds: nil)
        )
        let segmentID = UUID()
        let segment = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .segment(id: segmentID, name: "Zero", durationSeconds: 0, childIDs: [child.id])
        )

        let result = PlaylistScheduler.resolveWithDiagnostics(
            playlist: playlist,
            items: [entry(segment, nil), entry(child, track)],
            cuts: [:],
            analyses: [:]
        )

        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(result.diagnostics.count, 1)
        XCTAssertEqual(result.diagnostics.first?.kind, .invalidSegmentDuration(segmentID: segmentID))
        XCTAssertFalse(result.diagnostics.first?.message.isEmpty ?? true)
    }
}
