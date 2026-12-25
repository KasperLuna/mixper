import XCTest
import AVFoundation
@testable import FitnessPlaylistApp

@MainActor
final class EditPreviewControllerTests: XCTestCase {
    private let graphRate: Double = 48_000
    private let graphChannels: AVAudioChannelCount = 2

    // MARK: - Fake engine

    private final class FakePlaybackEngine: PlaybackControlling, VolumeControlling {
        var onInterruption: ((Interruption) -> Void)?
        var currentPositionSeconds: Double = 0
        var currentItemIndex: Int = 0
        var programDurationSeconds: Double = 0

        var playCount = 0
        var pauseCount = 0
        var loadedPrograms: [[ResolvedItem]] = []
        var loadStartIndices: [Int] = []
        var startAtCalls: [(itemIndex: Int, positionSeconds: Double)] = []
        var isPlaying = false
        var masterGainCalls: [Double] = []

        func load(program: [ResolvedItem], startAt index: Int) {
            loadedPrograms.append(program)
            loadStartIndices.append(index)
            currentItemIndex = index
            currentPositionSeconds = 0
            programDurationSeconds = program.reduce(0) { $0 + $1.durationSeconds }
        }

        func play() {
            playCount += 1
            isPlaying = true
        }

        func pause() {
            pauseCount += 1
            isPlaying = false
        }

        func duck(_ on: Bool) {}
        func setMasterGainDB(_ db: Double) { masterGainCalls.append(db) }

        func jumpToItem(_ index: Int) {
            currentItemIndex = index
            currentPositionSeconds = 0
        }

        func restartCurrentItem() {}

        func startAt(itemIndex: Int, positionSeconds: Double) {
            startAtCalls.append((itemIndex, positionSeconds))
            currentItemIndex = itemIndex
            currentPositionSeconds = positionSeconds
            isPlaying = false
        }
    }

    // MARK: - Fixtures

    private func makePlaylist(autoNormalize: Bool = true) -> Playlist {
        Playlist(
            id: UUID(),
            name: "Class",
            autoNormalize: autoNormalize,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func makeTrack(
        id: UUID = UUID(),
        durationSeconds: Double = 20,
        url: URL? = nil,
        sampleRate: Double = 48_000
    ) -> Track {
        let url = url ?? URL(fileURLWithPath: "/tmp/\(id.uuidString).wav")
        return Track(
            id: id,
            contentSHA256: id.uuidString,
            title: "Track \(id.uuidString.prefix(4))",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: Int64((durationSeconds * sampleRate).rounded()),
            sampleRate: sampleRate,
            channelCount: 2,
            storageMode: .reference(url),
            sourcePath: url,
            status: .present,
            missingSince: nil,
            importedAt: Date(timeIntervalSince1970: 0),
            bpmTag: nil
        )
    }

    private func makeEntry(
        playlistID: UUID,
        trackID: UUID,
        position: Int,
        role: PlaylistEntryRole = .main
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
            join: .crossfade1s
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

    private func makeLevel(
        playlistID: UUID,
        entryID: UUID,
        start: Double,
        end: Double,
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

    private func makeAnalysis(appliedGainDB: Double) -> AudioAnalysis {
        AudioAnalysis(
            contentSHA256: "hash",
            analyzerVersion: "test",
            bpmTag: nil,
            bpmDetected: nil,
            bpmEffective: nil,
            bpmState: .unmeasured,
            bpmLocked: false,
            octaveAmbiguous: false,
            integratedLUFS: -20,
            truePeakDBTP: -10,
            appliedGainDB: appliedGainDB,
            peakLimited: false,
            loudnessShortfallLU: nil
        )
    }

    private func buildProgram(
        playlist: Playlist,
        entries: [PlaylistEntry],
        tracks: [Track],
        edits: [PlaylistEdit] = [],
        analyses: [UUID: AudioAnalysis] = [:]
    ) -> PlaybackProgram {
        PlaybackProgramBuilder.build(
            playlist: playlist,
            entries: entries,
            tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
            segments: [:],
            cues: [],
            edits: edits,
            analyses: analyses,
            skipUnavailable: false
        )
    }

    // MARK: - Workspace environment

    private struct WorkspaceEnvironment {
        let store: LibraryStore
        let importer: Importer
        let libraryRepository: LibraryRepository
        let playlistRepository: PlaylistRepository
        let root: URL
    }

    private func makeWorkspaceEnvironment() throws -> WorkspaceEnvironment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EditPreview-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return WorkspaceEnvironment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            libraryRepository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlistRepository: PlaylistRepository(store: store),
            root: root
        )
    }

    private func writeWAV(seconds: Double, name: String, into environment: WorkspaceEnvironment) throws -> URL {
        let sampleRate = 48_000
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
            let value = sin(2 * Double.pi * 440 * Double(index) / Double(sampleRate)) * 12_000
            samples[index] = Int16(value.rounded())
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }

        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func importTrack(
        seconds: Double = 4,
        into environment: WorkspaceEnvironment
    ) throws -> Track {
        let url = try writeWAV(seconds: seconds, name: "track-\(UUID().uuidString).wav", into: environment)
        return try environment.importer.importFile(at: url, mode: .reference)
    }

    private func saveSnapshot(
        playlist: Playlist,
        entries: [PlaylistEntry],
        edits: [PlaylistEdit] = [],
        into environment: WorkspaceEnvironment
    ) throws {
        try environment.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: entries,
                cues: [],
                edits: edits,
                segmentsByTrack: [:]
            )
        )
    }

