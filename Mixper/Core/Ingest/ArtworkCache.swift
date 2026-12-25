import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Best-effort disk cache for downscaled cover art keyed by content SHA-256.
/// Never throws: any decode/I/O problem simply returns `nil` so artwork can
/// never fail or roll back an import.
struct ArtworkCache {
    static let maxDimension: CGFloat = 512
    private static let subdirectory = "Artwork"

    let libraryRoot: URL

    func cachedURL(contentSHA256: String) -> URL? {
        let url = Self.path(for: contentSHA256, libraryRoot: libraryRoot)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func store(data: Data, contentSHA256: String) -> URL? {
        if let existing = cachedURL(contentSHA256: contentSHA256) {
            return existing
        }
        guard let image = Self.decodeImage(data),
              let scaled = Self.downscaled(image),
              let jpeg = Self.encodeJPEG(scaled) else {
            return nil
        }

        let destination = Self.path(for: contentSHA256, libraryRoot: libraryRoot)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try jpeg.write(to: destination, options: .atomic)
        } catch {
            return nil
        }
        return destination
    }

    private static func path(for contentSHA256: String, libraryRoot: URL) -> URL {
        libraryRoot
            .appendingPathComponent(subdirectory, isDirectory: true)
            .appendingPathComponent("\(contentSHA256).jpg")
    }

    private static func decodeImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func downscaled(_ image: CGImage) -> CGImage? {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let longest = max(width, height)
        guard longest > maxDimension else { return image }

        let scale = maxDimension / longest
        let targetWidth = max(1, Int((width * scale).rounded()))
        let targetHeight = max(1, Int((height * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    private static func encodeJPEG(_ image: CGImage) -> Data? {
        guard let output = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
              ) else {
            return nil
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.85
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
