import XCTest
import Foundation
import AVFoundation
import GRDB
@testable import FitnessPlaylistApp

/// Task 13 acceptance drills.
///
/// **BUILD DEFERRED (Linux host, no Xcode/xcodebuild).** These tests are
/// authored here but were NOT executed in the authoring environment; the
/// automated half of acceptance runs at the Mac step
/// (`xcodebuild test -scheme FitnessPlaylistApp -destination 'platform=macOS'`).
/// The two instructor calibration sessions are manual runbooks in
/// `docs/acceptance-checklist.md` and are NOT YET EXECUTED. Do not read a green
/// run of this file as acceptance: the BPM-ground-truth and live-rehearsal gates
/// are the other half.
///
/// Coverage note — the corrupt-ingest fuzz corpus the brief mentions is already
/// owned by `IngestTests`:
/// - `IngestTests.testTruncatedFileIsNamedErrorNotCrash` (partial MP3 → named
///   `.undecodable`, never a crash)
/// - `IngestTests.testGarbageHeadersOnlyProduceUndecodable` (8 random-byte files
///   with a fake MP3 header → all named, zero tracks inserted)
/// The device-switch drill is likewise already owned by
/// `RecoveryTests.testDeviceChangeHoldsPausedAtPosition`. They are referenced,
/// not duplicated, here.
@MainActor
final class AcceptanceTests: XCTestCase {

    // MARK: - Crash drill (simulated)

    /// Simulated crash: run a Live session to a known position, then abandon the
    /// `RecoveryController` **without** `pause()`/`handle()` (the process died —
    /// the journal's last tick is all that survives). A fresh controller over the
    /// same journal store must restore that position paused: state `.heldPaused`,
    /// position within the ≤1 s loss bound, and **zero** `play()` calls.
    ///
    /// This proves the journal + relaunch-restore path, not kernel process death.
    /// The real `kill -9` subprocess drill is a manual checklist item in
    /// `docs/acceptance-checklist.md` (Session B) because it needs the app bundle
    /// on the Mac.
    func testCrashDrillRestoresPausedWithin1s() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let journal = PlaybackJournal(store: store)
        let playlistID = UUID()
        let program = [Self.resolvedItem(durationSeconds: 300)]

        let clock = AcceptanceFakeClock()
        let engine = AcceptanceFakeEngine()
        var controller: RecoveryController? = RecoveryController(
            engine: engine,
            journal: journal,
            clock: clock
        )
        controller?.beginLive(playlistID: playlistID, program: program, startAt: 0)

        // Drive 12 s of playback. The journal ticks every 250 ms.
        for step in 1...48 {
            engine.currentPositionSeconds = Double(step) * 0.25
            clock.advance(by: 0.25)
        }
        // Crash lands 400 ms after the last journal tick: the saved point lags by
        // 0.4 s, inside the ≤1 s bound.
        let positionAtCrash = 12.4
        engine.currentPositionSeconds = positionAtCrash

        XCTAssertEqual(engine.pauseCount, 0, "the crash must not pause first")
        XCTAssertEqual(engine.playCount, 1, "the live session started once")

        // Drop the controller with no pause/interruption. The weak clock handler
        // and weak engine callback let ARC release it.
        controller = nil

        // Fresh process: new engine + controller over the same journal file.
        let relaunchedEngine = AcceptanceFakeEngine()
        let relaunched = RecoveryController(
            engine: relaunchedEngine,
            journal: journal,
            clock: AcceptanceFakeClock()
        )
        let restored = try XCTUnwrap(
            relaunched.restoreHeldStateOnLaunch(),
            "a crashed session must leave a restorable journal point"
        )

        XCTAssertEqual(restored.playlistID, playlistID)
        XCTAssertEqual(restored.itemIndex, 0)
        XCTAssertLessThanOrEqual(
            abs(restored.positionSeconds - positionAtCrash),
            1.0,
            "position loss must be ≤1 s (saved \(restored.positionSeconds), crash \(positionAtCrash))"
        )

