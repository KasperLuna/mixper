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
                destination.update(from: source!, count: produced)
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
        let first = try constantWAV(
            in: directory,
            name: "first-44k.wav",
            sampleRate: 44_100,
            channels: 2,
            frames: 4_410,
            value: 0.5
        )
        let second = try constantWAV(
            in: directory,
            name: "second-48k.wav",
            sampleRate: 48_000,
            channels: 2,
            frames: 4_800,
            value: 0.25
        )

        let engine = try makeEngine()
        engine.load(
            program: [
                item(url: first, durationSeconds: 0.1, inFrame: 0, outFrame: 4_410),
                item(url: second, durationSeconds: 0.1, inFrame: 0, outFrame: 4_800)
            ],
            startAt: 0
        )
        engine.play()

        let output = try render(engine, frames: 16_384)
        let samples = output.floatChannelData![0]

        // The 44.1k item is 4800 output frames at 48k; the 48k item starts there.
        let expectedJoin = 4_800
        XCTAssertEqual(rms(output, range: 100..<4_700), 0.5, accuracy: 0.01)
        XCTAssertEqual(rms(output, range: 4_900..<9_500), 0.25, accuracy: 0.01)

        // Zero-gap: no near-silent run between the two items.
        for frame in 4_700..<4_900 {
            XCTAssertGreaterThan(abs(Double(samples[frame])), 0.05, "silent gap at frame \(frame)")
        }

        // Frame-exact join: the amplitude step from 0.5 to 0.25 lands on 4800.
        var joinFrame = -1
        for frame in 1..<10_000 where samples[frame] < 0.4 {
            joinFrame = frame
            break
        }
        XCTAssertGreaterThanOrEqual(joinFrame, 0, "no join step found")
        // The 44.1k item goes through AVAudioConverter, whose resampler filter
        // delay is not exactly zero; allow a small boundary drift.
        XCTAssertLessThanOrEqual(abs(joinFrame - expectedJoin), 8, "join landed at \(joinFrame), expected \(expectedJoin)")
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
}
