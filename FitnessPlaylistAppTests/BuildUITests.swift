import XCTest
import GRDB
@testable import FitnessPlaylistApp

/// Build-mode view-model tests (brief's four + undo + diagnostics gate).
/// Snapshot/visual checks are manual per Task 13. All view models are
/// `@MainActor`, so the whole case is too.
@MainActor
final class BuildUITests: XCTestCase {
    private let rate = 1_000.0

    // MARK: - Fixtures

    private func makeTrack(
        durationSeconds: Double = 180,
        id: UUID = UUID(),
        title: String = "Track",
        artist: String = "Artist",
        album: String? = nil,
        status: Track.Status = .present,
        storageMode: StorageMode? = nil
    ) -> Track {
        let url = URL(fileURLWithPath: "/tmp/build-fixture-\(id.uuidString).wav")
        return Track(
            id: id,
            contentSHA256: UUID().uuidString,
            title: title,
            artist: artist,
            album: album,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * rate).rounded()),
            sampleRate: rate,
            channelCount: 2,
            storageMode: storageMode ?? .reference(url),
            sourcePath: url,
            status: status,
            missingSince: status == .missing ? Date() : nil,
            importedAt: Date(),
            bpmTag: nil
        )
    }

    private func makeAnalysis(
        track: Track? = nil,
        contentSHA256: String? = nil,
        bpmDetected: Double?,
        bpmEffective: Double?,
        state: BPMState,
        confidence: Confidence = .high,
        octaveAmbiguous: Bool = false
    ) -> AudioAnalysis {
        AudioAnalysis(
            contentSHA256: contentSHA256 ?? track?.contentSHA256 ?? UUID().uuidString,
            analyzerVersion: "test",
            bpmTag: nil,
            bpmDetected: bpmDetected,
            bpmEffective: bpmEffective,
            bpmState: state,
            bpmLocked: false,
            octaveAmbiguous: octaveAmbiguous,
            integratedLUFS: nil,
            truePeakDBTP: nil,
            appliedGainDB: nil,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
    }

    private func makePlaylist(id: UUID = UUID(), notes: String = "") -> Playlist {
        Playlist(
            id: id,
            kind: .class,
            name: "Class",
            notes: notes,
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

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistBuild-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - 1. Fixed-BPM band filter (brief)

    func testFixedBPFilterBandAndNoBPMExclusion() {
        let inBand = makeTrack(title: "In Band")
        let exactBoundary = makeTrack(title: "Exact Boundary")
        let boundaryOut = makeTrack(title: "Boundary Out")
        let octave = makeTrack(title: "Octave")
        let noBPMTrack = makeTrack(title: "No BPM")
        let unmeasuredTrack = makeTrack(title: "Unmeasured")
        let searchable = makeTrack(title: "Chase the Sun", artist: "Planet Funk", album: "Non Stop")

        let rows = [
            LibraryViewModel.Row(
                track: inBand,
                analysis: makeAnalysis(
                    track: inBand,
                    bpmDetected: 126.5,
                    bpmEffective: 126.5,
                    state: .measured(confidence: .high)
                )
            ),
            LibraryViewModel.Row(
                track: exactBoundary,
                analysis: makeAnalysis(
                    track: exactBoundary,
                    bpmDetected: 130,
                    bpmEffective: 130,
                    state: .measured(confidence: .high)
                )
            ),
            LibraryViewModel.Row(
                track: boundaryOut,
                analysis: makeAnalysis(
                    track: boundaryOut,
                    bpmDetected: 130.5,
                    bpmEffective: 130.5,
                    state: .measured(confidence: .high)
                )
            ),
            LibraryViewModel.Row(
                track: octave,
                analysis: makeAnalysis(
                    track: octave,
                    bpmDetected: 64,
                    bpmEffective: 64,
                    state: .measured(confidence: .high)
                )
            ),
            LibraryViewModel.Row(
                track: noBPMTrack,
                analysis: makeAnalysis(
                    track: noBPMTrack,
                    bpmDetected: 120,
                    bpmEffective: nil,
                    state: .noBPM
                )
            ),
            LibraryViewModel.Row(track: unmeasuredTrack, analysis: nil),
            LibraryViewModel.Row(
                track: searchable,
                analysis: makeAnalysis(
                    track: searchable,
                    bpmDetected: 128,
                    bpmEffective: 128,
                    state: .measured(confidence: .high)
                )
            )
        ]

        let vm = LibraryViewModel(rows: rows)
        vm.targetBPM = 128
        vm.tolerance = 2

        let band = vm.bandMatchedRows()
        let bandTitles = Set(band.map(\.track.title))
        XCTAssertTrue(bandTitles.contains("In Band"))
        XCTAssertTrue(bandTitles.contains("Exact Boundary"))
        XCTAssertTrue(bandTitles.contains("Octave"))
        XCTAssertTrue(bandTitles.contains("Chase the Sun"))
        XCTAssertFalse(bandTitles.contains("Boundary Out"), "130.5 is outside 128 ± 2")
        XCTAssertFalse(bandTitles.contains("No BPM"))
        XCTAssertFalse(bandTitles.contains("Unmeasured"))

        // The binding matcher is inclusive: exactly 130.0 (target 128, ±2) is
        // an exact match. The brief's "130 out" sketch conflicts with this.
        let exactBoundaryRow = rows.first { $0.track.id == exactBoundary.id }!
        XCTAssertEqual(vm.matchKind(for: exactBoundaryRow), BeatGrid.FixedBandMatch.exact)

        // Octave-equivalents are shown with their kind, never as an exact match.
        let octaveRow = rows.first { $0.track.id == octave.id }!
        XCTAssertEqual(vm.matchKind(for: octaveRow), BeatGrid.FixedBandMatch.doubled)
        XCTAssertNotEqual(vm.matchKind(for: octaveRow), BeatGrid.FixedBandMatch.exact)

        // No-BPM and unmeasured are excluded from the band but stay visible in
        // their own grouping.
        let noBPMGroup = Set(vm.unmeasuredRows().map(\.track.title))
        XCTAssertTrue(noBPMGroup.contains("No BPM"))
        XCTAssertTrue(noBPMGroup.contains("Unmeasured"))
        XCTAssertFalse(noBPMGroup.contains("In Band"))

        // Search covers title/artist/album.
        vm.searchText = "planet funk"
        XCTAssertEqual(vm.bandMatchedRows().map(\.track.title), ["Chase the Sun"])
        vm.searchText = "non stop"
        XCTAssertEqual(vm.bandMatchedRows().map(\.track.title), ["Chase the Sun"])
        vm.searchText = "chase"
        XCTAssertEqual(vm.bandMatchedRows().map(\.track.title), ["Chase the Sun"])
    }

    // MARK: - 2. Go Live preflight (brief + diagnostics gate)

    func testGoLivePreflightNamesMissingFiles() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("gone.wav")
        try Data([0x00, 0x01, 0x02]).write(to: fileURL)

        let track = makeTrack(
            durationSeconds: 30,
            title: "Missing Song",
            storageMode: .reference(fileURL)
        )
        let playlist = makePlaylist()
        let item = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .track(trackID: track.id, cutID: nil, transitionOutSeconds: nil)
        )
        let vm = PlaylistBuilderViewModel(
            playlist: playlist,
            entries: [PlaylistEntry(item: item, track: track)],
            cuts: [:],
            analyses: [:]
        )

        // Unmeasured/unanalyzed tracks must not block Go Live by themselves.
        XCTAssertTrue(vm.preflight().canGoLive)
        XCTAssertNotNil(vm.makeLiveProgram())

        try FileManager.default.removeItem(at: fileURL)

        let preflight = vm.preflight()
        XCTAssertFalse(preflight.canGoLive)
        XCTAssertTrue(
            preflight.names.contains { $0.contains("Missing Song") },
            "blocked state must name the missing file; got \(preflight.names)"
        )
        XCTAssertNil(vm.makeLiveProgram(), "Live never starts from a blocked preflight")

        // A track flaged `.missing` blocks even if a file exists at the URL.
        let missingStatusTrack = makeTrack(
            durationSeconds: 30,
            title: "Flagged Missing",
            status: .missing,
            storageMode: .reference(fileURL)
        )
        let missingItem = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .track(trackID: missingStatusTrack.id, cutID: nil, transitionOutSeconds: nil)
        )
        let flagged = PlaylistBuilderViewModel(
            playlist: playlist,
            entries: [PlaylistEntry(item: missingItem, track: missingStatusTrack)],
            cuts: [:],
            analyses: [:]
        )
        XCTAssertFalse(flagged.preflight().canGoLive)
        XCTAssertTrue(flagged.preflight().names.contains { $0.contains("Flagged Missing") })
    }

    func testGoLivePreflightBlocksOnDiagnostics() {
        let playlist = makePlaylist()
        let zeroFrame = makeTrack(durationSeconds: 0, title: "Zero Frames")
        let zeroItem = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .track(trackID: zeroFrame.id, cutID: nil, transitionOutSeconds: nil)
        )
        // A track item with no joined track row is diagnosed as `.missingTrack`.
        let orphanItem = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .track(trackID: UUID(), cutID: nil, transitionOutSeconds: nil)
        )
        let vm = PlaylistBuilderViewModel(
            playlist: playlist,
            entries: [
                PlaylistEntry(item: zeroItem, track: zeroFrame),
                PlaylistEntry(item: orphanItem, track: nil)
            ],
            cuts: [:],
            analyses: [:]
        )

        XCTAssertEqual(vm.diagnostics.count, 2)
        let preflight = vm.preflight()
        XCTAssertFalse(preflight.canGoLive)
        XCTAssertEqual(preflight.blockers.count, 2)
        XCTAssertNil(vm.makeLiveProgram())
    }

    // MARK: - 3. Cut edit always forks (brief)

    func testCutEditForksInsteadOfMutatingSharedCut() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)

        let track = makeTrack(durationSeconds: 10)
        try repository.insertTrack(track)

        let original = makeCut(inFrame: 100, outFrame: 900, fadeIn: 2, fadeOut: 1.5)
        try repository.insertCut(original, trackID: track.id)

        let playlistA = makePlaylist()
        let playlistB = makePlaylist()
        try repository.insertPlaylist(playlistA)
        try repository.insertPlaylist(playlistB)

        // Two playlists share the same cut row.
        try repository.addTrack(
            playlistID: playlistA.id,
            trackID: track.id,
            cutID: original.id,
            transitionOutSeconds: nil,
            at: nil
        )
        try repository.addTrack(
            playlistID: playlistB.id,
            trackID: track.id,
            cutID: original.id,
            transitionOutSeconds: nil,
            at: nil
        )

        let entriesA = try repository.loadEntries(playlistID: playlistA.id)
        let itemA = try XCTUnwrap(entriesA.first?.item)

        let vm = CutEditorViewModel(
            playlistID: playlistA.id,
            item: itemA,
            track: track,
            cut: original,
            repository: repository
        )
        vm.inFrame = 200
        vm.outFrame = 700
        vm.fadeInSeconds = 1
        vm.fadeOutSeconds = 0.5

        let fork = try vm.save()
        XCTAssertNotEqual(fork.id, original.id)
        XCTAssertEqual(fork.inFrame, 200)
        XCTAssertEqual(fork.outFrame, 700)

        // Playlist A's item is repointed to the fork.
        let reloadedA = try repository.loadEntries(playlistID: playlistA.id)
        guard case let .track(_, cutID, _) = reloadedA[0].item.kind else {
            return XCTFail("expected track item")
        }
        XCTAssertEqual(cutID, fork.id)

        // Playlist B still points at the untouched original cut.
        let reloadedB = try repository.loadEntries(playlistID: playlistB.id)
        guard case let .track(_, otherCutID, _) = reloadedB[0].item.kind else {
            return XCTFail("expected track item")
        }
        XCTAssertEqual(otherCutID, original.id)

        let originalReloaded = try XCTUnwrap(try repository.loadCut(id: original.id))
        XCTAssertEqual(originalReloaded.inFrame, 100)
        XCTAssertEqual(originalReloaded.outFrame, 900)
        XCTAssertEqual(originalReloaded.fadeInSeconds, 2)
        XCTAssertEqual(originalReloaded.fadeOutSeconds, 1.5)
        XCTAssertNotEqual(originalReloaded.outFrame, fork.outFrame)
    }

    func testEditCutOnUncutItemPersistsForkWithoutDerivedReferenceAndUndoRestores() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)
        let track = makeTrack(durationSeconds: 10)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        let itemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )

        let syntheticOriginal = makeCut(inFrame: 0, outFrame: 10_000)
        let edited = makeCut(inFrame: 200, outFrame: 700, fadeIn: 1, fadeOut: 0.5)
        let fork = try repository.editCut(
            playlistID: playlist.id,
            itemID: itemID,
            original: syntheticOriginal,
            edited: edited,
            transitionOutSeconds: 1.5
        )
        XCTAssertNotEqual(fork.id, syntheticOriginal.id)
        XCTAssertEqual(fork.inFrame, 200)
        XCTAssertEqual(fork.outFrame, 700)

        let derived: String? = try store.dbWriter.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT derived_from_cut_id FROM cut WHERE id = ?",
                arguments: [fork.id.uuidString]
            )
        }
        XCTAssertNil(derived)
        let entry = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first
        )
        guard case let .track(_, cutID, transition) = entry.item.kind else {
            return XCTFail("expected track item")
        }
        XCTAssertEqual(cutID, fork.id)
        XCTAssertEqual(transition, 1.5)
        XCTAssertEqual(try repository.loadCut(id: fork.id), fork)

        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        let restored = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first
        )
        guard case let .track(_, restoredCutID, restoredTransition) = restored.item.kind else {
            return XCTFail("expected track item")
        }
        XCTAssertNil(restoredCutID)
        XCTAssertNil(restoredTransition)
        XCTAssertNil(try repository.loadCut(id: fork.id))
    }

    func testUndoCleanupKeepsParentCutReferencedByForkDerivedID() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)
        let track = makeTrack(durationSeconds: 10)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)

        let parent = makeCut(inFrame: 100, outFrame: 900)
        try repository.insertCut(parent, trackID: track.id)
        try repository.addTrack(
            playlistID: playlist.id,
            trackID: track.id,
            cutID: parent.id,
            at: nil
        )
        let firstItemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )
        let fork = try repository.editCut(
            playlistID: playlist.id,
            itemID: firstItemID,
            original: parent,
            edited: makeCut(inFrame: 200, outFrame: 800),
            transitionOutSeconds: nil
        )
        try repository.addTrack(
            playlistID: playlist.id,
            trackID: track.id,
            cutID: parent.id,
            at: nil
        )

        // Undo of the second add removes its reference to `parent` while the
        // fork still derives from it; cleanup must not trip the cut FK.
        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        let entries = try repository.loadEntries(playlistID: playlist.id)
        XCTAssertEqual(entries.count, 1)
        guard case let .track(_, cutID, _) = entries[0].item.kind else {
            return XCTFail("expected track item")
        }
        XCTAssertEqual(cutID, fork.id)
        XCTAssertEqual(try repository.loadCut(id: fork.id), fork)
        XCTAssertEqual(try repository.loadCut(id: parent.id), parent)
    }

    // MARK: - 4. Target-duration overrun (brief)

    func testTargetDurationOverrunFlagged() {
        let playlist = makePlaylist()
        let firstSegment = makeItem(
            playlistID: playlist.id,
            position: 0,
            kind: .segment(id: UUID(), name: "Warmup", durationSeconds: 60, childIDs: [])
        )
        let secondSegment = makeItem(
            playlistID: playlist.id,
            position: 1,
            kind: .segment(id: UUID(), name: "Block", durationSeconds: 60, childIDs: [])
        )
        let vm = PlaylistBuilderViewModel(
            playlist: playlist,
            entries: [
                PlaylistEntry(item: firstSegment, track: nil),
                PlaylistEntry(item: secondSegment, track: nil)
            ],
            cuts: [:],
            analyses: [:]
        )
        vm.targetDurationSeconds = 90

        // Target duration sums resolved items, including segment silence.
        XCTAssertEqual(vm.computedDurationSeconds, 120, accuracy: 0.001)
        XCTAssertTrue(vm.hasOverrun)

        vm.targetDurationSeconds = 120
        XCTAssertFalse(vm.hasOverrun, "equal to target is not an overrun")

        vm.targetDurationSeconds = nil
        XCTAssertFalse(vm.hasOverrun)
    }

    // MARK: - 5. Segment population + undo

    func testSegmentPopulationAddsTrackToSegmentAndUndoRemovesIt() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)

        let track = makeTrack(durationSeconds: 10)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)

        let viewModel = try PlaylistBuilderViewModel(
            repository: repository,
            playlistID: playlist.id
        )
        try viewModel.addSegment(name: "Block", durationSeconds: 30)
        guard let segmentEntry = viewModel.topLevelEntries.first,
              case let .segment(segmentID, _, _, _) = segmentEntry.item.kind else {
            return XCTFail("expected a segment")
        }

        try viewModel.addTrack(track.id, toSegmentID: segmentID)

        // Segment is populated: its resolved program contains the track (not
        // only silence) and still sums to the authoritative duration.
        let filled = viewModel.program
        XCTAssertTrue(filled.contains { $0.trackID == track.id })
        XCTAssertFalse(filled.allSatisfy(\.isSilence))
        XCTAssertEqual(viewModel.computedDurationSeconds, 30, accuracy: 0.001)

        // Undo removes the population and leaves the empty segment's silence.
        XCTAssertTrue(try viewModel.undo())
        let afterUndo = viewModel.program
        XCTAssertFalse(afterUndo.contains { $0.trackID == track.id })
        XCTAssertTrue(afterUndo.allSatisfy(\.isSilence))
    }

    // MARK: - 6. Undo restores the latest playlist mutation

    func testUndoRestoresLatestMutation() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)

        let track = makeTrack(durationSeconds: 30)
        try repository.insertTrack(track)
        let playlist = makePlaylist(notes: "class notes")
        try repository.insertPlaylist(playlist)

        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        XCTAssertEqual(try repository.loadItems(playlistID: playlist.id).count, 2)

        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(try repository.loadItems(playlistID: playlist.id).count, 1)
        // Notes survive undo of an unrelated mutation.
        XCTAssertEqual(try repository.loadPlaylist(id: playlist.id)?.notes, "class notes")

        XCTAssertTrue(try repository.undo(playlistID: playlist.id))
        XCTAssertEqual(try repository.loadItems(playlistID: playlist.id).count, 0)

        XCTAssertFalse(try repository.undo(playlistID: playlist.id), "nothing left to undo")
    }

    // MARK: - 9. Draft coordination, click-away range, discard and destructive guards

    func testDraftCoordinatorCommitsAndSuppresses() {
        let coordinator = SongEditorDraftCoordinator()
        var detailCount = 0
        var rowCount = 0
        let rowID = UUID()
        coordinator.registerDetailCommit { detailCount += 1 }
        coordinator.register(id: rowID) { rowCount += 1 }

        coordinator.commitPendingEdits()
        XCTAssertEqual(detailCount, 1)
        XCTAssertEqual(rowCount, 1)

        coordinator.withSuppressedCommits {
            coordinator.commitPendingEdits()
        }
        XCTAssertEqual(detailCount, 1)
        XCTAssertEqual(rowCount, 1)

        coordinator.unregister(id: rowID)
        coordinator.commitPendingEdits()
        XCTAssertEqual(detailCount, 2)
        XCTAssertEqual(rowCount, 1)
    }

    func testCommitRangeUsesCapturedPendingRangeAfterCancel() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)
        let track = makeTrack(durationSeconds: 60)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        let itemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: itemID)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()

        viewModel.beginRangeDrag(at: 10)
        viewModel.updateRangeDrag(to: 20)
        let pending = try XCTUnwrap(viewModel.endRangeDrag())
        viewModel.cancelPendingRange()
        XCTAssertNil(viewModel.pendingRange)

        let created = try XCTUnwrap(try viewModel.commitRange(pending, tag: .build, note: "lift"))
        XCTAssertEqual(created.startSeconds, 10)
        XCTAssertEqual(created.endSeconds, 20)
        XCTAssertEqual(created.tag, .build)
        XCTAssertEqual(created.note, "lift")
        XCTAssertNil(viewModel.pendingRange)
        XCTAssertEqual(builder.sections(for: itemID), [created])
    }

    func testBuildGoLiveCoordinatorFlushesDraftsAndCancelsPendingRangeBeforeGoLive() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)
        let track = makeTrack(durationSeconds: 60)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        let itemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )
        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: itemID)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()

        let coordinator = SongEditorDraftCoordinator()
        var rowCommits = 0
        coordinator.registerDetailCommit {
            let persisted = builder.detail(for: itemID)
            if viewModel.titleOverride != (persisted.titleOverride ?? "")
                || viewModel.subtitle != persisted.subtitle
                || viewModel.brief != persisted.brief {
                try? viewModel.commitDetail()
            }
        }
        coordinator.register(id: UUID()) { rowCommits += 1 }

        viewModel.titleOverride = "Live title"
        viewModel.beginRangeDrag(at: 10)
        viewModel.updateRangeDrag(to: 20)
        XCTAssertNotNil(viewModel.endRangeDrag())
        XCTAssertNotNil(viewModel.pendingRange)

        var stateAtGoLive: (
            title: String?,
            pending: SongEditorViewModel.PendingRange?,
            rowCommits: Int,
            program: [ResolvedItem]
        )?
        let action = BuildGoLiveCoordinator(
            songEditor: viewModel,
            drafts: coordinator
        ) { program in
            stateAtGoLive = (
                builder.detail(for: itemID).titleOverride,
                viewModel.pendingRange,
                rowCommits,
                program
            )
        }
        let program = builder.program
        action.perform(program: program)

        let state = try XCTUnwrap(stateAtGoLive)
        XCTAssertEqual(state.title, "Live title")
        XCTAssertNil(state.pending)
        XCTAssertEqual(state.rowCommits, 1)
        XCTAssertEqual(state.program.count, program.count)
        XCTAssertNil(viewModel.pendingRange)
    }

    func testDirtyCutDestructiveGuardCoversBlockRemoval() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)
        let track = makeTrack(durationSeconds: 60)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)

        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        try builder.addSegment(name: "Block", durationSeconds: 60)
        let segmentID = try XCTUnwrap(builder.topLevelEntries.first?.item.id)
        try builder.addTrack(track.id, toSegmentID: segmentID)
        let childID = try XCTUnwrap(builder.children(of: segmentID).first?.item.id)
        builder.selectTrack(itemID: childID)

        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()
        let guardResult = BuildDestructiveGuard(builder: builder, songEditor: viewModel)

        XCTAssertTrue(guardResult.removalAffectsSelection([segmentID]))
        XCTAssertFalse(guardResult.removalAffectsSelection([UUID()]))
        XCTAssertFalse(guardResult.requiresDiscardBeforeRemoving([segmentID]))
        XCTAssertFalse(guardResult.requiresDiscardBeforeUndo())

        let cutEditor = try XCTUnwrap(viewModel.cutEditor)
        cutEditor.fadeInSeconds = 1
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        XCTAssertTrue(guardResult.requiresDiscardBeforeRemoving([segmentID]))
        XCTAssertFalse(guardResult.requiresDiscardBeforeRemoving([UUID()]))
        // The latest edit added the child track; undoing it removes the selected song.
        XCTAssertTrue(builder.undoWouldClearSelection())
        XCTAssertTrue(guardResult.requiresDiscardBeforeUndo())

        viewModel.discardCutChanges()
        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        XCTAssertFalse(guardResult.requiresDiscardBeforeRemoving([segmentID]))
        try builder.removeItem(id: segmentID)
        XCTAssertNil(builder.selectedTrackItemID)
        viewModel.reloadFromBuilder()
        XCTAssertNil(viewModel.selectedEntry)
    }

    func testUndoGuardOnlyPromptsWhenUndoRemovesSelectedSong() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)
        let track = makeTrack(durationSeconds: 60)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        let itemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )

        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: itemID)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()
        let cutEditor = try XCTUnwrap(viewModel.cutEditor)
        cutEditor.fadeInSeconds = 1
        let guardResult = BuildDestructiveGuard(builder: builder, songEditor: viewModel)

        // Latest edit is add_track; undoing it would remove the selected song.
        XCTAssertTrue(builder.undoWouldClearSelection())
        XCTAssertTrue(guardResult.requiresDiscardBeforeUndo())

        // A later detail edit's target snapshot still contains the song.
        viewModel.titleOverride = "Renamed"
        try viewModel.commitDetail()
        XCTAssertFalse(builder.undoWouldClearSelection())
        XCTAssertFalse(guardResult.requiresDiscardBeforeUndo())
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
    }

    func testTargetedDraftCommitsStayWithCapturedSong() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)
        let trackA = makeTrack(durationSeconds: 60, title: "A")
        let trackB = makeTrack(durationSeconds: 60, title: "B")
        try repository.insertTrack(trackA)
        try repository.insertTrack(trackB)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: trackA.id, at: nil)
        try repository.addTrack(playlistID: playlist.id, trackID: trackB.id, at: nil)
        let entries = try repository.loadEntries(playlistID: playlist.id)
        let idA = entries[0].item.id
        let idB = entries[1].item.id

        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        let viewModel = SongEditorViewModel(builder: builder)
        builder.selectTrack(itemID: idA)
        viewModel.reloadFromBuilder()

        viewModel.titleOverride = "A Draft"
        try viewModel.commitDetail(itemID: idA)
        XCTAssertEqual(builder.detail(for: idA).titleOverride, "A Draft")
        XCTAssertNil(builder.detail(for: idB).titleOverride)

        let sectionA = try builder.addSongSection(
            itemID: idA,
            startSeconds: 10,
            endSeconds: 20,
            tag: .low,
            note: "old"
        )

        // Selection moves to B; a stale detail commit for A must not write B.
        builder.selectTrack(itemID: idB)
        viewModel.reloadFromBuilder()
        viewModel.titleOverride = "B Draft"
        try viewModel.commitDetail(itemID: idA)
        XCTAssertNil(builder.detail(for: idB).titleOverride)
        XCTAssertEqual(builder.detail(for: idA).titleOverride, "A Draft")

        // A captured row callback still updates A, and stale errors do not
        // pollute B's lastError.
        try viewModel.updateSection(
            itemID: idA,
            id: sectionA.id,
            startSeconds: 15,
            endSeconds: 25,
            tag: .build,
            note: "new"
        )
        XCTAssertEqual(builder.sections(for: idA).first?.startSeconds, 15)
        XCTAssertEqual(builder.sections(for: idA).first?.endSeconds, 25)
        XCTAssertEqual(builder.sections(for: idA).first?.tag, .build)
        XCTAssertEqual(builder.sections(for: idA).first?.note, "new")
        XCTAssertTrue(builder.sections(for: idB).isEmpty)
        XCTAssertNil(viewModel.lastError)

        XCTAssertThrowsError(try viewModel.updateSection(
            itemID: idA,
            id: sectionA.id,
            startSeconds: 30,
            endSeconds: 25,
            tag: .build,
            note: "bad"
        ))
        XCTAssertNil(viewModel.lastError)
        XCTAssertEqual(builder.sections(for: idA).first?.startSeconds, 15)

        // Current-selection failures still surface on lastError.
        let sectionB = try XCTUnwrap(try viewModel.addCueAtPlayhead())
        XCTAssertThrowsError(try viewModel.updateSection(
            id: sectionB.id,
            startSeconds: 30,
            endSeconds: 25,
            tag: .build,
            note: "bad"
        ))
        XCTAssertNotNil(viewModel.lastError)
    }

    // MARK: - 8. Selection guard matches dirty cut

    func testSelectionGuardMatchesDirtyCut() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = BuildRepository(store: store, libraryRoot: root)

        let track = makeTrack(durationSeconds: 60)
        let otherTrack = makeTrack(durationSeconds: 40)
        try repository.insertTrack(track)
        try repository.insertTrack(otherTrack)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        let original = makeCut(inFrame: 0, outFrame: 60_000)
        try repository.insertCut(original, trackID: track.id)
        try repository.addTrack(
            playlistID: playlist.id,
            trackID: track.id,
            cutID: original.id,
            transitionOutSeconds: nil,
            at: nil
        )
        try repository.addTrack(
            playlistID: playlist.id,
            trackID: otherTrack.id,
            cutID: nil,
            transitionOutSeconds: nil,
            at: nil
        )

        let entries = try repository.loadEntries(playlistID: playlist.id)
        let selectedID = try XCTUnwrap(entries.first?.item.id)
        let otherID = try XCTUnwrap(entries.dropFirst().first?.item.id)

        let builder = try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        builder.selectTrack(itemID: selectedID)
        let viewModel = SongEditorViewModel(builder: builder)
        viewModel.reloadFromBuilder()

        XCTAssertFalse(viewModel.hasUnsavedCutChanges)
        XCTAssertTrue(viewModel.canChangeSelection(to: otherID))

        let cutEditor = try XCTUnwrap(viewModel.cutEditor)
        cutEditor.inFrame = 1_000
        XCTAssertTrue(viewModel.hasUnsavedCutChanges)
        XCTAssertFalse(viewModel.canChangeSelection(to: otherID))
        XCTAssertTrue(viewModel.canChangeSelection(to: selectedID))
    }

    // MARK: - 7. Failed analysis is rendered state, cleared by success

    func testAnalysisErrorKindRecordedAndClearedBySuccess() {
        let track = makeTrack(durationSeconds: 10)
        let viewModel = LibraryViewModel(rows: [LibraryViewModel.Row(track: track)])
        let secret = URL(fileURLWithPath: "/Users/fixture/Secret/track.mp3")

        viewModel.markAnalysisError(
            trackID: track.id,
            error: AnalysisError.unreadableFile(url: secret, reason: "boom")
        )
        XCTAssertEqual(viewModel.errorMessages[track.id], "AnalysisError")
        XCTAssertTrue(viewModel.analyzingTrackIDs.isEmpty)

        viewModel.applyAnalysis(
            trackID: track.id,
            analysis: makeAnalysis(
                track: track,
                bpmDetected: 120,
                bpmEffective: 120,
                state: .measured(confidence: .high)
            )
        )
        XCTAssertNil(viewModel.errorMessages[track.id], "success clears the stale error")
    }
}
