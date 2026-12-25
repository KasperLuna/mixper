import Foundation
import AVFoundation
import Accelerate
import GRDB

/// Waveform peak cache helpers.
///
/// The `waveform_peaks` table's primary key is
/// `(content_sha256, resolved_peaks_per_second)`, so a new content hash
/// naturally invalidates old rows and different resolutions coexist.
///
/// Encoding: mono (`channels == 1`), stored as consecutive little-endian
/// `Int16` `(min, max)` pairs — one pair per `1 / resolvedPeaksPerSecond`
/// bucket. Mono folding averages all channels of the decoded buffer.
extension WaveformPeaks {
    static let defaultPeaksPerSecond = 20
    static let maxPeaksPerSecond = 200
    static let encoding = "minmax-int16-le"

    static func cappedResolution(_ requested: Int) -> Int {
        min(max(requested, 1), maxPeaksPerSecond)
    }

    static func peaks(
        for contentSHA256: String,
        resolvedPeaksPerSecond: Int,
        in store: LibraryStore
    ) throws -> WaveformPeaks? {
        let resolution = cappedResolution(resolvedPeaksPerSecond)
        return try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: """
                SELECT content_sha256, resolved_peaks_per_second, channels,
                       encoding, data, generated_from_sha256
                FROM waveform_peaks
                WHERE content_sha256 = ? AND resolved_peaks_per_second = ?
                """,
                arguments: [contentSHA256, resolution]
            ) else { return nil }
            let data: Data = row["data"]
            return WaveformPeaks(
                contentSHA256: row["content_sha256"],
                resolvedPeaksPerSecond: row["resolved_peaks_per_second"],
                channels: row["channels"],
                encoding: row["encoding"],
                data: data,
                generatedFromSHA256: row["generated_from_sha256"]
            )
        }
    }

    struct Bucket: Equatable {
        var minimum: Float
        var maximum: Float
    }

    func bucketValues() -> [Bucket] {
        let bytes = [UInt8](data)
        let count = bytes.count / 4
        var buckets: [Bucket] = []
        buckets.reserveCapacity(count)
        for index in 0..<count {
            let offset = index * 4
            let minimumRaw = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            let maximumRaw = UInt16(bytes[offset + 2]) | (UInt16(bytes[offset + 3]) << 8)
            buckets.append(
                Bucket(
                    minimum: Float(Int16(bitPattern: minimumRaw)) / 32767,
                    maximum: Float(Int16(bitPattern: maximumRaw)) / 32767
                )
            )
        }
        return buckets
    }

    static func encode(minima: [Int16], maxima: [Int16]) -> Data {
        var data = Data(capacity: minima.count * 4)
        for index in minima.indices {
            withUnsafeBytes(of: minima[index].littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: maxima[index].littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Accumulates one chunk at a time during the shared analysis decode pass.
    /// Feeding it is O(frames); it never retains decoded buffers.
    struct Accumulator {
        private let sampleRate: Double
        private let resolvedPeaksPerSecond: Int
        private var totalFrames: Int64 = 0
        private var currentBucket = -1
        private var currentMinimum: Float = 0
        private var currentMaximum: Float = 0
        private var currentBucketHasSamples = false
        private var minima: [Int16] = []
        private var maxima: [Int16] = []

        init(sampleRate: Double, resolvedPeaksPerSecond: Int) {
            self.sampleRate = max(sampleRate, 1)
            self.resolvedPeaksPerSecond = WaveformPeaks.cappedResolution(resolvedPeaksPerSecond)
        }

        mutating func append(_ buffer: AVAudioPCMBuffer) {
            guard let channels = buffer.floatChannelData else { return }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { return }
            let channelCount = max(Int(buffer.format.channelCount), 1)

            var mono = Array(UnsafeBufferPointer(start: channels[0], count: frameLength))
            if channelCount > 1 {
                let count = vDSP_Length(frameLength)
                for channel in 1..<channelCount {
                    vDSP_vadd(mono, 1, channels[channel], 1, &mono, 1, count)
                }
                var scale = 1 / Float(channelCount)
                vDSP_vsmul(mono, 1, &scale, &mono, 1, count)
            }

            var offset = 0
            while offset < frameLength {
                let globalFrame = totalFrames + Int64(offset)
                let bucket = bucketIndex(forFrame: globalFrame)
                advance(to: bucket)

                let nextBucketFrame = Int64(
                    (Double(bucket + 1) * sampleRate / Double(resolvedPeaksPerSecond)).rounded(.up)
                )
                let remainingInBucket = max(1, Int(nextBucketFrame - globalFrame))
                let count = min(frameLength - offset, remainingInBucket)

                var chunkMinimum: Float = 0
                var chunkMaximum: Float = 0
                mono.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    vDSP_minv(base + offset, 1, &chunkMinimum, vDSP_Length(count))
                    vDSP_maxv(base + offset, 1, &chunkMaximum, vDSP_Length(count))
                }
                if currentBucketHasSamples {
                    currentMinimum = min(currentMinimum, chunkMinimum)
                    currentMaximum = max(currentMaximum, chunkMaximum)
                } else {
                    currentMinimum = chunkMinimum
                    currentMaximum = chunkMaximum
                    currentBucketHasSamples = true
                }
                offset += count
            }
            totalFrames += Int64(frameLength)
        }

        mutating func finish(contentSHA256: String) -> WaveformPeaks {
            flushCurrentBucket()
            return WaveformPeaks(
                contentSHA256: contentSHA256,
                resolvedPeaksPerSecond: resolvedPeaksPerSecond,
                channels: 1,
                encoding: WaveformPeaks.encoding,
                data: WaveformPeaks.encode(minima: minima, maxima: maxima),
                generatedFromSHA256: contentSHA256
            )
        }

        private func bucketIndex(forFrame frame: Int64) -> Int {
            Int((Double(frame) * Double(resolvedPeaksPerSecond) / sampleRate).rounded(.down))
        }

        private mutating func advance(to bucket: Int) {
            guard bucket != currentBucket else { return }
            flushCurrentBucket()
            var fill = currentBucket + 1
            while fill < bucket {
                minima.append(0)
                maxima.append(0)
                fill += 1
            }
            currentBucket = bucket
            currentBucketHasSamples = false
        }

        private mutating func flushCurrentBucket() {
            guard currentBucket >= 0 else { return }
            minima.append(quantized(currentMinimum))
            maxima.append(quantized(currentMaximum))
        }

        private func quantized(_ value: Float) -> Int16 {
            guard value.isFinite else { return 0 }
            let clamped = min(max(value, -1), 1)
            return Int16((clamped * 32767).rounded())
        }
    }
}
