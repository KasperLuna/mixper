import Foundation
import AVFoundation
import OnnxRuntimeBindings

/// Production BeatThis! ONNX Runtime engine.
///
/// Models are the MIT-licensed BeatThis! `small0`/`final0` ONNX conversions
/// from `nilsbc/beat-this-onnx`; the log-mel front end is a separate fixed
/// filterbank ONNX model. All three files are bundled as app resources and
/// pinned by SHA-256 in `Resources/Models`.
///
/// The model works on 22.05 kHz mono audio, 50 frames/s. Each beat model call
/// accepts up to 1500 log-mel frames (30 s); predictions in the outer 6 frames
/// of a chunk are discarded and chunks overlap by 12 frames, matching the
/// reference BeatThis! inference pipeline.
final class BeatThisONNXEngine: BeatInferenceEngine {
    static let targetSampleRate = 22_050.0
    static let frameRate = 50.0
    static let chunkFrames = 1_500
    static let borderFrames = 6
    static let runtimeVersion: String = ORTVersion() ?? "unknown"

    private let modelDirectory: URL?

    private var env: ORTEnv?
    private var sessionOptions: ORTSessionOptions?
    private var logMelSession: ORTSession?
    private var smallSession: ORTSession?
    private var finalSession: ORTSession?

    init(modelDirectory: URL? = nil) {
        self.modelDirectory = modelDirectory
    }

    func infer(_ request: BeatInferenceRequest) throws -> [Beat] {
        guard !request.samples.isEmpty else {
            throw BeatInferenceError.invalidInput(reason: "empty audio")
        }
        guard request.sampleRate > 0 else {
            throw BeatInferenceError.invalidInput(reason: "invalid sample rate")
        }

        let audio = try BeatThisResampler.resample(
            request.samples,
            from: request.sampleRate,
            to: Self.targetSampleRate
        )
        let mel = try runLogMel(audio)
        let frameCount = mel.count / 128
        guard frameCount > 0 else {
            throw BeatInferenceError.invalidModelOutput(reason: "log-mel produced no frames")
        }

        let logits = try runBeatModel(melFrameCount: frameCount, model: request.model, mel: mel)
        return Self.beats(beatLogits: logits.beat, downbeatLogits: logits.downbeat)
    }

    // MARK: - Sessions and resources

    private func loadEnvironment() throws {
        if env != nil { return }
        let env = try ORTEnv(loggingLevel: .error)
        let options = try ORTSessionOptions()
        try options.setIntraOpNumThreads(1)
        try options.setGraphOptimizationLevel(.all)
        self.env = env
        self.sessionOptions = options
    }

