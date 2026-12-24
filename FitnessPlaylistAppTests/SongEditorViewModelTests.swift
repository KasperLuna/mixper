import XCTest
import GRDB
@testable import FitnessPlaylistApp

@MainActor
final class SongEditorViewModelTests: XCTestCase {
    private let rate = 1_000.0

    private func makeTrack(durationSeconds: Double = 100) -> Track {
        let url = URL(fileURLWithPath: "/tmp/song-editor-\(UUID().uuidString).wav")
        return Track(
            id: UUID(),
            contentSHA256: UUID().uuidString,
            title: "Track",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * rate).rounded()),
            sampleRate: rate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: .present,
            missingSince: nil,
            importedAt: Date(),
            bpmTag: nil
        )
    }

    private func makePlaylist() -> Playlist {
        Playlist(
            id: UUID(),
            kind: .class,
            name: "Class",
            notes: "",
            templateID: nil,
            version: 1,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    private func makeCut(
        id: UUID = UUID(),
        inFrame: Int64,
        outFrame: Int64,
        fadeIn: Double = 2,
        fadeOut: Double = 2
    ) -> Cut {
        Cut(
            id: id,
            inFrame: inFrame,
            outFrame: outFrame,
            fadeInSeconds: fadeIn,
            fadeOutSeconds: fadeOut
        )
    }

    private func makeRepository() throws -> BuildRepository {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistSongEditor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return BuildRepository(store: store, libraryRoot: root)
    }

    private func seedWorkspace(
        in repository: BuildRepository,
        durationSeconds: Double = 100,
        cut: Cut? = nil,
        transition: Double? = nil
    ) throws -> (playlist: Playlist, track: Track, itemID: UUID) {
        let track = makeTrack(durationSeconds: durationSeconds)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        if let cut {
            try repository.insertCut(cut, trackID: track.id)
        }
        try repository.addTrack(
            playlistID: playlist.id,
            trackID: track.id,
            cutID: cut?.id,
            transitionOutSeconds: transition,
            at: nil
        )
        let itemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )
        return (playlist, track, itemID)
    }

    private func cutID(
        in repository: BuildRepository,
        playlistID: UUID,
        itemID: UUID
    ) throws -> UUID? {
        let entry = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlistID)
                .first(where: { $0.item.id == itemID })
        )
        guard case let .track(_, cutID, _) = entry.item.kind else {
            return nil
        }
        return cutID
    }

    private func storedTransition(
        in repository: BuildRepository,
        playlistID: UUID,
        itemID: UUID
    ) throws -> Double? {
        let entry = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlistID)
                .first(where: { $0.item.id == itemID })
        )
        guard case let .track(_, _, transition) = entry.item.kind else {
            return nil
        }
        return transition
    }

    // MARK: - Load / reload

    func testLoadSelectionPopulatesDraftsSectionsAndCutEditor() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 60)
        try repository.updateSongDetail(
            playlistID: playlist.id,
            itemID: itemID,
            titleOverride: "Intro",
            subtitle: "Warm",
            brief: "Light"
        )
        let section = try repository.addSongSection(
            playlistID: playlist.id,
            itemID: itemID,
            startSeconds: 10,
            endSeconds: 20,
            tag: .build,
            note: "lift"
        )
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)

        viewModel.reloadFromBuilder()

        XCTAssertEqual(viewModel.selectedEntry?.item.id, itemID)
        XCTAssertEqual(viewModel.titleOverride, "Intro")
        XCTAssertEqual(viewModel.subtitle, "Warm")
        XCTAssertEqual(viewModel.brief, "Light")
        XCTAssertEqual(viewModel.selectedSections, [section])
        let cutEditor = try XCTUnwrap(viewModel.cutEditor)
        if case .loading = cutEditor.waveform {
            XCTFail("waveform should be loaded or unavailable, not still loading")
        }
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)

        // Dirty drafts survive a same-selection reload.
        viewModel.titleOverride = "Draft"
        viewModel.reloadFromBuilder()
        XCTAssertEqual(viewModel.titleOverride, "Draft")
        XCTAssertEqual(viewModel.subtitle, "Warm")

        viewModel.setPlayhead(seconds: 12)
        viewModel.beginRangeDrag(at: 10)
        viewModel.updateRangeDrag(to: 20)
        XCTAssertNotNil(viewModel.endRangeDrag())
        XCTAssertNotNil(viewModel.pendingRange)

        builder.selectTrack(itemID: nil)
        viewModel.reloadFromBuilder()

        XCTAssertNil(viewModel.selectedEntry)
        XCTAssertNil(viewModel.cutEditor)
        XCTAssertNil(viewModel.pendingRange)
        XCTAssertEqual(viewModel.titleOverride, "")
        XCTAssertEqual(viewModel.subtitle, "")
        XCTAssertEqual(viewModel.brief, "")
        XCTAssertEqual(viewModel.selectedSections, [])
        XCTAssertEqual(viewModel.playheadSeconds, 0)
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        XCTAssertNil(viewModel.selectedSections.first)
        XCTAssertNil(try viewModel.addCueAtPlayhead())
    }

    // MARK: - Range drag

    func testDragRangeCreatesPendingOnlyAfterMinimum() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 60)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)
        viewModel.reloadFromBuilder()

        XCTAssertEqual(SongEditorViewModel.minimumRangeSeconds, 2.0)

        // 5 s gap, clamped to the track duration.
        viewModel.beginRangeDrag(at: 55)
        viewModel.updateRangeDrag(to: 70)
        let clamped = try XCTUnwrap(viewModel.endRangeDrag())
        XCTAssertEqual(clamped, SongEditorViewModel.PendingRange(startSeconds: 55, endSeconds: 60))
        XCTAssertEqual(viewModel.pendingRange, clamped)

        // Under the 2 s minimum yields no pending range.
        viewModel.beginRangeDrag(at: 10)
        viewModel.updateRangeDrag(to: 11)
        XCTAssertNil(viewModel.endRangeDrag())
        XCTAssertNil(viewModel.pendingRange)

        // Reversed drag is normalized to start < end.
        viewModel.beginRangeDrag(at: 20)
        viewModel.updateRangeDrag(to: 10)
        let reversed = try XCTUnwrap(viewModel.endRangeDrag())
        XCTAssertEqual(reversed.startSeconds, 10)
        XCTAssertEqual(reversed.endSeconds, 20)
        XCTAssertLessThan(reversed.startSeconds, reversed.endSeconds)
        XCTAssertEqual(viewModel.pendingRange, reversed)

        // Playhead clamps to 0...trackDuration.
        viewModel.setPlayhead(seconds: 150)
        XCTAssertEqual(viewModel.playheadSeconds, 60)
        viewModel.setPlayhead(seconds: -5)
        XCTAssertEqual(viewModel.playheadSeconds, 0)
        viewModel.setPlayhead(seconds: 42)
        XCTAssertEqual(viewModel.playheadSeconds, 42)

        // Drag coordinates below zero clamp to zero.
        viewModel.beginRangeDrag(at: -5)
        viewModel.updateRangeDrag(to: 10)
        let fromZero = try XCTUnwrap(viewModel.endRangeDrag())
        XCTAssertEqual(fromZero, SongEditorViewModel.PendingRange(startSeconds: 0, endSeconds: 10))
    }

    func testCommitPendingRangePersistsAndClears() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 100)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)
        viewModel.reloadFromBuilder()

        viewModel.beginRangeDrag(at: 10)
        viewModel.updateRangeDrag(to: 20)
        _ = viewModel.endRangeDrag()
        XCTAssertEqual(
            viewModel.pendingRange,
            SongEditorViewModel.PendingRange(startSeconds: 10, endSeconds: 20)
        )

        let created = try XCTUnwrap(
            try viewModel.commitPendingRange(tag: .build, note: "lift")
        )
        XCTAssertEqual(created.playlistItemID, itemID)
        XCTAssertEqual(created.startSeconds, 10)
        XCTAssertEqual(created.endSeconds, 20)
        XCTAssertEqual(created.tag, .build)
        XCTAssertEqual(created.note, "lift")
        XCTAssertNil(viewModel.pendingRange)
        XCTAssertEqual(builder.sections(for: itemID), [created])
        XCTAssertEqual(viewModel.selectedSections, [created])

        XCTAssertNil(try viewModel.commitPendingRange(tag: .drop))
    }

    func testCancelPendingRangeAndClickAway() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 100)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)
        viewModel.reloadFromBuilder()

        viewModel.beginRangeDrag(at: 10)
        viewModel.updateRangeDrag(to: 20)
        XCTAssertNotNil(viewModel.endRangeDrag())
        XCTAssertNotNil(viewModel.pendingRange)

        viewModel.cancelPendingRange()

        XCTAssertNil(viewModel.pendingRange)
        XCTAssertEqual(builder.sections(for: itemID), [])
        XCTAssertEqual(viewModel.selectedSections, [])

        // Clicking away (no pending drag) is a no-op.
        viewModel.cancelPendingRange()
        XCTAssertNil(viewModel.pendingRange)
        XCTAssertNil(viewModel.endRangeDrag())
        XCTAssertEqual(builder.sections(for: itemID), [])
    }

    func testAddCueAtPlayheadAddsNonePoint() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 100)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)
        viewModel.reloadFromBuilder()

        viewModel.setPlayhead(seconds: 42)
        let added = try XCTUnwrap(try viewModel.addCueAtPlayhead())

        XCTAssertEqual(added.playlistItemID, itemID)
        XCTAssertEqual(added.startSeconds, 42)
        XCTAssertNil(added.endSeconds)
        XCTAssertEqual(added.tag, .none)
        XCTAssertEqual(added.note, "")
        XCTAssertEqual(builder.sections(for: itemID).map(\.id), [added.id])
        XCTAssertEqual(viewModel.selectedSections.map(\.id), [added.id])
    }

    // MARK: - Section mutations

    func testUpdateAndDeleteSectionDelegate() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 100)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)
        viewModel.reloadFromBuilder()

        let initial = try builder.addSongSection(
            itemID: itemID,
            startSeconds: 10,
            endSeconds: 20,
            tag: .low,
            note: "a"
        )

        try viewModel.updateSection(
            id: initial.id,
            startSeconds: 30,
            endSeconds: 50,
            tag: .drop,
            note: "b"
        )
        let updated = try XCTUnwrap(viewModel.selectedSections.first)
        XCTAssertEqual(viewModel.selectedSections.count, 1)
        XCTAssertEqual(updated.id, initial.id)
        XCTAssertEqual(updated.startSeconds, 30)
        XCTAssertEqual(updated.endSeconds, 50)
        XCTAssertEqual(updated.tag, .drop)
        XCTAssertEqual(updated.note, "b")

        XCTAssertThrowsError(
            try viewModel.updateSection(
                id: initial.id,
                startSeconds: 60,
                endSeconds: 40,
                tag: .build,
                note: "bad"
            )
        ) { error in
            XCTAssertEqual(error as? SongCueError, .invalidRange)
        }
        let unchanged = try XCTUnwrap(viewModel.selectedSections.first)
        XCTAssertEqual(unchanged.id, initial.id)
        XCTAssertEqual(unchanged.startSeconds, 30)
        XCTAssertEqual(unchanged.endSeconds, 50)
        XCTAssertEqual(unchanged.tag, .drop)
        XCTAssertEqual(unchanged.note, "b")
        XCTAssertNotNil(viewModel.lastError)

        try viewModel.deleteSection(id: initial.id)
        XCTAssertEqual(viewModel.selectedSections, [])
        XCTAssertEqual(builder.sections(for: itemID), [])
    }

    func testCommitDetailTrimsTitleAndUndo() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 100)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)
        viewModel.reloadFromBuilder()

        viewModel.titleOverride = "   \n"
        viewModel.subtitle = "Warm"
        viewModel.brief = "Light"
        try viewModel.commitDetail()

        XCTAssertNil(builder.detail(for: itemID).titleOverride)
        XCTAssertEqual(viewModel.titleOverride, "")
        XCTAssertEqual(viewModel.subtitle, "Warm")
        XCTAssertEqual(viewModel.brief, "Light")

        viewModel.titleOverride = "  Drop  "
        viewModel.subtitle = "New"
        viewModel.brief = "Second"
        try viewModel.commitDetail()

        let second = builder.detail(for: itemID)
        XCTAssertEqual(second.titleOverride, "Drop")
        XCTAssertEqual(second.subtitle, "New")
        XCTAssertEqual(second.brief, "Second")
        XCTAssertEqual(viewModel.titleOverride, "Drop")
        XCTAssertEqual(viewModel.subtitle, "New")
        XCTAssertEqual(viewModel.brief, "Second")

        XCTAssertTrue(try builder.undo())
        viewModel.reloadFromBuilder()

        XCTAssertEqual(viewModel.titleOverride, "")
        XCTAssertEqual(viewModel.subtitle, "Warm")
        XCTAssertEqual(viewModel.brief, "Light")
    }

    // MARK: - Cut draft guard

    func testHasUnsavedCutChanges() throws {
        let repository = try makeRepository()
        let original = makeCut(inFrame: 100, outFrame: 900)
        let (playlist, trackA, itemA) = try seedWorkspace(
            in: repository,
            durationSeconds: 100,
            cut: original,
            transition: nil
        )
        let trackB = makeTrack(durationSeconds: 80)
        try repository.insertTrack(trackB)
        try repository.addTrack(
            playlistID: playlist.id,
            trackID: trackB.id,
            at: nil
        )
        let itemB = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id)
                .first(where: { $0.item.id != itemA })?.item.id
        )
        let trackAID = try repositoryTrackID(repository, item: itemA, playlistID: playlist.id)
        XCTAssertEqual(trackA.id, trackAID)

        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemA)
        viewModel.reloadFromBuilder()

        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        let cutEditor = try XCTUnwrap(viewModel.cutEditor)
        XCTAssertEqual(cutEditor.baseCut.id, original.id)

        cutEditor.inFrame = 200
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)

        // A same-selection reload keeps the dirty cut editor.
        viewModel.reloadFromBuilder()
        XCTAssertTrue(viewModel.cutEditor === cutEditor)
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        XCTAssertEqual(
            try cutID(in: repository, playlistID: playlist.id, itemID: itemA),
            original.id
        )

        try viewModel.saveCut()
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        let forkID = try XCTUnwrap(try cutID(in: repository, playlistID: playlist.id, itemID: itemA))
        XCTAssertNotEqual(forkID, original.id)
        let fork = try XCTUnwrap(try repository.loadCut(id: forkID))
        XCTAssertEqual(fork.inFrame, 200)
        XCTAssertEqual(fork.outFrame, 900)
        XCTAssertTrue(builder.cuts.keys.contains(forkID))
        XCTAssertEqual(viewModel.cutEditor?.baseCut.id, forkID)
        XCTAssertEqual(viewModel.cutEditor?.inFrame, 200)

        // A transition-only edit is dirty and saveable too.
        viewModel.cutEditor?.transitionOutSeconds = 1.5
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        try viewModel.saveCut()
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        let transitionForkID = try XCTUnwrap(
            try cutID(in: repository, playlistID: playlist.id, itemID: itemA)
        )
        XCTAssertNotEqual(transitionForkID, forkID)
        XCTAssertEqual(
            try storedTransition(in: repository, playlistID: playlist.id, itemID: itemA),
            1.5
        )

        // Switching selection with a dirty cut is visible before reload.
        viewModel.cutEditor?.inFrame = 300
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        builder.selectTrack(itemID: itemB)
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        viewModel.reloadFromBuilder()
        XCTAssertEqual(viewModel.selectedEntry?.item.id, itemB)
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
    }

    func testSaveCutRejectsInvalidGeometryAndKeepsDirty() throws {
        let repository = try makeRepository()
        let original = makeCut(inFrame: 100, outFrame: 900)
        let (playlist, _, itemID) = try seedWorkspace(
            in: repository,
            durationSeconds: 100,
            cut: original
        )
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: itemID)
        viewModel.reloadFromBuilder()

        let cutEditor = try XCTUnwrap(viewModel.cutEditor)
        cutEditor.inFrame = cutEditor.outFrame

        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        XCTAssertThrowsError(try viewModel.saveCut())
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        XCTAssertNotNil(viewModel.lastError)
        XCTAssertEqual(try cutID(in: repository, playlistID: playlist.id, itemID: itemID), original.id)
        let reloaded = try XCTUnwrap(try repository.loadCut(id: original.id))
        XCTAssertEqual(reloaded.inFrame, 100)
        XCTAssertEqual(reloaded.outFrame, 900)
        XCTAssertFalse(builder.cuts.keys.contains(where: { $0 != original.id }))
    }

    // MARK: - Final review fix wave regressions

    private func makeAnalysis(track: Track, bpm: Double = 120) -> AudioAnalysis {
        AudioAnalysis(
            contentSHA256: track.contentSHA256,
            analyzerVersion: "analysis-test",
            bpmTag: nil,
            bpmDetected: bpm,
            bpmEffective: bpm,
            bpmState: .measured(confidence: .high),
            bpmLocked: false,
            octaveAmbiguous: false,
            integratedLUFS: -16,
            truePeakDBTP: -1,
            appliedGainDB: 0,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
    }

    private func eventCount(in repository: BuildRepository, playlistID: UUID) throws -> Int {
        try repository.store.dbWriter.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM edit_event WHERE entity_id = ?",
                arguments: [playlistID.uuidString]
            ) ?? -1
        }
    }

    func testSaveCutOnUncutTrackForksWithoutDerivedReferenceAndUndoRestores() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 100)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: itemID)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()

        XCTAssertNil(try cutID(in: repository, playlistID: playlist.id, itemID: itemID))
        let editor = try XCTUnwrap(viewModel.cutEditor)
        editor.inFrame = 1_500
        editor.fadeInSeconds = 1
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)

        try viewModel.saveCut()

        XCTAssertNil(viewModel.lastError)
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        let forkID = try XCTUnwrap(
            try cutID(in: repository, playlistID: playlist.id, itemID: itemID)
        )
        let fork = try XCTUnwrap(try repository.loadCut(id: forkID))
        XCTAssertEqual(fork.inFrame, 1_500)
        XCTAssertEqual(fork.fadeInSeconds, 1)
        XCTAssertEqual(builder.cuts[forkID], fork)
        XCTAssertEqual(viewModel.cutEditor?.baseCut.id, forkID)
        XCTAssertEqual(viewModel.cutEditor?.inFrame, 1_500)
        let derived: String? = try repository.store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT derived_from_cut_id FROM cut WHERE id = ?",
                arguments: [forkID.uuidString]
            )
        }
        XCTAssertNil(derived, "uncut default track has no persisted parent cut to derive from")

        viewModel.reloadFromBuilder()
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        XCTAssertEqual(viewModel.cutEditor?.baseCut.id, forkID)
        XCTAssertEqual(viewModel.cutEditor?.inFrame, 1_500)

        XCTAssertTrue(try builder.undo())
        XCTAssertNil(try cutID(in: repository, playlistID: playlist.id, itemID: itemID))
        XCTAssertNil(try repository.loadCut(id: forkID))

        viewModel.reloadFromBuilder()
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        XCTAssertNotEqual(viewModel.cutEditor?.baseCut.id, forkID)
        XCTAssertFalse(viewModel.cutEditor?.hasUnsavedChanges ?? true)
    }

    func testFractionalCueNoteAndTagCommitKeepBoundsAndUndoOneStep() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seedWorkspace(in: repository, durationSeconds: 100)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: itemID)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()

        let section = try builder.addSongSection(
            itemID: itemID,
            startSeconds: 10.123456,
            endSeconds: 20.987654,
            tag: .build,
            note: "old"
        )
        let eventsAfterAdd = try eventCount(in: repository, playlistID: playlist.id)
        var draft = CueSectionEditorDraft(section: section)
        XCTAssertEqual(draft.startText, "10.123")
        XCTAssertEqual(draft.endText, "20.988")
        XCTAssertNil(draft.pendingValues())
        XCTAssertEqual(draft.resolvedValues(), draft.baseline)

        // Note-only edit (as a focus-loss commit would send it).
        draft.note = "new"
        var values = try XCTUnwrap(draft.pendingValues())
        XCTAssertEqual(values.startSeconds, 10.123456)
        XCTAssertEqual(values.endSeconds, 20.987654)
        try viewModel.updateSection(
            itemID: itemID,
            id: section.id,
            startSeconds: values.startSeconds,
            endSeconds: values.endSeconds,
            tag: values.tag,
            note: values.note
        )
        draft.baseline = values
        XCTAssertNil(draft.pendingValues(), "a subsequent focus flush must be a no-op")
        XCTAssertEqual(
            try eventCount(in: repository, playlistID: playlist.id),
            eventsAfterAdd + 1
        )
        let afterNote = try XCTUnwrap(builder.sections(for: itemID).first)
        XCTAssertEqual(afterNote.startSeconds, 10.123456)
        XCTAssertEqual(afterNote.endSeconds, 20.987654)
        XCTAssertEqual(afterNote.note, "new")

        // Tag-only edit keeps the same exact bounds and adds exactly one event.
        draft.tag = .drop
        values = try XCTUnwrap(draft.pendingValues())
        XCTAssertEqual(values.startSeconds, 10.123456)
        XCTAssertEqual(values.endSeconds, 20.987654)
        try viewModel.updateSection(
            itemID: itemID,
            id: section.id,
            startSeconds: values.startSeconds,
            endSeconds: values.endSeconds,
            tag: values.tag,
            note: values.note
        )
        XCTAssertEqual(
            try eventCount(in: repository, playlistID: playlist.id),
            eventsAfterAdd + 2
        )
        let afterTag = try XCTUnwrap(builder.sections(for: itemID).first)
        XCTAssertEqual(afterTag.startSeconds, 10.123456)
        XCTAssertEqual(afterTag.endSeconds, 20.987654)
        XCTAssertEqual(afterTag.tag, .drop)

        // Each Undo goes back exactly one edit, with bounds never shifted.
        XCTAssertTrue(try builder.undo())
        let undoneTag = try XCTUnwrap(builder.sections(for: itemID).first)
        XCTAssertEqual(undoneTag.tag, .build)
        XCTAssertEqual(undoneTag.note, "new")
        XCTAssertEqual(undoneTag.startSeconds, 10.123456)
        XCTAssertEqual(undoneTag.endSeconds, 20.987654)

        XCTAssertTrue(try builder.undo())
        let undoneNote = try XCTUnwrap(builder.sections(for: itemID).first)
        XCTAssertEqual(undoneNote.note, "old")
        XCTAssertEqual(undoneNote.startSeconds, 10.123456)
        XCTAssertEqual(undoneNote.endSeconds, 20.987654)

        XCTAssertTrue(try builder.undo())
        XCTAssertTrue(builder.sections(for: itemID).isEmpty)
    }

    func testApplyAnalysisRefreshesSelectedWaveformAndBeatsWithoutClobberingDrafts() throws {
        let repository = try makeRepository()
        let (playlist, track, itemID) = try seedWorkspace(in: repository, durationSeconds: 60)
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: itemID)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()

        let editor = try XCTUnwrap(viewModel.cutEditor)
        if case .available = editor.waveform {
            XCTFail("no waveform rows seeded yet")
        }
        XCTAssertTrue(editor.beats.isEmpty)

        editor.fadeInSeconds = 1
        viewModel.beginRangeDrag(at: 10)
        viewModel.updateRangeDrag(to: 20)
        let pending = try XCTUnwrap(viewModel.endRangeDrag())
        viewModel.titleOverride = "Draft title"
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)

        let peaks = WaveformPeaks(
            contentSHA256: track.contentSHA256,
            resolvedPeaksPerSecond: WaveformPeaks.defaultPeaksPerSecond,
            channels: 1,
            encoding: WaveformPeaks.encoding,
            data: WaveformPeaks.encode(minima: [0, -100], maxima: [100, 0]),
            generatedFromSHA256: track.contentSHA256
        )
        try repository.store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO waveform_peaks (
                    content_sha256, resolved_peaks_per_second, channels,
                    encoding, data, generated_from_sha256
                ) VALUES (?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    peaks.contentSHA256, peaks.resolvedPeaksPerSecond,
                    peaks.channels, peaks.encoding, peaks.data,
                    peaks.generatedFromSHA256
                ]
            )
            for beat in [Beat(timeSeconds: 1.0, isDownbeat: true),
                         Beat(timeSeconds: 2.5, isDownbeat: false)] {
                try db.execute(
                    sql: """
                    INSERT INTO beat (
                        content_sha256, analyzer_version, time_seconds, is_downbeat
                    ) VALUES (?, ?, ?, ?)
                    """,
                    arguments: [
                        track.contentSHA256, "analysis-test",
                        beat.timeSeconds, beat.isDownbeat ? 1 : 0
                    ]
                )
            }
        }

        let beforeRevision = builder.revision
        builder.applyAnalysis(trackID: track.id, analysis: makeAnalysis(track: track))
        XCTAssertGreaterThan(builder.revision, beforeRevision)

        let refreshed = try XCTUnwrap(viewModel.cutEditor)
        XCTAssertTrue(refreshed === editor, "dirty cut draft must be preserved")
        if case let .available(loadedPeaks) = refreshed.waveform {
            XCTAssertEqual(loadedPeaks, peaks)
        } else {
            XCTFail("waveform should become available after applyAnalysis")
        }
        XCTAssertEqual(
            refreshed.beats,
            [Beat(timeSeconds: 1.0, isDownbeat: true),
             Beat(timeSeconds: 2.5, isDownbeat: false)]
        )
        XCTAssertEqual(refreshed.fadeInSeconds, 1)
        XCTAssertEqual(refreshed.baseCut.inFrame, 0)
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        XCTAssertEqual(viewModel.pendingRange, pending)
        XCTAssertEqual(viewModel.titleOverride, "Draft title")
        XCTAssertEqual(viewModel.selectedEntry?.item.id, itemID)
    }

    func testCutSaveErrorMatchesTrimFormAndLastErrorClearsOnSelectionChange() throws {
        let repository = try makeRepository()
        let original = makeCut(inFrame: 100, outFrame: 900)
        let (playlist, _, itemA) = try seedWorkspace(
            in: repository,
            durationSeconds: 100,
            cut: original
        )
        let trackB = makeTrack(durationSeconds: 80)
        try repository.insertTrack(trackB)
        try repository.addTrack(playlistID: playlist.id, trackID: trackB.id, at: nil)
        let itemB = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id)
                .first(where: { $0.item.id != itemA })?.item.id
        )
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: itemA)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()

        let editor = try XCTUnwrap(viewModel.cutEditor)
        editor.inFrame = editor.outFrame
        XCTAssertThrowsError(try viewModel.saveCut())
        XCTAssertNotNil(viewModel.lastError)
        XCTAssertEqual(viewModel.lastError, viewModel.cutEditor?.lastError)

        builder.selectTrack(itemID: itemB)
        viewModel.reloadFromBuilder()
        XCTAssertNil(viewModel.lastError)
        XCTAssertNil(viewModel.cutEditor?.lastError)
    }

    private func repositoryTrackID(
        _ repository: BuildRepository,
        item: UUID,
        playlistID: UUID
    ) throws -> UUID? {
        let entry = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlistID)
                .first(where: { $0.item.id == item })
        )
        guard case let .track(trackID, _, _) = entry.item.kind else { return nil }
        return trackID
    }
}