        guard case let .heldPaused(reason, snapshot) = relaunched.state else {
            return XCTFail("relaunch must hold paused, got \(relaunched.state)")
        }
        XCTAssertEqual(snapshot, restored)
        XCTAssertFalse(reason.isEmpty, "the hold must be named on screen")
        XCTAssertEqual(relaunchedEngine.playCount, 0, "zero audio before an explicit play")
        XCTAssertTrue(relaunchedEngine.startAtCalls.isEmpty)

        // Rebuild the engine at the restored point, still paused, still silent.
        relaunched.restore(snapshot: restored, program: program)
        XCTAssertEqual(relaunchedEngine.startAtCalls.count, 1)
        XCTAssertEqual(relaunchedEngine.startAtCalls.first?.itemIndex, 0)
        XCTAssertEqual(
            relaunchedEngine.startAtCalls.first?.positionSeconds ?? -1,
            restored.positionSeconds,
            accuracy: 0.000_001
        )
        XCTAssertEqual(relaunchedEngine.playCount, 0, "restore loads paused, never plays")
    }

    // MARK: - Sleep/wake drill (simulated)

    /// Simulated sleep/wake: the OS invalidates audio on wake, which the engine
    /// reports as `.engineStopped`. Mid-play, the controller must hold paused at
    /// the last position (≤1 s loss, same bound as a crash), keep the journaled
    /// point, and emit **no** audio until `resumeFromHold()`.
    ///
    /// This is the journal-level complement to the manual Session B sleep/wake
    /// item (B5), which exercises the real OS suspend/resume path on the Mac.
    func testSleepWakeHoldsPausedAndResumesOnExplicitPlayOnly() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let journal = PlaybackJournal(store: store)
        let playlistID = UUID()
        let program = [Self.resolvedItem(durationSeconds: 300)]

        let clock = AcceptanceFakeClock()
        let engine = AcceptanceFakeEngine()
        let controller = RecoveryController(engine: engine, journal: journal, clock: clock)
        controller.beginLive(playlistID: playlistID, program: program, startAt: 0)

        for step in 1...40 {
            engine.currentPositionSeconds = Double(step) * 0.25
            clock.advance(by: 0.25)
        }
        // Wake invalidation lands 400 ms after the last journal tick.
        let preSleepPosition = 10.4
        engine.currentPositionSeconds = preSleepPosition
        let playsBeforeHold = engine.playCount
        let pausesBeforeHold = engine.pauseCount

        // Sleep/wake surfaces as the engine stopping on wake.
        controller.handle(.engineStopped)

        guard case let .heldPaused(reason, snapshot) = controller.state else {
            return XCTFail("sleep/wake must hold paused, got \(controller.state)")
        }
        XCTAssertFalse(reason.isEmpty, "the hold must be named on screen")
        XCTAssertEqual(snapshot.itemIndex, 0)
        XCTAssertLessThanOrEqual(
            abs(snapshot.positionSeconds - preSleepPosition),
            1.0,
            "sleep/wake hold must lose ≤1 s (saved \(snapshot.positionSeconds))"
        )
        XCTAssertEqual(engine.playCount, playsBeforeHold, "the hold must not resume audio")
        XCTAssertGreaterThanOrEqual(engine.pauseCount, pausesBeforeHold + 1)

        let saved = try XCTUnwrap(journal.load())
        XCTAssertLessThanOrEqual(
            abs(saved.positionSeconds - preSleepPosition),
            1.0,
            "the hold point must be journaled for a later relaunch"
        )

        // Only an explicit play press resumes.
        controller.resumeFromHold()
        XCTAssertEqual(engine.playCount, playsBeforeHold + 1)
        XCTAssertEqual(controller.state, .playing)
    }

    // MARK: - Infinite-library responsiveness

    /// 10⁴ synthetic tracks in a temp store (rows + minimal analyses; no audio
    /// files). Search, ±2 BPM band filter, and PlaylistBuilder preflight/resolve
    /// must each stay under 1 s.
    ///
    /// Budget note: these are single-run wall-clock budgets on Mac CI hardware,
    /// deliberately generous (typical student runs are ≪100 ms). CI contention can
    /// inflate them; re-run once on a quiet machine before treating a miss as a
    /// product bug. The 1 s ceiling encodes "never a visible stall", not a
    /// benchmark.
    func testTenThousandTrackLibraryStaysResponsive() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let libraryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistAcceptance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: libraryRoot) }
        let repository = BuildRepository(store: store, libraryRoot: libraryRoot)

        try seedSyntheticLibrary(store: store, count: 10_000)

        let loaded = try timed { try LibraryViewModel(repository: repository, artworkRoot: nil) }
        let library = loaded.value

        library.searchText = "Track 99"
        let searched = try timed { library.searchFilteredRows() }

        // Band membership must not hinge on the search coincidence: clear the
        // search first so the ±2 assertion is independent of which titles match.
        library.searchText = ""
        library.targetBPM = 128
        library.tolerance = 2
        let banded = try timed { library.bandMatchedRows() }

        XCTAssertEqual(library.allRows.count, 10_000)
        XCTAssertFalse(searched.value.isEmpty, "search should match synthetic titles")
        XCTAssertFalse(banded.value.isEmpty, "band filter should match seeded BPMs")

        // A realistic class playlist is a few dozen rows drawn from the big
        // library; load + Go Live preflight + program resolution run against the
        // already-built 10⁴ library.
        let playlist = Playlist(
            id: UUID(),
            kind: .class,
            name: "Acceptance Set",
            notes: "",
            templateID: nil,
            version: 1,
            createdAt: Date(),
            updatedAt: Date()
        )
        try repository.insertPlaylist(playlist)
        for track in library.allRows.prefix(30).map(\.track) {
            try repository.addTrack(playlistID: playlist.id, trackID: track.id, at: nil)
        }

        let builderLoaded = try timed {
            try PlaylistBuilderViewModel(repository: repository, playlistID: playlist.id)
        }
        let builder = builderLoaded.value

        let preflight = try timed { builder.preflight() }
        let resolved = try timed { builder.program }

        XCTAssertEqual(builder.entries.count, 30)
        XCTAssertEqual(resolved.value.count, 30)

        XCTAssertLessThan(loaded.seconds, 1.0, "library load of 10⁴ rows")
        XCTAssertLessThan(searched.seconds, 1.0, "search over 10⁴ rows")
        XCTAssertLessThan(banded.seconds, 1.0, "±2 BPM band filter over 10⁴ rows")
        XCTAssertLessThan(builderLoaded.seconds, 1.0, "playlist builder load against 10⁴-row library")
        XCTAssertLessThan(preflight.seconds, 1.0, "Go Live preflight")
        XCTAssertLessThan(resolved.seconds, 1.0, "program resolution")
    }

    // MARK: - Loudness adjacency (real analyzer on generated tones)

    /// Several synthesized tones at known levels → real `LoudnessAnalyzer` →
    /// `GainPolicy`. Non-capped tracks must land at the −16 LUFS target (adjacent
    /// difference ≤ ±1 LU); a deliberately peak-limited track must report a
    /// positive shortfall instead of hiding below target.
    func testFixturePlaylistLoudnessAdjacency() throws {
        // Sine peak amplitudes. The first three are uncapped after gain; the last
        // is a quiet sine with full-scale spikes so the source true peak pins the
        // boost at the −1.5 dBTP ceiling.
        let cases: [(name: String, amplitude: Double, spikes: Bool)] = [
            ("warmup", 0.10, false),
            ("steady", 0.05, false),
            ("quiet", 0.03, false),
            ("spiky", 0.03, true)
        ]

        let results = try cases.map { testCase in
            let measured = try analyze(
                amplitude: testCase.amplitude,
                spikes: testCase.spikes
            )
            let gain = GainPolicy.appliedGain(
                integratedLUFS: measured.integratedLUFS,
                truePeakDBTP: measured.truePeakDBTP
            )
            return LoudnessCaseResult(
                name: testCase.name,
                integrated: measured.integratedLUFS,
                peakLimited: gain.peakLimited,
                shortfall: gain.shortfallLU,
                applied: measured.integratedLUFS + gain.gainDB
            )
        }

        for result in results {
            XCTAssertTrue(result.integrated.isFinite, "\(result.name) must measure")
        }

        XCTAssertTrue(
            results.contains(where: { $0.peakLimited }),
            "the fixture must include a true-peak-capped track"
        )

        for result in results {
            if result.peakLimited {
                XCTAssertGreaterThan(
                    result.shortfall,
                    0,
                    "\(result.name) is peak-limited; shortfall must be recorded, never hidden"
                )
                XCTAssertLessThan(
                    result.applied,
                    GainPolicy.defaultTargetLUFS,
                    "\(result.name) must land below target when capped"
                )
            } else {
                XCTAssertEqual(
                    result.applied,
                    GainPolicy.defaultTargetLUFS,
                    accuracy: 0.5,
                    "\(result.name) should normalize to the target"
                )
            }
        }

        // Adjacent pairs, playlist order: within ±1 LU unless one side is
        // peak-limited, in which case that side's shortfall is the record.
        for (left, right) in zip(results, results.dropFirst()) {
            if left.peakLimited || right.peakLimited {
                if left.peakLimited {
                    XCTAssertGreaterThan(left.shortfall, 0, "\(left.name) capped shortfall")
                }
                if right.peakLimited {
                    XCTAssertGreaterThan(right.shortfall, 0, "\(right.name) capped shortfall")
                }
            } else {
                XCTAssertLessThanOrEqual(
                    abs(left.applied - right.applied),
                    1.0,
                    "\(left.name) → \(right.name) applied loudness jump exceeds ±1 LU"
                )
            }
        }
    }

    // MARK: - Synthetic library seeding

    private func seedSyntheticLibrary(store: LibraryStore, count: Int) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try store.dbWriter.write { db in
            for index in 0..<count {
                let hash = String(format: "%064x", UInt64(index))
                let trackID = UUID().uuidString
                try db.execute(
                    sql: """
                    INSERT INTO track (
                        id, content_sha256, title, artist, album, year, genre,
                        duration_frames, sample_rate, channel_count, storage_mode,
                        source_path, file_rel_path, status, missing_since, imported_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        trackID, hash, "Track \(index)", "Artist \(index % 50)",
                        "Album \(index % 100)", 2020, "House",
                        Int64(44_100 * 180), 44_100.0, 2, "reference",
                        "/tmp/fitness-acceptance/track-\(index).wav", nil,
                        "ok", nil, now
                    ]
                )
                let bpm = 120.0 + Double(index % 40)
                try db.execute(
                    sql: """
                    INSERT INTO audio_analysis (
                        content_sha256, analyzer_version, bpm_tag, bpm_detected,
                        bpm_effective, bpm_state, octave_ambiguous, integrated_lufs,
                        true_peak_dbtp, applied_gain_db, peak_limited,
                        loudness_shortfall_lu, analyzed_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        hash, "acceptance-seed", nil, bpm, bpm, "measured_high", 0,
                        -16.0, -6.0, 0.0, 0, nil, now
                    ]
                )
            }
        }
    }

    // MARK: - Timing helper

    /// Runs `body` synchronously and reports wall-clock seconds. The class is
    /// @MainActor, so the closures may call the MainActor view models they load.
    private func timed<T>(_ body: () throws -> T) rethrows -> (value: T, seconds: Double) {
        let start = Date()
        let value = try body()
        return (value, Date().timeIntervalSince(start))
    }

    // MARK: - Loudness buffers

    private func analyze(amplitude: Double, spikes: Bool) throws -> LoudnessResult {
        let sampleRate = 48_000.0
        let analyzer = LoudnessAnalyzer()
        let buffers = try stereoBuffers(sampleRate: sampleRate, seconds: 1.0, chunkFrames: 4_096) { frame in
            if spikes, frame % Int(sampleRate / 2) == 0 {
                return 1.0
            }
            return Float(amplitude * sin(2 * .pi * 1_000 * Double(frame) / sampleRate))
        }
        for buffer in buffers {
            try analyzer.consume(pcm: buffer, sampleRate: sampleRate)
        }
        return try analyzer.finish()
    }

    private func stereoBuffers(
        sampleRate: Double,
        seconds: Double,
        chunkFrames: AVAudioFrameCount,
        sample: (Int) -> Float
    ) throws -> [AVAudioPCMBuffer] {
        let channels: AVAudioChannelCount = 2
        let format = try XCTUnwrap(
            AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)
        )
        let totalFrames = Int((seconds * sampleRate).rounded())
        var result: [AVAudioPCMBuffer] = []
        var offset = 0
        while offset < totalFrames {
            let count = min(Int(chunkFrames), totalFrames - offset)
            let buffer = try XCTUnwrap(
                AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
            )
            buffer.frameLength = AVAudioFrameCount(count)
            let channelData = try XCTUnwrap(buffer.floatChannelData)
            for channel in 0..<Int(channels) {
                for frame in 0..<count {
                    channelData[channel][frame] = sample(offset + frame)
                }
            }
            result.append(buffer)
            offset += count
        }
        return result
    }

    // MARK: - Crash-drill fakes (no audio hardware, no timers)

    private static func resolvedItem(durationSeconds: Double) -> ResolvedItem {
        ResolvedItem(
            sourceItemID: UUID(),
            trackID: UUID(),
            url: URL(fileURLWithPath: "/dev/null"),
            isSilence: false,
            durationSeconds: durationSeconds,
            inFrame: 0,
            outFrame: 0,
            fadeInSeconds: 0,
            fadeOutSeconds: 0,
            transitionOutSeconds: 0,
            gainDB: 0,
            segmentID: nil
        )
    }
}