    private func modelURL(_ name: String) throws -> URL {
        let fileManager = FileManager.default
        if let modelDirectory {
            let url = modelDirectory.appendingPathComponent("\(name).onnx")
            guard fileManager.fileExists(atPath: url.path) else {
                throw BeatInferenceError.modelUnavailable(name)
            }
            return url
        }

        let bundles: [Bundle] = {
            var bundles: [Bundle] = [.main]
            #if SWIFT_PACKAGE
            bundles.append(.module)
            #endif
            return bundles
        }()
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: "onnx") {
                return url
            }
            if let url = bundle.url(
                forResource: name,
                withExtension: "onnx",
                subdirectory: "Models"
            ) {
                return url
            }
        }
        throw BeatInferenceError.modelUnavailable(name)
    }

    private func session(for model: BeatModel) throws -> ORTSession {
        switch model {
        case .small0:
            if let smallSession { return smallSession }
            try loadEnvironment()
            guard let env, let sessionOptions else {
                throw BeatInferenceError.modelUnavailable("beat_this_small0")
            }
            let session = try ORTSession(
                env: env,
                modelPath: try modelURL("beat_this_small0").path,
                sessionOptions: sessionOptions
            )
            smallSession = session
            return session
        case .final0:
            if let finalSession { return finalSession }
            try loadEnvironment()
            guard let env, let sessionOptions else {
                throw BeatInferenceError.modelUnavailable("beat_this_final0")
            }
            let session = try ORTSession(
                env: env,
                modelPath: try modelURL("beat_this_final0").path,
                sessionOptions: sessionOptions
            )
            finalSession = session
            return session
        }
    }

    private func cachedLogMelSession() throws -> ORTSession {
        if let logMelSession { return logMelSession }
        try loadEnvironment()
        guard let env, let sessionOptions else {
            throw BeatInferenceError.modelUnavailable("logmel")
        }
        let session = try ORTSession(
            env: env,
            modelPath: try modelURL("logmel").path,
            sessionOptions: sessionOptions
        )
        logMelSession = session
        return session
    }

    // MARK: - Inference

    private func runLogMel(_ audio: [Float]) throws -> [Float] {
        let session = try cachedLogMelSession()
        let input = try Self.tensor(audio, shape: [1, audio.count])
        let outputs = try session.run(
            withInputs: ["audio": input],
            outputNames: ["mel"],
            runOptions: nil
        )
        guard let value = outputs["mel"] else {
            throw BeatInferenceError.invalidModelOutput(reason: "missing mel output")
        }
        let floats = try Self.floats(from: value)
        let shape = try Self.shape(of: value)
        guard shape.count == 2, shape[1] == 128,
              floats.count == shape[0] * 128, shape[0] > 0 else {
            throw BeatInferenceError.invalidModelOutput(
                reason: "unexpected mel shape \(shape)"
            )
        }
        return floats
    }

    private struct Logits {
        let beat: [Float]
        let downbeat: [Float]
    }

    private func runBeatModel(
        melFrameCount: Int,
        model: BeatModel,
        mel: [Float]
    ) throws -> Logits {
        let session = try session(for: model)
        let chunks = Self.makeChunks(melFrameCount: melFrameCount)
        guard !chunks.isEmpty else {
            throw BeatInferenceError.invalidModelOutput(reason: "no model chunks")
        }

        var beatLogits = [Float](repeating: -1_000, count: melFrameCount)
        var downbeatLogits = [Float](repeating: -1_000, count: melFrameCount)

        // Process in reverse so earlier chunks win in the overlap ("keep_first").
        for chunk in chunks.reversed() {
            var inputFrames = [Float](
                repeating: 0,
                count: chunk.leftPad * 128
            )
            inputFrames.reserveCapacity(chunk.totalFrames * 128)
            for frame in chunk.sourceRange {
                inputFrames.append(contentsOf: mel[(frame * 128)..<((frame + 1) * 128)])
            }
            inputFrames.append(
                contentsOf: [Float](
                    repeating: 0,
                    count: chunk.rightPad * 128
                )
            )
            guard inputFrames.count == chunk.totalFrames * 128 else {
                throw BeatInferenceError.invalidModelOutput(reason: "chunk frame mismatch")
            }

            let input = try Self.tensor(
                inputFrames,
                shape: [1, chunk.totalFrames, 128]
            )
            let outputs = try session.run(
                withInputs: ["mel": input],
                outputNames: ["beat_logits", "downbeat_logits"],
                runOptions: nil
            )
            guard let beatValue = outputs["beat_logits"],
                  let downbeatValue = outputs["downbeat_logits"] else {
                throw BeatInferenceError.invalidModelOutput(reason: "missing beat outputs")
            }
            let beat = try Self.floats(from: beatValue)
            let downbeat = try Self.floats(from: downbeatValue)
            let beatShape = try Self.shape(of: beatValue)
            let downbeatShape = try Self.shape(of: downbeatValue)
            guard beatShape == [1, chunk.totalFrames],
                  downbeatShape == [1, chunk.totalFrames],
                  beat.count == chunk.totalFrames,
                  downbeat.count == chunk.totalFrames else {
                throw BeatInferenceError.invalidModelOutput(
                    reason: "unexpected beat shape \(beatShape) / \(downbeatShape)"
                )
            }

            assign(
                beat,
                and: downbeat,
                from: chunk,
                into: &beatLogits,
                downbeat: &downbeatLogits
            )
        }
        return Logits(beat: beatLogits, downbeat: downbeatLogits)
    }

    private struct Chunk {
        let start: Int
        let sourceRange: Range<Int>
        let leftPad: Int
        let rightPad: Int
        let totalFrames: Int
    }

    private static func makeChunks(melFrameCount: Int) -> [Chunk] {
        guard melFrameCount > 0 else { return [] }
        let border = borderFrames
        let stride = chunkFrames - 2 * border
        var starts: [Int] = []
        var start = -border
        while start < melFrameCount - border {
            starts.append(start)
            start += stride
        }
        if melFrameCount > stride, !starts.isEmpty {
            starts[starts.count - 1] = melFrameCount - (chunkFrames - border)
        }
        return starts.map { start in
            let lower = max(start, 0)
            let upper = min(start + chunkFrames, melFrameCount)
            let left = max(0, -start)
            let right = max(0, min(border, start + chunkFrames - melFrameCount))
            return Chunk(
                start: start,
                sourceRange: lower..<upper,
                leftPad: left,
                rightPad: right,
                totalFrames: left + (upper - lower) + right
            )
        }
    }

    private func assign(
        _ beat: [Float],
        and downbeat: [Float],
        from chunk: Chunk,
        into beatLogits: inout [Float],
        downbeat downbeatLogits: inout [Float]
    ) {
        let border = Self.borderFrames
        let trimmedBeat = Array(beat[border..<(beat.count - border)])
        let trimmedDownbeat = Array(downbeat[border..<(downbeat.count - border)])
        let targetStart = chunk.start + border
        let targetEnd = min(chunk.start + Self.chunkFrames - border, beatLogits.count)
        guard targetStart >= 0, targetStart < targetEnd else { return }
        let count = min(targetEnd - targetStart, trimmedBeat.count)
        for index in 0..<count {
            beatLogits[targetStart + index] = trimmedBeat[index]
            downbeatLogits[targetStart + index] = trimmedDownbeat[index]
        }
    }

    // MARK: - Postprocessing

    static func beats(beatLogits: [Float], downbeatLogits: [Float]) -> [Beat] {
        let beatTimes = peakTimes(beatLogits)
        var downbeatTimes = peakTimes(downbeatLogits)
        if !beatTimes.isEmpty {
            downbeatTimes = downbeatTimes.map { time in
                var best = beatTimes[0]
                var bestDistance = abs(best - time)
                for candidate in beatTimes.dropFirst() {
                    let distance = abs(candidate - time)
                    if distance < bestDistance {
                        best = candidate
                        bestDistance = distance
                    }
                }
                return best
            }
            downbeatTimes = Array(Set(downbeatTimes)).sorted()
        }
        let downbeatSet = Set(downbeatTimes)
        return beatTimes.map {
            Beat(timeSeconds: $0, isDownbeat: downbeatSet.contains($0))
        }
    }

    private static func peakTimes(_ logits: [Float]) -> [Double] {
        let count = logits.count
        guard count > 0 else { return [] }
        var peaks: [Int] = []
        for index in 0..<count {
            let value = logits[index]
            guard value > 0 else { continue }
            let lower = max(0, index - 3)
            let upper = min(count - 1, index + 3)
            var isMaximum = true
            if lower < index {
                for neighbor in lower..<index where logits[neighbor] > value {
                    isMaximum = false
                    break
                }
            }
            if isMaximum, index < upper {
                for neighbor in (index + 1)...upper where logits[neighbor] > value {
                    isMaximum = false
                    break
                }
            }
            if isMaximum { peaks.append(index) }
        }

        var deduplicated: [Double] = []
        var index = 0
        while index < peaks.count {
            var next = index + 1
            var average = Double(peaks[index])
            var members = 1
            while next < peaks.count, peaks[next] - peaks[next - 1] <= 1 {
                members += 1
                average += (Double(peaks[next]) - average) / Double(members)
                next += 1
            }
            deduplicated.append(average / frameRate)
            index = next
        }
        return deduplicated
    }

    // MARK: - ORT tensor helpers

    private static func tensor(_ values: [Float], shape: [Int]) throws -> ORTValue {
        let data = NSMutableData(length: values.count * MemoryLayout<Float>.size) ?? NSMutableData()
        values.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress, data.length > 0 {
                data.replaceBytes(
                    in: NSRange(location: 0, length: data.length),
                    withBytes: base
                )
            }
        }
        return try ORTValue(
            tensorData: data,
            elementType: .float,
            shape: shape.map { NSNumber(value: $0) }
        )
    }

    private static func floats(from value: ORTValue) throws -> [Float] {
        let info = try value.tensorTypeAndShapeInfo()
        guard info.elementType == .float else {
            throw BeatInferenceError.invalidModelOutput(reason: "non-float tensor")
        }
        let data = try value.tensorData()
        let count = data.length / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        let pointer = data.bytes.bindMemory(to: Float.self, capacity: count)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    private static func shape(of value: ORTValue) throws -> [Int] {
        let info = try value.tensorTypeAndShapeInfo()
        return info.shape.map { $0.intValue }
    }
}

