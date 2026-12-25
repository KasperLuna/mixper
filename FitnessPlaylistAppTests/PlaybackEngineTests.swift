import XCTest
import AVFoundation
@testable import FitnessPlaylistApp

final class PlaybackEngineTests: XCTestCase {
    private let graphRate: Double = 48_000
    private let graphChannels: AVAudioChannelCount = 2

    // MARK: - Fixture harness

    private var fixtureDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaybackEngineTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeFixtureDirectory() throws -> URL {
        let directory = fixtureDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func writeWAV(
        at url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        frames: AVAudioFrameCount,
        sample: (Int) -> Float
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
                channelData[channel][frame] = sample(frame)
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

    private func constantWAV(
        in directory: URL,
        name: String,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        frames: AVAudioFrameCount,
        value: Float
    ) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try writeWAV(at: url, sampleRate: sampleRate, channels: channels, frames: frames) { _ in value }
        return url
    }

    private func rampWAV(
        in directory: URL,
        name: String,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        frames: AVAudioFrameCount
    ) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let count = Float(frames)
        try writeWAV(at: url, sampleRate: sampleRate, channels: channels, frames: frames) { frame in
            Float(frame) / count
        }
        return url
    }

    private func toneWAV(
        in directory: URL,
        name: String,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        durationSeconds: Double,
        amplitude: Float,
        frequency: Double
    ) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let frames = AVAudioFrameCount((durationSeconds * sampleRate).rounded())
        let omega = 2 * Double.pi * frequency / sampleRate
        try writeWAV(at: url, sampleRate: sampleRate, channels: channels, frames: frames) { frame in
            amplitude * Float(sin(omega * Double(frame)))
        }
        return url
    }

    // MARK: - Engine harness

    private func makeEngine() throws -> PlaybackEngine {
        let engine = PlaybackEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: graphRate, channels: graphChannels)!
        try engine.enableManualRendering(format: format, maximumFrameCount: 4096)
        return engine
    }

    private func item(
        url: URL?,
        durationSeconds: Double,
        inFrame: Int64,
        outFrame: Int64,
        fadeInSeconds: Double = 0,
        fadeOutSeconds: Double = 0,
        transitionOutSeconds: Double = 0,
        gainDB: Double = 0,
        isSilence: Bool = false,
        trackID: UUID? = UUID()
    ) -> ResolvedItem {
        ResolvedItem(
            sourceItemID: UUID(),
            trackID: trackID,
            url: url,
            isSilence: isSilence,
            durationSeconds: durationSeconds,
            inFrame: inFrame,
            outFrame: outFrame,
            fadeInSeconds: fadeInSeconds,
            fadeOutSeconds: fadeOutSeconds,
            transitionOutSeconds: transitionOutSeconds,
            gainDB: gainDB,
            segmentID: nil
        )
    }

    private func silenceItem(durationSeconds: Double) -> ResolvedItem {
        item(
            url: nil,
            durationSeconds: durationSeconds,
            inFrame: 0,
            outFrame: 0,
            isSilence: true,
            trackID: nil
        )
    }

    /// Renders `frames` worth of output, appending each manual-render block.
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

    private func rms(_ buffer: AVAudioPCMBuffer, range: Range<Int>, channel: Int = 0) -> Double {
        guard let data = buffer.floatChannelData?[channel] else { return 0 }
        var sum = 0.0
        for index in range {
            let value = Double(data[index])
            sum += value * value
        }
        return (sum / Double(range.count)).squareRoot()
    }

    // MARK: - Tests

    func testGraphLatencyIsZero() throws {
        let engine = try makeEngine()
        XCTAssertEqual(engine.graphLatencySeconds, 0, accuracy: 0.000_001)

        // Still zero after a loaded program starts driving the full graph.
        let directory = try makeFixtureDirectory()
        let url = try constantWAV(
            in: directory,
            name: "latency-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 480,
            value: 0.25
        )
        engine.load(
            program: [item(url: url, durationSeconds: 0.01, inFrame: 0, outFrame: 480)],
            startAt: 0
        )
        engine.play()
        _ = try render(engine, frames: 1_024)

        XCTAssertEqual(engine.graphLatencySeconds, 0, accuracy: 0.000_001)
    }

    func testGaplessJoinIsSampleAccurateAcrossSampleRates() throws {
        let directory = try makeFixtureDirectory()

        // >4 x 8192 source frames, so the chunked stream must refill several
        // times. First half 0.5, second half 0.25, so ordering bugs that push
        // the rest of this item after the next item are visible in RMS.
        let firstFrames: AVAudioFrameCount = 132_300 // 3 s at 44.1k
        let firstHalfFrames: Int = 66_150
        let firstURL = directory.appendingPathComponent("long-44k.wav")
        try writeWAV(
            at: firstURL,
            sampleRate: 44_100,
            channels: 2,
            frames: firstFrames
        ) { frame in
            frame < firstHalfFrames ? 0.5 : 0.25
        }

        let second = try constantWAV(
            in: directory,
            name: "second-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 24_000,
            value: 0.125
        )

        let engine = try makeEngine()
        engine.load(
            program: [
                item(url: firstURL, durationSeconds: 3.0, inFrame: 0, outFrame: Int64(firstFrames)),
                item(url: second, durationSeconds: 0.5, inFrame: 0, outFrame: 24_000)
            ],
            startAt: 0
        )
        engine.play()

        // 3.5 s of program at the 48k graph rate, plus margin.
        let output = try render(engine, frames: 180_000)
        let samples = output.floatChannelData![0]

        // 44.1k half boundary at 72,000 output frames; full item ends at 144,000.
        let halfJoin = 72_000
        let itemJoin = 144_000
        XCTAssertEqual(rms(output, range: 1_000..<70_000), 0.5, accuracy: 0.01)
        XCTAssertEqual(rms(output, range: 74_000..<142_000), 0.25, accuracy: 0.01)
        XCTAssertEqual(rms(output, range: 146_000..<166_000), 0.125, accuracy: 0.01)

        // Sequence: 44.1k first half -> 44.1k second half -> 48k item.
        var observedHalf = -1
        for frame in 69_000..<76_000 where samples[frame] < 0.4 {
            observedHalf = frame
            break
        }
        XCTAssertGreaterThanOrEqual(observedHalf, 0, "no 44.1k half boundary found")
        XCTAssertLessThanOrEqual(abs(observedHalf - halfJoin), 32, "half boundary at \(observedHalf)")

        var observedItemJoin = -1
        for frame in 142_000..<148_000 where samples[frame] < 0.2 {
            observedItemJoin = frame
            break
        }
        XCTAssertGreaterThanOrEqual(observedItemJoin, 0, "no 48k item boundary found")
        XCTAssertLessThanOrEqual(abs(observedItemJoin - itemJoin), 32, "item boundary at \(observedItemJoin)")

        // Zero-gap at both joins: no near-silent run between items.
        for frame in 71_000..<73_000 {
            XCTAssertGreaterThan(abs(Double(samples[frame])), 0.05, "silent gap at frame \(frame)")
        }
        for frame in 143_000..<145_000 {
            XCTAssertGreaterThan(abs(Double(samples[frame])), 0.05, "silent gap at frame \(frame)")
        }
    }

    func testScheduleSegmentHonorsCutFrames() throws {
        let directory = try makeFixtureDirectory()
        let url = try rampWAV(
            in: directory,
            name: "ramp-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 4_800
        )

        let engine = try makeEngine()
        engine.load(
            program: [
                item(url: url, durationSeconds: 0.05, inFrame: 1_200, outFrame: 3_600)
            ],
            startAt: 0
        )
        engine.play()

        let output = try render(engine, frames: 8_192)
        let samples = output.floatChannelData![0]

        // Ramp sample n is n/4800. A cut of [1200, 3600) starts at 0.25, ends at 0.7498.
        XCTAssertEqual(Double(samples[0]), 1_200.0 / 4_800.0, accuracy: 0.01)
        XCTAssertEqual(Double(samples[2_399]), 3_599.0 / 4_800.0, accuracy: 0.01)
        XCTAssertEqual(Double(samples[2_400]), 0, accuracy: 0.001)
        XCTAssertEqual(Double(samples[5_000]), 0, accuracy: 0.001)
    }

    func testPerTrackGainNodeApplied() throws {
        let directory = try makeFixtureDirectory()
        let url = try constantWAV(
            in: directory,
            name: "tone-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 4_800,
            value: 0.5
        )

        let unity = try makeEngine()
        unity.load(program: [item(url: url, durationSeconds: 0.1, inFrame: 0, outFrame: 4_800, gainDB: 0)], startAt: 0)
        unity.play()
        let unityOutput = try render(unity, frames: 8_192)

        let quiet = try makeEngine()
        // -6.0206 dB is exactly half amplitude.
        quiet.load(program: [item(url: url, durationSeconds: 0.1, inFrame: 0, outFrame: 4_800, gainDB: -6.0206)], startAt: 0)
        quiet.play()
        let quietOutput = try render(quiet, frames: 8_192)

        let unityRMS = rms(unityOutput, range: 500..<4_300)
        let quietRMS = rms(quietOutput, range: 500..<4_300)
        XCTAssertGreaterThan(unityRMS, 0.01)
        XCTAssertEqual(quietRMS / unityRMS, 0.5, accuracy: 0.02)
    }

    func testPerTrackGainNodeAppliedPositive() throws {
        let directory = try makeFixtureDirectory()
        // Low peak so +6 dB stays well below full scale; Task 7's true-peak
        // ceiling is what makes positive gain safe in production.
        let url = try constantWAV(
            in: directory,
            name: "quiet-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 4_800,
            value: 0.1
        )

        let unity = try makeEngine()
        unity.load(program: [item(url: url, durationSeconds: 0.1, inFrame: 0, outFrame: 4_800, gainDB: 0)], startAt: 0)
        unity.play()
        let unityOutput = try render(unity, frames: 8_192)

        let boosted = try makeEngine()
        // +6.0206 dB is exactly double amplitude, baked into the PCM.
        boosted.load(program: [item(url: url, durationSeconds: 0.1, inFrame: 0, outFrame: 4_800, gainDB: 6.0206)], startAt: 0)
        boosted.play()
        let boostedOutput = try render(boosted, frames: 8_192)

        let unityRMS = rms(unityOutput, range: 500..<4_300)
        let boostedRMS = rms(boostedOutput, range: 500..<4_300)
        XCTAssertGreaterThan(unityRMS, 0.01)
        XCTAssertEqual(boostedRMS / unityRMS, 2.0, accuracy: 0.04)
    }

    func testStartAtRestoresPausedPositionHonoringCutInFrame() throws {
        let directory = try makeFixtureDirectory()
        let url = try rampWAV(
            in: directory,
            name: "ramp-restore-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 4_800
        )

        let engine = try makeEngine()
        engine.load(
            program: [item(url: url, durationSeconds: 0.05, inFrame: 1_200, outFrame: 3_600)],
            startAt: 0
        )
        engine.startAt(itemIndex: 0, positionSeconds: 0.01)

        XCTAssertEqual(engine.currentItemIndex, 0)
        XCTAssertEqual(engine.currentPositionSeconds, 0.01, accuracy: 0.001)

        engine.play()
        let output = try render(engine, frames: 4_096)

        // Cut starts at frame 1200; 0.01 s at 48k seeks 480 more frames.
        XCTAssertEqual(Double(output.floatChannelData![0][0]), 1_680.0 / 4_800.0, accuracy: 0.01)
    }

    /// Regression: seeking during playback restarts a chunked (cross-rate /
    /// positive-gain) stream. A background refill from the old stream must not
    /// be able to schedule stale buffers after `player.stop()`, which otherwise
    /// replays an earlier part of the Track after the seek.
    func testSeekWhileChunkedStreamRefillsNeverSchedulesStaleChunks() throws {
        let directory = try makeFixtureDirectory()
        let url = try rampWAV(
            in: directory,
            name: "stale-chunk-ramp.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 192_000
        )
        let engine = try makeEngine()
        engine.forceAsyncChunkedStreaming = true

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let gateLock = NSLock()
        var blockNextBackgroundEnqueue = true
        engine.crossRateScheduleHook = {
            guard !Thread.isMainThread else { return }
            gateLock.lock()
            let shouldBlock = blockNextBackgroundEnqueue
            blockNextBackgroundEnqueue = false
            gateLock.unlock()
            if shouldBlock {
                entered.signal()
                _ = release.wait(timeout: .now() + 3)
            }
        }

        engine.load(
            program: [
                item(
                    url: url,
                    durationSeconds: 4,
                    inFrame: 0,
                    outFrame: 192_000,
                    gainDB: 6
                )
            ],
            startAt: 0
        )
        engine.play()
        _ = try render(engine, frames: 8192 + 1024)
        XCTAssertEqual(
            entered.wait(timeout: .now() + 2),
            .success,
            "background chunk refill did not begin"
        )

        // Seek to 3.6 s while playing: the remaining 0.4 s fits in the four
        // chunks the new stream preloads synchronously.
        engine.startAt(itemIndex: 0, positionSeconds: 3.6)
        engine.play()
        release.signal()
        let after = try render(engine, frames: 40_000)
        let samples = after.floatChannelData![0]

        // 3.6 / 4.0 * 2 gain = 1.8 at the seek point; the old stream's blocked
        // refill must have been cancelled rather than appended after the tail.
        XCTAssertEqual(Double(samples[0]), 1.8, accuracy: 0.05)
        XCTAssertEqual(
            Double(samples[30_000]),
            0.0,
            accuracy: 0.05,
            "stale pre-seek chunk replayed after seek"
        )
    }

    func testSilenceItemAdvancesAndAdvancesPlaybackTimeline() throws {
        let directory = try makeFixtureDirectory()
        let first = try constantWAV(
            in: directory,
            name: "before-silence.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 4_800,
            value: 0.5
        )
        let last = try constantWAV(
            in: directory,
            name: "after-silence.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 4_800,
            value: 0.25
        )

        let engine = try makeEngine()
        engine.load(
            program: [
                item(url: first, durationSeconds: 0.1, inFrame: 0, outFrame: 4_800),
                silenceItem(durationSeconds: 0.1),
                item(url: last, durationSeconds: 0.1, inFrame: 0, outFrame: 4_800)
            ],
            startAt: 0
        )
        engine.play()

        // Halfway through the silence the engine has advanced to item 1.
        let firstHalf = try render(engine, frames: 7_200)
        XCTAssertEqual(engine.currentItemIndex, 1)
        XCTAssertEqual(engine.currentPositionSeconds, 0.05, accuracy: 0.01)
        XCTAssertEqual(rms(firstHalf, range: 0..<4_800), 0.5, accuracy: 0.01)

        let rest = try render(engine, frames: 9_600)
        let samples = rest.floatChannelData![0]

        // `rest` starts 0.15 s in: 0.05 s of silence remains, then the last track.
        XCTAssertEqual(rms(rest, range: 0..<2_300), 0, accuracy: 0.001)
        XCTAssertEqual(rms(rest, range: 2_500..<7_100), 0.25, accuracy: 0.01)
        for frame in 0..<2_300 {
            XCTAssertEqual(Double(samples[frame]), 0, accuracy: 0.001, "silence item emitted audio at \(frame)")
        }

        // The timeline advanced into the last item (and clamps at its end).
        XCTAssertEqual(engine.currentItemIndex, 2)
        XCTAssertLessThanOrEqual(engine.currentPositionSeconds, 0.1)
        XCTAssertGreaterThanOrEqual(engine.currentPositionSeconds, 0.09)
    }

    // MARK: - Overlapped crossfades (Task 8)

    func testOverlappedCrossfadeMixesBothTonesWithoutSilence() throws {
        let directory = try makeFixtureDirectory()
        let outgoing = try toneWAV(
            in: directory,
            name: "outgoing-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            durationSeconds: 2,
            amplitude: 0.5,
            frequency: 440
        )
        let incoming = try toneWAV(
            in: directory,
            name: "incoming-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            durationSeconds: 2,
            amplitude: 0.25,
            frequency: 880
        )

        let engine = try makeEngine()
        engine.load(
            program: [
                item(url: outgoing, durationSeconds: 2, inFrame: 0, outFrame: 96_000, transitionOutSeconds: 1),
                item(url: incoming, durationSeconds: 2, inFrame: 0, outFrame: 96_000, transitionOutSeconds: 0)
            ],
            startAt: 0
        )

        // 2 s + 2 s − 1 s overlap = 3 s of program.
        XCTAssertEqual(engine.programDurationSeconds, 3, accuracy: 0.001)
        engine.play()

        // 1.4 s in: the overlap began at 1 s, so the incoming item is current.
        let head = try render(engine, frames: 67_200)
        XCTAssertEqual(engine.currentItemIndex, 1)
        XCTAssertEqual(engine.currentPositionSeconds, 0.4, accuracy: 0.02)

        // Ramp start of the overlap: outgoing near unity, incoming near zero.
        XCTAssertGreaterThan(rms(head, range: 48_000..<52_800), 0.2)
        // Mid-overlap (1.4 s): both sides audible, ramped sum, no dip.
        let mid = try render(engine, frames: 28_800)
        let midRMS = rms(mid, range: 0..<28_800)
        XCTAssertGreaterThan(midRMS, 0.1, "overlap dipped toward silence")
        XCTAssertLessThan(midRMS, 0.4)
        for start in stride(from: 0, to: 28_800, by: 4_800) {
            XCTAssertGreaterThan(
                rms(mid, range: start..<(start + 4_800)),
                0.05,
                "overlap window silent at \(start) frames past 1.4 s"
            )
        }
        XCTAssertEqual(engine.currentItemIndex, 1)

        // Incoming body after the overlap completes; the program still has
        // audio right up to 3 s (2 + 2 − 1).
        let tail = try render(engine, frames: 48_000)
        XCTAssertGreaterThan(rms(tail, range: 0..<24_000), 0.1)
        XCTAssertGreaterThan(rms(tail, range: 24_000..<48_000), 0.1)
        XCTAssertEqual(engine.currentItemIndex, 1)
    }

    func testZeroTransitionProgramKeepsFullDurationAndButtJoin() throws {
        let directory = try makeFixtureDirectory()
        let first = try constantWAV(
            in: directory,
            name: "join-first.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 48_000,
            value: 0.5
        )
        let second = try constantWAV(
            in: directory,
            name: "join-second.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 48_000,
            value: 0.25
        )

        let engine = try makeEngine()
        engine.load(
            program: [
                item(url: first, durationSeconds: 1, inFrame: 0, outFrame: 48_000),
                item(url: second, durationSeconds: 1, inFrame: 0, outFrame: 48_000)
            ],
            startAt: 0
        )
        XCTAssertEqual(engine.programDurationSeconds, 2, accuracy: 0.001)
        engine.play()

        let output = try render(engine, frames: 100_000)
        let samples = output.floatChannelData![0]
        // Butt join at 1 s: no silent gap and no shortened program.
        for frame in 46_000..<50_000 {
            XCTAssertGreaterThan(abs(Double(samples[frame])), 0.05, "silent gap at frame \(frame)")
        }
        XCTAssertEqual(rms(output, range: 1_000..<46_000), 0.5, accuracy: 0.01)
        XCTAssertEqual(rms(output, range: 50_000..<94_000), 0.25, accuracy: 0.01)
        XCTAssertEqual(engine.currentItemIndex, 1)
    }

    func testOverlapComposesStoredFadeWithRamp() throws {
        let directory = try makeFixtureDirectory()
        let silence = try constantWAV(
            in: directory,
            name: "fade-silence.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 96_000,
            value: 0
        )
        let incoming = try constantWAV(
            in: directory,
            name: "fade-incoming.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 96_000,
            value: 0.25
        )

        func renderedIncomingRMS(fadeIn: Double) throws -> Double {
            let engine = try makeEngine()
            engine.load(
                program: [
                    item(url: silence, durationSeconds: 2, inFrame: 0, outFrame: 96_000, transitionOutSeconds: 1),
                    item(
                        url: incoming,
                        durationSeconds: 2,
                        inFrame: 0,
                        outFrame: 96_000,
                        fadeInSeconds: fadeIn,
                        transitionOutSeconds: 0
                    )
                ],
                startAt: 0
            )
            engine.play()
            let output = try render(engine, frames: 74_400)
            // 1.45–1.55 s: mid-overlap of the 1 s transition.
            return rms(output, range: 69_600..<74_400)
        }

        let rampOnly = try renderedIncomingRMS(fadeIn: 0)
        let composed = try renderedIncomingRMS(fadeIn: 2)

        // Ramp-only mid-overlap: 0.25 × 0.5 ramp ≈ 0.088 RMS.
        XCTAssertGreaterThan(rampOnly, 0.06)
        // Stored 2 s fade × 0.5 ramp = 0.25 gain factor → ~0.022 RMS.
        XCTAssertGreaterThan(composed, 0.005)
        XCTAssertLessThan(composed, rampOnly * 0.5, "stored fade-in must compose with the ramp")
    }

    func testEngineDoesNotCrossfadeWithinSegments() throws {
        let directory = try makeFixtureDirectory()
        let first = try constantWAV(
            in: directory,
            name: "segment-first.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 96_000,
            value: 0.5
        )
        let second = try constantWAV(
            in: directory,
            name: "segment-second.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 96_000,
            value: 0.25
        )
        let segmentID = UUID()

        var firstItem = item(url: first, durationSeconds: 2, inFrame: 0, outFrame: 96_000, transitionOutSeconds: 1)
        var secondItem = item(url: second, durationSeconds: 2, inFrame: 0, outFrame: 96_000)
        firstItem.segmentID = segmentID
        secondItem.segmentID = segmentID

        let engine = try makeEngine()
        engine.load(program: [firstItem, secondItem], startAt: 0)

        // Segment children butt-join: the declared 1 s transition is ignored.
        XCTAssertEqual(engine.programDurationSeconds, 4, accuracy: 0.001)
    }

    /// Regression for the round-2 critical: an asynchronous first-join render
    /// must not leave the queue empty. The outgoing body is enqueued before the
    /// join is deferred, and an explicit `play()` press is honoured as soon as
    /// anything is queued (intent is set, not autoplay).
    func testAsyncJoinRenderStartsFromFirstBodyAndPreservesOrder() throws {
        let directory = try makeFixtureDirectory()
        let outgoing = try toneWAV(
            in: directory,
            name: "async-outgoing.wav",
            sampleRate: 48_000,
            channels: 2,
            durationSeconds: 5,
            amplitude: 0.5,
            frequency: 440
        )
        let incoming = try toneWAV(
            in: directory,
            name: "async-incoming.wav",
            sampleRate: 48_000,
            channels: 2,
            durationSeconds: 5,
            amplitude: 0.25,
            frequency: 880
        )

        let engine = try makeEngine()
        engine.forceAsyncOverlapRendering = true
        let gate = DispatchSemaphore(value: 0)
        engine.overlapRenderGate = { gate.wait() }
        let rendered = expectation(description: "background join rendered")
        engine.overlapRenderCompletionHook = { rendered.fulfill() }

        engine.load(
            program: [
                item(url: outgoing, durationSeconds: 5, inFrame: 0, outFrame: 240_000, transitionOutSeconds: 4),
                item(url: incoming, durationSeconds: 5, inFrame: 0, outFrame: 240_000)
            ],
            startAt: 0
        )
        engine.play()

        // The 1 s outgoing body is queued immediately; audio must start even
        // though the join render is still gated.
        let head = try render(engine, frames: 24_000)
        XCTAssertGreaterThan(rms(head, range: 0..<24_000), 0.3, "first body did not start")
        XCTAssertEqual(engine.currentItemIndex, 0)

        gate.signal()
        wait(for: [rendered], timeout: 2)

        // 5 + 5 − 4 = 6 s program. Finish rendering and verify the join landed
        // in order (incoming tone inside the overlap) and the sequence is intact.
        let rest = try render(engine, frames: 264_000)
        XCTAssertGreaterThan(rms(rest, range: 72_000..<168_000), 0.05)
        XCTAssertEqual(engine.currentItemIndex, 1)
        XCTAssertEqual(engine.programDurationSeconds, 6, accuracy: 0.001)
    }
}
