import Foundation

enum PlaylistEntryRole: String, Codable, Equatable {
    case walkIn
    case main
    case walkOut
}

enum JoinMode: String, Codable, Equatable {
    case crossfade
    case fadeOutIn
    case hardCut
}

struct Join: Equatable {
    var mode: JoinMode
    var outSeconds: Double
    var inSeconds: Double
    var beatSnap: Bool

    static let crossfade1s = Join(
        mode: .crossfade,
        outSeconds: 1,
        inSeconds: 1,
        beatSnap: false
    )
}

struct Playlist: Identifiable, Equatable {
    let id: UUID
    var name: String
    var autoNormalize: Bool = true
    var createdAt: Date
    var updatedAt: Date
}

struct PlaylistEntry: Identifiable, Equatable {
    let id: UUID
    var playlistID: UUID
    var trackID: UUID
    var role: PlaylistEntryRole
    var position: Int
    var titleOverride: String?
    var subtitle: String
    var brief: String
    var join: Join
}

struct PlaylistCue: Identifiable, Equatable {
    let id: UUID
    var playlistID: UUID
    var entryID: UUID
    var startSeconds: Double
    var endSeconds: Double?
    var text: String
    var tag: AnnotationTag?
}

enum PlaylistEditKind: String, Codable, Equatable {
    case hardCut
    case level
}

struct PlaylistEdit: Identifiable, Equatable {
    let id: UUID
    var playlistID: UUID
    var entryID: UUID
    var kind: PlaylistEditKind
    var startSeconds: Double
    var endSeconds: Double?
    var gainDB: Double
}