// MARK: - Resampling

private enum BeatThisResampler {
    static func resample(
        _ samples: [Float],
        from sourceRate: Double,
        to targetRate: Double
    ) throws -> [Float] {
        guard !samples.isEmpty else {
            throw BeatInferenceError.invalidInput(reason: "empty audio")
        }
        guard sourceRate > 0, targetRate > 0 else {
            throw BeatInferenceError.invalidInput(reason: "invalid sample rate")
        }
        if abs(sourceRate - targetRate) < 0.01 { return samples }

        guard let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sourceRate,
            channels: 1,
            interleaved: false
        ),
        let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: 1,
            interleaved: false
        ),
        let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw BeatInferenceError.inferenceFailed("could not create resampler")
        }

        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: inputFormat,
            frameCapacity: AVAudioFrameCount(samples.count)
        ), let inputChannel = inputBuffer.floatChannelData?[0] else {
            throw BeatInferenceError.inferenceFailed("could not allocate resample input")
        }
        inputBuffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                inputChannel.update(from: base, count: samples.count)
            }
        }

        let ratio = targetRate / sourceRate
        let capacity = AVAudioFrameCount(
            (Double(samples.count) * ratio).rounded(.up)
        ) + 4_096
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: capacity
        ), let outputChannel = outputBuffer.floatChannelData?[0] else {
            throw BeatInferenceError.inferenceFailed("could not allocate resample output")
        }

        var error: NSError?
        var provided = false
        let status = converter.convert(
            to: outputBuffer,
            error: &error
        ) { _, outStatus in
            if provided {
                outStatus.pointee = .endOfStream
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        if let error {
            throw BeatInferenceError.inferenceFailed(
                "resample failed: \(error.localizedDescription)"
            )
        }
        guard status != .error, outputBuffer.frameLength > 0 else {
            throw BeatInferenceError.inferenceFailed("resample produced no audio")
        }
        let count = Int(outputBuffer.frameLength)
        return Array(UnsafeBufferPointer(start: outputChannel, count: count))
    }
}