    private func makeViewModel(
        playlistID: UUID,
        environment: WorkspaceEnvironment,
        engine: FakePlaybackEngine
    ) -> PlaylistWorkspaceViewModel {
        PlaylistWorkspaceViewModel(
            playlistID: playlistID,
            store: environment.store,
            repository: environment.libraryRepository,
            playlistRepository: environment.playlistRepository,
            playbackEngine: engine
        )
    }

    private func insertAnalysis(
        _ analysis: AudioAnalysis,
        into environment: WorkspaceEnvironment
    ) throws {
        try environment.store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO audio_analysis (
                    content_sha256, analyzer_version, bpm_state,
                    applied_gain_db, true_peak_dbtp, integrated_lufs, analyzed_at
                ) VALUES (?, ?, 'unmeasured', ?, ?, ?, 1)
                """,
                arguments: [
                    analysis.contentSHA256,
                    analysis.analyzerVersion,
                    analysis.appliedGainDB,
                    analysis.truePeakDBTP,
                    analysis.integratedLUFS
                ]
            )
        }
    }

    private func insertPeaks(
        for track: Track,
        into environment: WorkspaceEnvironment
    ) throws {
        let data = WaveformPeaks.encode(
            minima: [Int16](repeating: -1000, count: 100),
            maxima: [Int16](repeating: 1000, count: 100)
        )
        try environment.store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO waveform_peaks (
                    content_sha256, resolved_peaks_per_second, channels,
                    encoding, data, generated_from_sha256
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_sha256, resolved_peaks_per_second) DO UPDATE SET
                    channels = excluded.channels,
                    encoding = excluded.encoding,
                    data = excluded.data,
                    generated_from_sha256 = excluded.generated_from_sha256
                """,
                arguments: [
                    track.contentSHA256,
                    WaveformPeaks.defaultPeaksPerSecond,
                    1,
                    WaveformPeaks.encoding,
                    data,
                    track.contentSHA256
                ]
            )
        }
    }

    // MARK: - Real engine fixture helpers

    private func writeRampWAV(
        at url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        frames: AVAudioFrameCount
    ) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            XCTFail("Could not allocate fixture buffer")
            return
        }
        buffer.frameLength = frames
        guard let channelData = buffer.floatChannelData else {
            XCTFail("Fixture buffer has no float channel data")
            return
        }
        for channel in 0..<Int(channels) {
            for frame in 0..<Int(frames) {
                channelData[channel][frame] = Float(frame) / Float(frames)
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
    }

    private func makeManualEngine() throws -> PlaybackEngine {
        let engine = PlaybackEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: graphRate, channels: graphChannels)!
        try engine.enableManualRendering(format: format, maximumFrameCount: 4096)
        return engine
    }

    @discardableResult
    private func render(_ engine: PlaybackEngine, frames: Int) throws -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: graphRate, channels: graphChannels)!
        guard let output = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(frames)
        ) else {
            XCTFail("Could not allocate output buffer")
            return AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1)!
        }
        output.frameLength = 0
        var rendered = 0
        while rendered < frames {
            let blockFrames = min(4096, frames - rendered)
            guard let block = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(blockFrames)
            ) else {
                XCTFail("Could not allocate render block")
                return output
            }
            let status = try engine.renderOffline(AVAudioFrameCount(blockFrames), to: block)
            XCTAssertEqual(status, .success)
            let produced = Int(block.frameLength)
            guard produced > 0 else { return output }
            for channel in 0..<Int(format.channelCount) {
                let destination = output.floatChannelData![channel].advanced(by: rendered)
                let source = block.floatChannelData![channel]
                destination.update(from: source, count: produced)
            }
            rendered += produced
        }
        output.frameLength = AVAudioFrameCount(rendered)
        return output
    }

    // MARK: - Tests

    func testPlayPreviewsSelectedEntryFromPlayheadAndStopsAtEnd() {
        let engine = FakePlaybackEngine()
        let controller = EditPreviewController(engine: engine)
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 20)
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let program = buildProgram(playlist: playlist, entries: [entry], tracks: [track])

        controller.load(program: program, entryID: entry.id, atEffectiveTime: 5)

        XCTAssertEqual(controller.duration, 20, accuracy: 1e-9)
        XCTAssertEqual(controller.effectivePosition, 5, accuracy: 1e-9)
        XCTAssertEqual(controller.sourcePosition, 5, accuracy: 1e-9)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(engine.loadedPrograms.last?.count, 1)
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 0)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 5, accuracy: 1e-9)
        XCTAssertEqual(engine.playCount, 0)

        controller.togglePlay()
        XCTAssertTrue(controller.isPlaying)
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(engine.currentPositionSeconds, 5, accuracy: 1e-9)

        engine.currentItemIndex = 0
        engine.currentPositionSeconds = 15
        controller.tickPosition()
        XCTAssertEqual(controller.effectivePosition, 15, accuracy: 1e-9)
        XCTAssertEqual(controller.sourcePosition, 15, accuracy: 1e-9)
        XCTAssertTrue(controller.isPlaying)

        engine.currentPositionSeconds = 20
        controller.tickPosition()

        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(controller.effectivePosition, 20, accuracy: 1e-9)
        XCTAssertEqual(controller.sourcePosition, 20, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
        XCTAssertEqual(engine.playCount, 1, "natural end must not restart playback")
    }

    func testPreviewVolumeClampsAndForwardsToEngine() {
        let engine = FakePlaybackEngine()
        let controller = EditPreviewController(engine: engine)
        controller.setVolume(-6)
        XCTAssertEqual(controller.volumeDB, -6, accuracy: 1e-9)
        XCTAssertEqual(engine.masterGainCalls.last ?? 0, -6, accuracy: 1e-9)
        controller.setVolume(5)
        XCTAssertEqual(controller.volumeDB, 0, accuracy: 1e-9)
        XCTAssertEqual(engine.masterGainCalls.last ?? -1, 0, accuracy: 1e-9)
        controller.setVolume(-100)
        XCTAssertEqual(controller.volumeDB, -40, accuracy: 1e-9)
        XCTAssertEqual(engine.masterGainCalls.last ?? 0, -40, accuracy: 1e-9)
    }

    func testEditPreviewLoadsJoinsAndAdvancesThroughNextEntry() {
        let engine = FakePlaybackEngine()
        let controller = EditPreviewController(engine: engine)
        let playlist = makePlaylist()
        let trackA = makeTrack(durationSeconds: 10)
        let trackB = makeTrack(durationSeconds: 10)
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        let program = buildProgram(
            playlist: playlist,
            entries: [entryA, entryB],
            tracks: [trackA, trackB]
        )

        controller.load(program: program, entryID: entryA.id, atEffectiveTime: 8)

        let loaded = engine.loadedPrograms.last ?? []
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded[0].transitionOutSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(loaded[1].fadeInSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(engine.loadStartIndices.last, 0)
        XCTAssertEqual(controller.duration, 10, accuracy: 1e-9)

        controller.togglePlay()
        XCTAssertEqual(engine.playCount, 1)

        // Crossfade overlap lands on incoming entry B at local offset 2.
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 2
        controller.tickPosition()

        XCTAssertTrue(controller.isPlaying)
        XCTAssertEqual(controller.currentEntryID, entryB.id)
        XCTAssertEqual(controller.effectivePosition, 2, accuracy: 1e-9)
        XCTAssertEqual(controller.sourcePosition, 2, accuracy: 1e-9)
        XCTAssertEqual(controller.duration, 10, accuracy: 1e-9)
        XCTAssertEqual(engine.playCount, 1, "following an entry must not restart playback")
    }

    func testSeekEffectiveMapsToSourceAndSnapsOutOfCut() {
        let engine = FakePlaybackEngine()
        let controller = EditPreviewController(engine: engine)
        let playlist = makePlaylist()
        let track = makeTrack(durationSeconds: 20)
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10)
        let program = buildProgram(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            edits: [cut]
        )

        controller.load(program: program, entryID: entry.id, atEffectiveTime: 0)
        XCTAssertEqual(controller.duration, 15, accuracy: 1e-9)
        XCTAssertEqual(engine.loadedPrograms.last?.count, 2)

        controller.seek(effectiveTime: 5)
        XCTAssertEqual(controller.effectivePosition, 5, accuracy: 1e-9)
        XCTAssertEqual(controller.sourcePosition, 10, accuracy: 1e-9, "cut start jumps to cut end")
        XCTAssertFalse(controller.sourcePosition > 5 && controller.sourcePosition < 10)
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 1)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 0, accuracy: 1e-9)

        controller.seek(effectiveTime: 12)
        XCTAssertEqual(controller.sourcePosition, 17, accuracy: 1e-9)
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 1)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 7, accuracy: 1e-9)

        controller.seek(effectiveTime: 2)
        XCTAssertEqual(controller.sourcePosition, 2, accuracy: 1e-9)
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 0)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 2, accuracy: 1e-9)

        // Source-time scrubbing into the cut also snaps to a playable edge.
        controller.seek(toSourceTime: 9)
        XCTAssertEqual(controller.sourcePosition, 10, accuracy: 1e-9)
        XCTAssertEqual(controller.effectivePosition, 5, accuracy: 1e-9)
        XCTAssertFalse(controller.sourcePosition > 5 && controller.sourcePosition < 10)
    }

    func testTogglePreviewPlaybackWithoutSelectionStartsFirstEntry() throws {
        let environment = try makeWorkspaceEnvironment()
        let trackA = try importTrack(seconds: 4, into: environment)
        let trackB = try importTrack(seconds: 2, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        try saveSnapshot(playlist: playlist, entries: [entryA, entryB], into: environment)

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        XCTAssertNil(viewModel.selectedEntryID)

        viewModel.toggleEditPreviewPlayback()

        XCTAssertEqual(viewModel.selectedEntryID, entryA.id)
        XCTAssertTrue(viewModel.editPreview.isPlaying)
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(engine.loadStartIndices.last, 0)
    }

    func testEditPreviewFollowsNextEntryWithoutRestartingEngine() throws {
        let environment = try makeWorkspaceEnvironment()
        let trackA = try importTrack(seconds: 4, into: environment)
        let trackB = try importTrack(seconds: 2, into: environment)
        try insertPeaks(for: trackA, into: environment)
        try insertPeaks(for: trackB, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        try saveSnapshot(playlist: playlist, entries: [entryA, entryB], into: environment)

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        viewModel.selectEntry(id: entryA.id)
        viewModel.toggleEditPreviewPlayback()
        XCTAssertTrue(viewModel.editPreview.isPlaying)
        let loadCount = engine.loadedPrograms.count
        let playCount = engine.playCount

        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 0.5
        viewModel.editPreview.tickPosition()

        XCTAssertEqual(viewModel.selectedEntryID, entryB.id)
        XCTAssertEqual(viewModel.waveformEditor.track?.id, trackB.id)
        XCTAssertEqual(viewModel.waveformEditor.playheadSourceSeconds, 0.5, accuracy: 0.05)
        XCTAssertEqual(engine.loadedPrograms.count, loadCount)
        XCTAssertEqual(engine.playCount, playCount)
    }

    func testSelectedEntryChangeLoadsPausedAtZero() throws {
        let environment = try makeWorkspaceEnvironment()
        let trackA = try importTrack(seconds: 4, into: environment)
        let trackB = try importTrack(seconds: 2, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        try saveSnapshot(playlist: playlist, entries: [entryA, entryB], into: environment)

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        XCTAssertEqual(viewModel.editPreview.duration, 0, accuracy: 1e-9)

        viewModel.selectEntry(id: entryA.id)
        XCTAssertEqual(viewModel.editPreview.duration, 4, accuracy: 0.01)
        XCTAssertEqual(viewModel.editPreview.effectivePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.sourcePosition, 0, accuracy: 1e-9)
        XCTAssertFalse(viewModel.editPreview.isPlaying)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(engine.playCount, 0)
        XCTAssertEqual(engine.loadedPrograms.last?.count, 2)
        XCTAssertEqual(engine.loadStartIndices.last, 0)

        viewModel.editPreview.togglePlay()
        XCTAssertTrue(viewModel.editPreview.isPlaying)
        XCTAssertEqual(engine.playCount, 1)

        viewModel.selectEntry(id: entryB.id)

        XCTAssertEqual(viewModel.selectedEntryID, entryB.id)
        XCTAssertFalse(viewModel.editPreview.isPlaying)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(viewModel.editPreview.effectivePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.sourcePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.duration, 2, accuracy: 0.01)
        XCTAssertEqual(engine.playCount, 1, "selection change must never autoplay")
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
        XCTAssertEqual(engine.loadedPrograms.last?.count, 2)
        XCTAssertEqual(engine.loadStartIndices.last, 1)
    }

    func testLeavingEditModePausesPreview() throws {
        let environment = try makeWorkspaceEnvironment()
        let track = try importTrack(seconds: 4, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try saveSnapshot(playlist: playlist, entries: [entry], into: environment)

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        viewModel.selectEntry(id: entry.id)
        viewModel.editPreview.seek(effectiveTime: 1)
        viewModel.editPreview.togglePlay()
        XCTAssertTrue(viewModel.editPreview.isPlaying)

        viewModel.mode = .live

        XCTAssertFalse(viewModel.editPreview.isPlaying)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertGreaterThanOrEqual(engine.pauseCount, 1)
        XCTAssertEqual(viewModel.selectedEntryID, entry.id)
        XCTAssertEqual(viewModel.editPreview.effectivePosition, 1, accuracy: 0.01)
    }

    func testWaveformClickSetsPreviewPlayheadAndPlayStartsThere() throws {
        let environment = try makeWorkspaceEnvironment()
        let track = try importTrack(seconds: 20, into: environment)
        try insertPeaks(for: track, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10)
        try saveSnapshot(
            playlist: playlist,
            entries: [entry],
            edits: [cut],
            into: environment
        )

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        viewModel.selectEntry(id: entry.id)
        XCTAssertTrue(viewModel.isWaveformReady)

        // 0.375 * 20 s = 7.5 s, the midpoint of the 5...10 s cut: tie snaps forward to 10 s.
        viewModel.waveformEditor.pointerDown(atNormalizedX: 0.375)
        viewModel.waveformEditor.pointerUp(atNormalizedX: 0.375)

        XCTAssertEqual(viewModel.playheadSourceSeconds, 10, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.sourcePosition, 10, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.effectivePosition, 5, accuracy: 1e-9)
        XCTAssertEqual(engine.playCount, 0, "moving the waveform playhead must not autoplay")

        viewModel.editPreview.togglePlay()

        XCTAssertTrue(viewModel.editPreview.isPlaying)
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 1)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(engine.currentPositionSeconds, 0, accuracy: 1e-9)
    }

    func testWaveformClickAndSelectionDragSeekOnceAndNeverReplayWhilePlaying() throws {
        let environment = try makeWorkspaceEnvironment()
        let track = try importTrack(seconds: 20, into: environment)
        try insertPeaks(for: track, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        try saveSnapshot(playlist: playlist, entries: [entry], into: environment)

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        viewModel.selectEntry(id: entry.id)
        viewModel.editPreview.togglePlay()
        XCTAssertTrue(viewModel.editPreview.isPlaying)
        engine.startAtCalls.removeAll()

        // A click commits one seek and keeps playing from there.
        viewModel.waveformEditor.pointerDown(atNormalizedX: 0.5)
        viewModel.waveformEditor.pointerUp(atNormalizedX: 0.5)
        XCTAssertEqual(engine.startAtCalls.count, 1)
        XCTAssertEqual(engine.startAtCalls.last?.itemIndex, 0)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 10, accuracy: 0.001)
        XCTAssertTrue(viewModel.editPreview.isPlaying)

        // A selection drag must not seek or restart playback.
        engine.startAtCalls.removeAll()
        viewModel.waveformEditor.pointerDown(atNormalizedX: 0.2)
        viewModel.waveformEditor.pointerMove(toNormalizedX: 0.6)
        viewModel.waveformEditor.pointerUp(atNormalizedX: 0.6)
        XCTAssertEqual(engine.startAtCalls.count, 0, "selection drag must not restart audio")
        XCTAssertNotNil(viewModel.waveformEditor.selection)

        // A small drag (< 2 s) is a click and seeks once at release.
        engine.startAtCalls.removeAll()
        viewModel.waveformEditor.pointerDown(atNormalizedX: 0.2)
        viewModel.waveformEditor.pointerMove(toNormalizedX: 0.201)
        viewModel.waveformEditor.pointerUp(atNormalizedX: 0.201)
        XCTAssertEqual(engine.startAtCalls.count, 1)
        XCTAssertEqual(engine.startAtCalls.last?.positionSeconds ?? -1, 4.02, accuracy: 0.001)
    }

    func testPreviewTickUpdatesWaveformPlayhead() throws {
        let environment = try makeWorkspaceEnvironment()
        let track = try importTrack(seconds: 20, into: environment)
        try insertPeaks(for: track, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 5, end: 10)
        try saveSnapshot(
            playlist: playlist,
            entries: [entry],
            edits: [cut],
            into: environment
        )

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        viewModel.selectEntry(id: entry.id)
        viewModel.editPreview.togglePlay()
        XCTAssertTrue(viewModel.editPreview.isPlaying)

        // 2 s into the second chunk: effective 7 s, source 12 s.
        engine.currentItemIndex = 1
        engine.currentPositionSeconds = 2
        let startAtCount = engine.startAtCalls.count
        viewModel.editPreview.tickPosition()

        XCTAssertEqual(viewModel.editPreview.effectivePosition, 7, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.sourcePosition, 12, accuracy: 1e-9)
        XCTAssertEqual(viewModel.playheadSourceSeconds, 12, accuracy: 1e-9)
        XCTAssertEqual(viewModel.waveformEditor.playheadSourceSeconds, 12, accuracy: 1e-9)
        XCTAssertEqual(engine.startAtCalls.count, startAtCount, "preview-to-waveform sync must not feed back")
        XCTAssertTrue(viewModel.editPreview.isPlaying)
    }

    func testPreviewProgramUsesAutoNormalizeAndLevelGains() throws {
        let environment = try makeWorkspaceEnvironment()
        let track = try importTrack(seconds: 4, into: environment)
        var analysis = makeAnalysis(appliedGainDB: -6)
        analysis.contentSHA256 = track.contentSHA256
        try insertAnalysis(analysis, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let level = makeLevel(
            playlistID: playlist.id,
            entryID: entry.id,
            start: 1,
            end: 2,
            gainDB: 3
        )
        try saveSnapshot(
            playlist: playlist,
            entries: [entry],
            edits: [level],
            into: environment
        )

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        viewModel.selectEntry(id: entry.id)

        let normalizedChunks = engine.loadedPrograms.last ?? []
        XCTAssertEqual(normalizedChunks.count, 3)
        XCTAssertEqual(normalizedChunks.map(\.gainDB), [-6, -3, -6])
        XCTAssertEqual(normalizedChunks.map(\.durationSeconds)[0], 1, accuracy: 0.01)
        XCTAssertEqual(normalizedChunks.map(\.durationSeconds)[1], 1, accuracy: 0.01)
        XCTAssertEqual(normalizedChunks.map(\.durationSeconds)[2], 2, accuracy: 0.01)

        XCTAssertTrue(viewModel.setAutoNormalize(false))

        let unnormalizedChunks = engine.loadedPrograms.last ?? []
        XCTAssertEqual(unnormalizedChunks.map(\.gainDB), [0, 3, 0])
    }

    func testPositionAdvancesThroughCutChunksWithoutPlayingCutFrames() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EditPreviewEngine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ramp.wav")
        try writeRampWAV(at: url, sampleRate: 48_000, channels: 2, frames: 4_800)

        let playlist = makePlaylist()
        let track = makeTrack(
            durationSeconds: 0.1,
            url: url
        )
        let entry = makeEntry(playlistID: playlist.id, trackID: track.id, position: 0)
        let cut = makeCut(playlistID: playlist.id, entryID: entry.id, start: 0.02, end: 0.04)
        let program = buildProgram(
            playlist: playlist,
            entries: [entry],
            tracks: [track],
            edits: [cut]
        )
        XCTAssertEqual(program.items.count, 2)
        XCTAssertEqual(program.items[0].inFrame, 0)
        XCTAssertEqual(program.items[0].outFrame, 960)
        XCTAssertEqual(program.items[1].inFrame, 1_920)
        XCTAssertEqual(program.items[1].outFrame, 4_800)

        let engine = try makeManualEngine()
        let controller = EditPreviewController(engine: engine)
        controller.load(program: program, entryID: entry.id, atEffectiveTime: 0)
        XCTAssertEqual(controller.duration, 0.08, accuracy: 1e-9)

        controller.togglePlay()
        XCTAssertTrue(controller.isPlaying)

        let output = try render(engine, frames: 1_440)
        controller.tickPosition()

        XCTAssertEqual(controller.effectivePosition, 0.03, accuracy: 0.002)
        XCTAssertEqual(controller.sourcePosition, 0.05, accuracy: 0.002)
        XCTAssertFalse(controller.sourcePosition > 0.02 && controller.sourcePosition < 0.04)

        let samples = output.floatChannelData![0]
        XCTAssertEqual(Double(samples[0]), 0, accuracy: 0.01)
        XCTAssertEqual(Double(samples[959]), 959.0 / 4_800.0, accuracy: 0.01)
        XCTAssertEqual(
            Double(samples[960]),
            1_920.0 / 4_800.0,
            accuracy: 0.01,
            "cut frames 960..<1920 must not be played"
        )
        controller.pause()
    }

    func testPreviousNextSelectionDoesNotStartPlayback() throws {
        let environment = try makeWorkspaceEnvironment()
        let trackA = try importTrack(seconds: 3, into: environment)
        let trackB = try importTrack(seconds: 4, into: environment)
        let trackC = try importTrack(seconds: 5, into: environment)
        let playlist = try environment.playlistRepository.createPlaylist(name: "Class")
        let entryA = makeEntry(playlistID: playlist.id, trackID: trackA.id, position: 0)
        let entryB = makeEntry(playlistID: playlist.id, trackID: trackB.id, position: 1)
        let entryC = makeEntry(playlistID: playlist.id, trackID: trackC.id, position: 2)
        try saveSnapshot(
            playlist: playlist,
            entries: [entryA, entryB, entryC],
            into: environment
        )

        let engine = FakePlaybackEngine()
        let viewModel = makeViewModel(playlistID: playlist.id, environment: environment, engine: engine)
        viewModel.selectEntry(id: entryB.id)
        viewModel.editPreview.togglePlay()
        XCTAssertTrue(viewModel.editPreview.isPlaying)
        XCTAssertEqual(engine.playCount, 1)

        viewModel.selectNextEntry()

        XCTAssertEqual(viewModel.selectedEntryID, entryC.id)
        XCTAssertFalse(viewModel.editPreview.isPlaying)
        XCTAssertEqual(viewModel.editPreview.effectivePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.sourcePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.duration, 5, accuracy: 0.01)
        XCTAssertEqual(engine.playCount, 1, "Next selects without playing")
        XCTAssertFalse(engine.isPlaying)

        viewModel.selectPreviousEntry()

        XCTAssertEqual(viewModel.selectedEntryID, entryB.id)
        XCTAssertFalse(viewModel.editPreview.isPlaying)
        XCTAssertEqual(viewModel.editPreview.effectivePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.sourcePosition, 0, accuracy: 1e-9)
        XCTAssertEqual(viewModel.editPreview.duration, 4, accuracy: 0.01)
        XCTAssertEqual(engine.playCount, 1, "Previous selects without playing")
        XCTAssertFalse(engine.isPlaying)
    }
}
