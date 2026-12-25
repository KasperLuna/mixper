import Foundation

/// Recursive file discovery for configured Source Folders.
struct SourceFolderScanner {
    /// Extensions accepted for import and folder scanning (lowercase, no dot).
    static let audioFileExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "wav", "aiff", "aif", "aifc",
        "flac", "caf", "alac"
    ]

    static func isSupportedAudioFile(_ url: URL) -> Bool {
        audioFileExtensions.contains(url.pathExtension.lowercased())
    }

    /// Regular, non-hidden supported audio files under `root`, deterministically
    /// sorted by standardized path. A missing or unreadable root returns `[]`.
    static func audioFileURLs(recursivelyUnder root: URL) -> [URL] {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let enumerator = fileManager.enumerator(
                  at: root,
                  includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var urls: [URL] = []
        for case let url as URL in enumerator {
            guard isSupportedAudioFile(url) else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey])
            guard values?.isRegularFile == true, values?.isHidden != true else { continue }
            urls.append(url.standardizedFileURL)
        }
        return urls.sorted { $0.path < $1.path }
    }
}
