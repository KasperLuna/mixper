import Foundation

enum TrackRestoreError: Error, Equatable, LocalizedError {
    case trackNotFound
    case notDeleted
    case contentMismatch(expected: String, actual: String)
    case fileUnreadable(URL, String)
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .trackNotFound:
            return "Track not found."
        case .notDeleted:
            return "Track is not deleted."
        case .contentMismatch:
            return "The selected file is different audio content."
        case let .fileUnreadable(url, reason):
            return "Could not read \(url.lastPathComponent): \(reason)"
        case let .copyFailed(reason):
            return "Could not restore the managed audio copy: \(reason)"
        }
    }
}

enum TrackRestoreOutcome: Equatable {
    case restored(Track)
    case contentMismatch(expected: String, actual: String)
    case failed(String)
}

/// Resolution policy for restoring a deleted Track. Explicit restores never
/// change a Reference into a managed copy and never mutate a source file.
struct TrackRestoreService {
    let repository: LibraryRepository
    let importer: Importer

    /// Finds the first matching-content candidate in deterministic order:
    /// retained Track location, original source path, then configured Source
    /// Folders recursively. Returns nil when the user must Locate the file.
    func locateCandidate(for track: Track) -> URL? {
        var checkedPaths = Set<String>()
        func matches(_ url: URL?) -> URL? {
            guard let url else { return nil }
            let standardized = url.standardizedFileURL
            guard checkedPaths.insert(standardized.path).inserted else { return nil }
            var isDirectory: ObjCBool = false
            var identity = FileIdentity()
            guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  let hash = try? identity.sha256(of: standardized),
                  hash == track.contentSHA256 else { return nil }
            return standardized
        }

        switch track.storageMode {
        case let .managedCopy(url):
            if let found = matches(url) { return found }
            if let found = matches(track.sourcePath) { return found }
        case let .reference(url):
            if let found = matches(url) { return found }
            if let found = matches(track.sourcePath) { return found }
        }

        let folders = (try? repository.loadSourceFolders()) ?? []
        for folder in folders {
            let urls = SourceFolderScanner.audioFileURLs(recursivelyUnder: folder.path)
            for url in urls {
                if let found = matches(url) { return found }
            }
        }
        return nil
    }

    func restore(trackID: UUID, using candidateURL: URL) -> TrackRestoreOutcome {
        do {
            return .restored(
                try importer.restoreDeletedTrack(trackID: trackID, from: candidateURL)
            )
        } catch let error as TrackRestoreError {
            if case let .contentMismatch(expected, actual) = error {
                return .contentMismatch(expected: expected, actual: actual)
            }
            return .failed(error.localizedDescription)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