// MARK: - Loudness case result

private struct LoudnessCaseResult {
    let name: String
    let integrated: Double
    let peakLimited: Bool
    let shortfall: Double
    let applied: Double
}

// MARK: - Fake engine

private final class AcceptanceFakeEngine: PlaybackControlling {
    var onInterruption: ((Interruption) -> Void)?
    var currentPositionSeconds: Double = 0
    var currentItemIndex: Int = 0
    var programDurationSeconds: Double = 0

    var playCount = 0
    var pauseCount = 0
    var startAtCalls: [(itemIndex: Int, positionSeconds: Double)] = []

    func load(program: [ResolvedItem], startAt index: Int) {
        currentItemIndex = index
        currentPositionSeconds = 0
    }

    func play() { playCount += 1 }
    func pause() { pauseCount += 1 }
    func duck(_ on: Bool) {}
    func jumpToItem(_ index: Int) {
        currentItemIndex = index
        currentPositionSeconds = 0
    }
    func restartCurrentItem() {}
    func startAt(itemIndex: Int, positionSeconds: Double) {
        startAtCalls.append((itemIndex, positionSeconds))
        currentItemIndex = itemIndex
        currentPositionSeconds = positionSeconds
    }
}

// MARK: - Fake clock (advance-driven; no wall-clock sleeps)

private final class AcceptanceFakeClock: RecoveryClock {
    var now = Date(timeIntervalSinceReferenceDate: 0)
    private var interval: TimeInterval = 0
    private var handler: (() -> Void)?
    private var accumulated: TimeInterval = 0

    func startTicking(every interval: TimeInterval, _ handler: @escaping () -> Void) {
        self.interval = interval
        self.handler = handler
        accumulated = 0
    }

    func stopTicking() { handler = nil }

    func advance(by seconds: TimeInterval) {
        guard let handler else { return }
        accumulated += seconds
        while accumulated >= interval, interval > 0 {
            accumulated -= interval
            now = now.addingTimeInterval(interval)
            handler()
        }
    }
}
