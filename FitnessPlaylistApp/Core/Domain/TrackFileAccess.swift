import Foundation
import AppKit

struct TrackFileLocation: Equatable {
    enum Kind: String {
        case managedCopy = "Managed copy"
        case reference = "Reference"
    }

    var url: URL
    var kind: Kind
    var label: String { kind.rawValue }
}

enum TrackFileAccess {
    static func location(for track: Track) -> TrackFileLocation {
        switch track.storageMode {
        case .managedCopy(let url):
            return TrackFileLocation(url: url, kind: .managedCopy)
        case .reference(let url):
            return TrackFileLocation(url: url, kind: .reference)
        }
    }

    static func canReveal(
        _ track: Track,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Bool {
        fileExists(location(for: track).url.path)
    }

    static func reveal(_ track: Track, workspace: NSWorkspace = .shared) {
        let url = location(for: track).url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        workspace.activateFileViewerSelecting([url])
    }
}
