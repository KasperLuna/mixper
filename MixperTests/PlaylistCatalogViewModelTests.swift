import XCTest
@testable import Mixper

@MainActor
final class PlaylistCatalogViewModelTests: XCTestCase {
    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let libraryRepository: LibraryRepository
        let playlistRepository: PlaylistRepository
        let root: URL
        let libraryRoot: URL
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixperCatalog-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            libraryRepository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlistRepository: PlaylistRepository(store: store),
            root: root,
            libraryRoot: libraryRoot
        )
    }

    private func writeWAV(
        seconds: Double,
        frequency: Double = 440,
        name: String,
        into environment: Environment
    ) throws -> URL {
        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sampleRate = 44_100
        let frames = Int((Double(sampleRate) * seconds).rounded())
        let dataSize = frames * 2
        var data = Data(capacity: 44 + dataSize)

        func appendLE32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        appendLE32(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))
        appendLE16(2)
        appendLE16(16)
        data.append(contentsOf: Array("data".utf8))
        appendLE32(UInt32(dataSize))

        var samples = [Int16](repeating: 0, count: frames)
        for index in 0..<frames {
            let value = sin(2 * Double.pi * frequency * Double(index) / Double(sampleRate)) * 12_000
            samples[index] = Int16(value.rounded())
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }

        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func importTrack(
        seconds: Double = 4,
        frequency: Double = 440,
        name: String = "track.wav",
        into environment: Environment
    ) throws -> Track {
        let source = try writeWAV(
            seconds: seconds,
            frequency: frequency,
            name: name,
            into: environment
        )
        return try environment.importer.importFile(at: source, mode: .reference)
    }

    private func duration(of track: Track) -> Double {
        Double(track.durationFrames) / track.sampleRate
    }

    private func makeViewModel(_ environment: Environment) -> PlaylistCatalogViewModel {
        PlaylistCatalogViewModel(
            store: environment.store,
            repository: environment.libraryRepository,
            playlistRepository: environment.playlistRepository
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

    // MARK: - Tests

    func testCreatePlaylistStaysInPlaceAndNewestFirst() throws {
        let env = try makeEnvironment()
        let older = try env.playlistRepository.createPlaylist(name: "Older")
        Thread.sleep(forTimeInterval: 0.01)
        let vm = makeViewModel(env)
        var opened: [UUID] = []
        vm.onOpenPlaylist = { opened.append($0) }

        let newest = vm.createPlaylist()

        XCTAssertEqual(opened, [], "creating a Playlist must not navigate")
        XCTAssertEqual(vm.cards.first?.id, newest)
        XCTAssertTrue(vm.cards.map(\.id).contains(older.id))
        XCTAssertEqual(vm.cards.first?.playlist.name, "New Playlist")
        let snapshot = try env.playlistRepository.loadSnapshot(playlistID: newest)
        XCTAssertTrue(snapshot.playlist.autoNormalize)
        XCTAssertTrue(snapshot.entries.isEmpty)
    }

    func testRenameIgnoresBlankNameAndKeepsExisting() throws {
        let env = try makeEnvironment()
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let vm = makeViewModel(env)
        vm.rename(playlistID: playlist.id, to: "  ")
        XCTAssertEqual(try env.playlistRepository.loadPlaylist(id: playlist.id)?.name, "Class")
    }

    func testCardDurationUsesEffectiveMainMinusCrossfadeAndExcludesWalk() throws {
        let env = try makeEnvironment()
        let trackA = try importTrack(seconds: 4, frequency: 220, name: "a.wav", into: env)
        let trackB = try importTrack(seconds: 5, frequency: 330, name: "b.wav", into: env)
        let trackC = try importTrack(seconds: 6, frequency: 440, name: "c.wav", into: env)

        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: trackA.id, role: .walkIn, position: 0)
        let main1 = makeEntry(playlistID: playlist.id, trackID: trackB.id, role: .main, position: 1)
        let main2 = makeEntry(playlistID: playlist.id, trackID: trackC.id, role: .main, position: 2)
        let main3 = makeEntry(playlistID: playlist.id, trackID: trackB.id, role: .main, position: 3)
        let walkOut = makeEntry(playlistID: playlist.id, trackID: trackC.id, role: .walkOut, position: 4)
        let cut = PlaylistEdit(
            id: UUID(),
            playlistID: playlist.id,
            entryID: main2.id,
            kind: .hardCut,
            startSeconds: 1,
            endSeconds: 2,
            gainDB: 0
        )
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [walkIn, main1, main2, main3, walkOut],
                cues: [],
                edits: [cut],
                segmentsByTrack: [:]
            )
        )

        let vm = makeViewModel(env)
        let card = try XCTUnwrap(vm.cards.first { $0.id == playlist.id })

        let expected = duration(of: trackB)
            + (duration(of: trackC) - 1)
            + duration(of: trackB)
            - 2
        XCTAssertEqual(card.duration, expected, accuracy: 1e-6)
        XCTAssertEqual(card.entryCount, 5)
    }

    func testCardCautionWhenTombstone() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 4, frequency: 440, name: "tombstone.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let main = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 0)
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [main],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )
        let healthy = try env.playlistRepository.createPlaylist(name: "Healthy")
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: healthy,
                entries: [makeEntry(playlistID: healthy.id, trackID: track.id, role: .main, position: 0)],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        var vm = makeViewModel(env)
        XCTAssertFalse(try XCTUnwrap(vm.cards.first { $0.id == playlist.id }).hasUnavailable)
        XCTAssertFalse(try XCTUnwrap(vm.cards.first { $0.id == healthy.id }).hasUnavailable)

        try env.libraryRepository.markTrackDeleted(id: track.id)
        vm = makeViewModel(env)

        let tombstoned = try XCTUnwrap(vm.cards.first { $0.id == playlist.id })
        XCTAssertTrue(tombstoned.hasUnavailable)
        XCTAssertEqual(tombstoned.duration, 0, accuracy: 1e-9)
        XCTAssertEqual(tombstoned.coverTrackIDs, [track.id])
        XCTAssertEqual(tombstoned.entryCount, 1)

        let stillHealthy = try XCTUnwrap(vm.cards.first { $0.id == healthy.id })
        XCTAssertTrue(stillHealthy.hasUnavailable)
        XCTAssertEqual(stillHealthy.duration, 0, accuracy: 1e-9)
    }

    func testAddTracksAppendsMainInOrder() throws {
        let env = try makeEnvironment()
        let existing = try importTrack(seconds: 3, frequency: 220, name: "existing.wav", into: env)
        let trackA = try importTrack(seconds: 3, frequency: 330, name: "a.wav", into: env)
        let trackB = try importTrack(seconds: 3, frequency: 440, name: "b.wav", into: env)
        let trackC = try importTrack(seconds: 3, frequency: 550, name: "c.wav", into: env)

        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: existing.id, role: .walkIn, position: 0)
        let existingMain = makeEntry(playlistID: playlist.id, trackID: existing.id, role: .main, position: 1)
        let walkOut = makeEntry(playlistID: playlist.id, trackID: existing.id, role: .walkOut, position: 2)
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [walkIn, existingMain, walkOut],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        let vm = makeViewModel(env)
        vm.addTracks(trackIDs: [trackA.id, trackB.id], to: playlist.id)

        var loaded = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(loaded.entries.map(\.role), [.walkIn, .main, .main, .main, .walkOut])
        XCTAssertEqual(
            loaded.entries.filter { $0.role == .main }.map(\.trackID),
            [existing.id, trackA.id, trackB.id]
        )
        XCTAssertEqual(loaded.entries.map(\.position), [0, 1, 2, 3, 4])
        XCTAssertEqual(loaded.entries[2].join, .crossfade1s)
        XCTAssertEqual(loaded.entries[3].join, .crossfade1s)
        XCTAssertEqual(vm.cards.first { $0.id == playlist.id }?.entryCount, 5)

        vm.addTracks(trackIDs: [trackC.id], to: playlist.id)

        loaded = try env.playlistRepository.loadSnapshot(playlistID: playlist.id)
        XCTAssertEqual(loaded.entries.map(\.role), [.walkIn, .main, .main, .main, .main, .walkOut])
        XCTAssertEqual(
            loaded.entries.filter { $0.role == .main }.map(\.trackID),
            [existing.id, trackA.id, trackB.id, trackC.id]
        )
        XCTAssertEqual(loaded.entries.map(\.position), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(loaded.entries[4].join, .crossfade1s)
    }

    func testRenameDuplicateDeletePersist() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 3, frequency: 440, name: "track.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Spin")
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        let vm = makeViewModel(env)
        vm.rename(playlistID: playlist.id, to: "Spin Class")
        XCTAssertEqual(try env.playlistRepository.loadPlaylist(id: playlist.id)?.name, "Spin Class")
        XCTAssertEqual(vm.cards.first?.playlist.name, "Spin Class")

        vm.setAutoNormalize(playlistID: playlist.id, enabled: false)
        XCTAssertEqual(try env.playlistRepository.loadPlaylist(id: playlist.id)?.autoNormalize, false)
        XCTAssertEqual(vm.cards.first?.playlist.autoNormalize, false)
        vm.setAutoNormalize(playlistID: playlist.id, enabled: true)
        XCTAssertEqual(try env.playlistRepository.loadPlaylist(id: playlist.id)?.autoNormalize, true)

        vm.duplicate(playlistID: playlist.id)
        XCTAssertEqual(vm.cards.count, 2)
        let copy = try XCTUnwrap(vm.cards.first { $0.id != playlist.id })
        XCTAssertEqual(copy.playlist.name, "Spin Class Copy")
        XCTAssertEqual(copy.entryCount, 1)
        XCTAssertEqual(copy.coverTrackIDs, [track.id])
        let copySnapshot = try env.playlistRepository.loadSnapshot(playlistID: copy.id)
        XCTAssertEqual(copySnapshot.entries.map(\.trackID), [track.id])

        vm.delete(playlistID: copy.id)
        XCTAssertEqual(vm.pendingDeletion?.id, copy.id)
        XCTAssertNotNil(try env.playlistRepository.loadPlaylist(id: copy.id))
        XCTAssertEqual(vm.cards.count, 2)

        vm.confirmDelete()
        XCTAssertNil(vm.pendingDeletion)
        XCTAssertNil(try env.playlistRepository.loadPlaylist(id: copy.id))
        XCTAssertEqual(try env.playlistRepository.loadPlaylists().map(\.id), [playlist.id])
        XCTAssertEqual(vm.cards.map(\.id), [playlist.id])

        vm.delete(playlistID: playlist.id)
        vm.cancelDelete()
        XCTAssertNil(vm.pendingDeletion)
        XCTAssertNotNil(try env.playlistRepository.loadPlaylist(id: playlist.id))
    }

    func testDeletePlaylistDoesNotDeleteTracks() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 3, frequency: 440, name: "keep.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Class")
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        let vm = makeViewModel(env)
        vm.delete(playlistID: playlist.id)
        vm.confirmDelete()

        XCTAssertTrue(try env.playlistRepository.loadPlaylists().isEmpty)
        XCTAssertEqual(try env.libraryRepository.loadTracks().map(\.id), [track.id])
        XCTAssertEqual(try env.libraryRepository.loadTrack(id: track.id)?.status, .present)
        XCTAssertTrue(TrackFileAccess.canReveal(try XCTUnwrap(try env.libraryRepository.loadTrack(id: track.id))))
    }

    func testCoverUsesFirstFourMainTracks() throws {
        let env = try makeEnvironment()
        let walkInTrack = try importTrack(seconds: 1, frequency: 200, name: "walkin.wav", into: env)
        let walkOutTrack = try importTrack(seconds: 1, frequency: 210, name: "walkout.wav", into: env)
        let mains = try (0..<5).map { index in
            try importTrack(
                seconds: 1,
                frequency: Double(300 + index * 20),
                name: "main\(index).wav",
                into: env
            )
        }

        let playlist = try env.playlistRepository.createPlaylist(name: "Cover")
        var entries: [PlaylistEntry] = [
            makeEntry(playlistID: playlist.id, trackID: walkInTrack.id, role: .walkIn, position: 0)
        ]
        entries += mains.enumerated().map { index, track in
            makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: index + 1)
        }
        entries.append(
            makeEntry(playlistID: playlist.id, trackID: walkOutTrack.id, role: .walkOut, position: 6)
        )
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: entries,
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        let short = try env.playlistRepository.createPlaylist(name: "Short")
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: short,
                entries: [
                    makeEntry(playlistID: short.id, trackID: mains[0].id, position: 0),
                    makeEntry(playlistID: short.id, trackID: mains[1].id, position: 1)
                ],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        let vm = makeViewModel(env)
        let card = try XCTUnwrap(vm.cards.first { $0.id == playlist.id })
        XCTAssertEqual(card.coverTrackIDs, mains.prefix(4).map(\.id))
        XCTAssertEqual(card.entryCount, 7)

        let shortCard = try XCTUnwrap(vm.cards.first { $0.id == short.id })
        XCTAssertEqual(shortCard.coverTrackIDs, [mains[0].id, mains[1].id])
    }

    func testCardHasPlayableMainEntryFalseForWalkInOnly() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 3, frequency: 440, name: "walkin.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Walk-in Only")
        let walkIn = makeEntry(playlistID: playlist.id, trackID: track.id, role: .walkIn, position: 0)
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [walkIn],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        let vm = makeViewModel(env)
        let card = try XCTUnwrap(vm.cards.first { $0.id == playlist.id })
        XCTAssertFalse(card.hasPlayableMainEntry)
    }

    func testCardHasPlayableMainEntryTrueWhenMainTrackPresent() throws {
        let env = try makeEnvironment()
        let track = try importTrack(seconds: 3, frequency: 440, name: "main.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Main")
        let main = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 0)
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [main],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )

        let vm = makeViewModel(env)
        let card = try XCTUnwrap(vm.cards.first { $0.id == playlist.id })
        XCTAssertTrue(card.hasPlayableMainEntry)
    }

    func testCardHasPlayableMainEntryFalseWhenMainTrackUnavailable() throws {
        let env = try makeEnvironment()
        let mainTrack = try importTrack(seconds: 3, frequency: 440, name: "main.wav", into: env)
        let walkInTrack = try importTrack(seconds: 3, frequency: 550, name: "walkin.wav", into: env)
        let playlist = try env.playlistRepository.createPlaylist(name: "Deleted Main")
        let main = makeEntry(playlistID: playlist.id, trackID: mainTrack.id, role: .main, position: 0)
        let walkIn = makeEntry(playlistID: playlist.id, trackID: walkInTrack.id, role: .walkIn, position: 1)
        try env.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [main, walkIn],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )
        try env.libraryRepository.markTrackDeleted(id: mainTrack.id)

        let vm = makeViewModel(env)
        let card = try XCTUnwrap(vm.cards.first { $0.id == playlist.id })
        XCTAssertTrue(card.hasUnavailable)
        XCTAssertFalse(card.hasPlayableMainEntry)
    }
}
