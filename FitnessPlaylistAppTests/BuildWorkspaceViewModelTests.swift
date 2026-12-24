import XCTest
import GRDB
@testable import FitnessPlaylistApp

@MainActor
final class BuildWorkspaceViewModelTests: XCTestCase {
    private let rate = 1_000.0

    private func makeTrack(durationSeconds: Double = 100) -> Track {
        let url = URL(fileURLWithPath: "/tmp/workspace-fixture-\(UUID().uuidString).wav")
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

    private func makeRepository() throws -> BuildRepository {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistWorkspace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return BuildRepository(store: store, libraryRoot: root)
    }

    private func seededWorkspace(
        in repository: BuildRepository
    ) throws -> (playlist: Playlist, topTrack: Track, topItemID: UUID) {
        let track = makeTrack(durationSeconds: 100)
        try repository.insertTrack(track)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        let itemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id).first?.item.id
        )
        return (playlist, track, itemID)
    }

    func testSelectTrackAndDefaults() throws {
        let repository = try makeRepository()
        let topTrack = makeTrack(durationSeconds: 100)
        let childTrack = makeTrack(durationSeconds: 80)
        try repository.insertTrack(topTrack)
        try repository.insertTrack(childTrack)
        let playlist = makePlaylist()
        try repository.insertPlaylist(playlist)
        try repository.addTrack(playlistID: playlist.id, trackID: topTrack.id, at: nil)
        try repository.addSegment(
            playlistID: playlist.id, name: "Block", durationSeconds: 120, at: nil
        )
        let entriesBefore = try repository.loadEntries(playlistID: playlist.id)
        let segmentID = try XCTUnwrap(entriesBefore.first { entry in
            if case .segment = entry.item.kind { return true }
            return false
        }?.item.id)
        try repository.addTrackToSegment(
            playlistID: playlist.id, segmentID: segmentID, trackID: childTrack.id
        )

        let viewModel = try PlaylistBuilderViewModel(
            repository: repository,
            playlistID: playlist.id
        )
        let entries = try repository.loadEntries(playlistID: playlist.id)
        let childItemID = try XCTUnwrap(viewModel.children(of: segmentID).first?.item.id)
        let topItemID = try XCTUnwrap(
            entries.first { entry in
                guard case .track = entry.item.kind else { return false }
                return entry.item.id != childItemID
            }?.item.id
        )

        viewModel.selectTrack(itemID: topItemID)
        XCTAssertEqual(viewModel.selectedTrackItemID, topItemID)
        XCTAssertEqual(viewModel.selectedTrackEntry?.item.id, topItemID)

        viewModel.selectTrack(itemID: childItemID)
        XCTAssertEqual(viewModel.selectedTrackItemID, childItemID)
        XCTAssertEqual(viewModel.selectedTrackEntry?.item.id, childItemID)
        XCTAssertEqual(viewModel.selectedTrackEntry?.track?.id, childTrack.id)

        viewModel.selectTrack(itemID: UUID())
        XCTAssertNil(viewModel.selectedTrackItemID)
        XCTAssertNil(viewModel.selectedTrackEntry)

        viewModel.selectTrack(itemID: topItemID)
        viewModel.selectTrack(itemID: nil)
        XCTAssertNil(viewModel.selectedTrackItemID)
        XCTAssertNil(viewModel.selectedTrackEntry)

        let defaultDetail = SongDetail(
            playlistItemID: topItemID,
            titleOverride: nil,
            subtitle: "",
            brief: ""
        )
        XCTAssertEqual(viewModel.detail(for: topItemID), defaultDetail)
        XCTAssertEqual(viewModel.sections(for: topItemID), [])
    }

    func testDetailAndSectionMutationsRefreshAndBumpRevision() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seededWorkspace(in: repository)
        let viewModel = try PlaylistBuilderViewModel(
            repository: repository,
            playlistID: playlist.id
        )
        viewModel.selectTrack(itemID: itemID)
        let initialRevision = viewModel.revision

        try viewModel.updateSongDetail(
            itemID: itemID,
            titleOverride: " Intro ",
            subtitle: "Warm-up",
            brief: "Light"
        )
        let storedDetail = viewModel.detail(for: itemID)
        XCTAssertEqual(storedDetail, SongDetail(
            playlistItemID: itemID,
            titleOverride: "Intro",
            subtitle: "Warm-up",
            brief: "Light"
        ))
        XCTAssertEqual(viewModel.songDetails[itemID], storedDetail)
        XCTAssertGreaterThan(viewModel.revision, initialRevision)
        let afterDetailRevision = viewModel.revision
        XCTAssertEqual(viewModel.selectedTrackItemID, itemID)

        let added = try viewModel.addSongSection(
            itemID: itemID,
            startSeconds: 10,
            endSeconds: 30,
            tag: .build,
            note: "build"
        )
        XCTAssertEqual(added.playlistItemID, itemID)
        XCTAssertEqual(added.startSeconds, 10)
        XCTAssertEqual(added.endSeconds, 30)
        XCTAssertEqual(viewModel.sections(for: itemID), [added])
        XCTAssertEqual(viewModel.songSections[itemID], [added])
        XCTAssertGreaterThan(viewModel.revision, afterDetailRevision)
        let afterAddRevision = viewModel.revision
        XCTAssertEqual(viewModel.selectedTrackItemID, itemID)

        try viewModel.updateSongSection(
            itemID: itemID,
            sectionID: added.id,
            startSeconds: 40,
            endSeconds: 60,
            tag: .drop,
            note: "drop"
        )
        let updatedSections = viewModel.sections(for: itemID)
        XCTAssertEqual(updatedSections.count, 1)
        XCTAssertEqual(updatedSections.first?.id, added.id)
        XCTAssertEqual(updatedSections.first?.startSeconds, 40)
        XCTAssertEqual(updatedSections.first?.endSeconds, 60)
        XCTAssertEqual(updatedSections.first?.tag, .drop)
        XCTAssertEqual(updatedSections.first?.note, "drop")
        XCTAssertGreaterThan(viewModel.revision, afterAddRevision)
        let afterUpdateRevision = viewModel.revision
        XCTAssertEqual(viewModel.selectedTrackItemID, itemID)

        try viewModel.deleteSongSection(itemID: itemID, sectionID: added.id)
        XCTAssertEqual(viewModel.sections(for: itemID), [])
        XCTAssertNil(viewModel.songSections[itemID])
        XCTAssertGreaterThan(viewModel.revision, afterUpdateRevision)
        XCTAssertEqual(viewModel.selectedTrackItemID, itemID)
    }

    func testUndoRefreshesSheet() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seededWorkspace(in: repository)
        let viewModel = try PlaylistBuilderViewModel(
            repository: repository,
            playlistID: playlist.id
        )

        let added = try viewModel.addSongSection(
            itemID: itemID,
            startSeconds: 5,
            endSeconds: 15,
            tag: .low,
            note: "low"
        )
        XCTAssertEqual(viewModel.sections(for: itemID), [added])
        let afterAddRevision = viewModel.revision

        XCTAssertTrue(try viewModel.undo())
        XCTAssertEqual(viewModel.sections(for: itemID), [])
        XCTAssertGreaterThan(viewModel.revision, afterAddRevision)

        try viewModel.updateSongDetail(
            itemID: itemID,
            titleOverride: "Title",
            subtitle: "Sub",
            brief: "Brief"
        )
        XCTAssertEqual(viewModel.detail(for: itemID).titleOverride, "Title")
        let afterDetailRevision = viewModel.revision

        XCTAssertTrue(try viewModel.undo())
        XCTAssertEqual(viewModel.detail(for: itemID), SongDetail(
            playlistItemID: itemID,
            titleOverride: nil,
            subtitle: "",
            brief: ""
        ))
        XCTAssertGreaterThan(viewModel.revision, afterDetailRevision)
    }

    func testRefreshClearsRemovedSelection() throws {
        let repository = try makeRepository()
        let (playlist, _, itemID) = try seededWorkspace(in: repository)
        let viewModel = try PlaylistBuilderViewModel(
            repository: repository,
            playlistID: playlist.id
        )
        let entry = try XCTUnwrap(viewModel.topLevelEntries.first)
        viewModel.selectTrack(itemID: itemID)
        XCTAssertEqual(viewModel.selectedTrackItemID, itemID)

        try viewModel.removeItem(id: itemID)
        try viewModel.refresh()
        XCTAssertNil(viewModel.selectedTrackItemID)
        XCTAssertNil(viewModel.selectedTrackEntry)
        XCTAssertNil(viewModel.makeCutEditorViewModel(for: entry))
    }

    func testRefreshPreservesSelectionAcrossReorder() throws {
        let repository = try makeRepository()
        let (playlist, _, firstItemID) = try seededWorkspace(in: repository)
        let secondTrack = makeTrack(durationSeconds: 90)
        try repository.insertTrack(secondTrack)
        try repository.addTrack(playlistID: playlist.id, trackID: secondTrack.id, at: nil)
        let secondItemID = try XCTUnwrap(
            try repository.loadEntries(playlistID: playlist.id)
                .first(where: { $0.item.id != firstItemID })?.item.id
        )

        let viewModel = try PlaylistBuilderViewModel(
            repository: repository,
            playlistID: playlist.id
        )
        viewModel.selectTrack(itemID: firstItemID)
        let beforeRevision = viewModel.revision

        try viewModel.moveItem(id: firstItemID, to: 1)
        try viewModel.refresh()
        XCTAssertEqual(viewModel.selectedTrackItemID, firstItemID)
        XCTAssertEqual(viewModel.selectedTrackEntry?.item.id, firstItemID)
        XCTAssertGreaterThan(viewModel.revision, beforeRevision)
        let idsInOrder = viewModel.topLevelEntries.map(\.item.id)
        XCTAssertEqual(idsInOrder, [secondItemID, firstItemID])
    }
}
