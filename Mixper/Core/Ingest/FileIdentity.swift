import Foundation
import CryptoKit

enum FileIdentityError: Error, Equatable {
    case fileUnreadable(URL, reason: String)
    case notARegularFile(URL)
}

/// Content identity for audio files: streaming SHA-256 with a size+mtime fast
/// gate so an unchanged file is never re-read.
struct FileIdentity {
    struct Stamp: Equatable {
        var size: Int64
        var modifiedAt: Date
    }

    static let chunkSize = 64 * 1024

    private var cache: [String: (stamp: Stamp, digest: String)] = [:]

    mutating func sha256(of url: URL) throws -> String {
        let path = url.standardizedFileURL.path
        let stamp = try Self.stamp(of: url)
        if let cached = cache[path], cached.stamp == stamp {
            return cached.digest
        }
        let digest = try Self.hashContents(of: url)
        cache[path] = (stamp: stamp, digest: digest)
        return digest
    }

    static func stamp(of url: URL) throws -> Stamp {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            )
        } catch {
            throw FileIdentityError.fileUnreadable(url, reason: error.localizedDescription)
        }
        guard values.isRegularFile == true else {
            throw FileIdentityError.notARegularFile(url)
        }
        return Stamp(
            size: Int64(values.fileSize ?? 0),
            modifiedAt: values.contentModificationDate ?? .distantPast
        )
    }

    static func hashContents(of url: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw FileIdentityError.fileUnreadable(url, reason: error.localizedDescription)
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: chunkSize)
            } catch {
                throw FileIdentityError.fileUnreadable(url, reason: error.localizedDescription)
            }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
