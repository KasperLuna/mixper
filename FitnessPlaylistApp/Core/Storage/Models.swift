import Foundation

enum StorageMode: Equatable {
    case managedCopy(URL)
    case reference(URL)
}

enum BPMState: Equatable {
    case unmeasured
    case measured(confidence: Confidence)
    case noBPM
}

enum Confidence: Equatable {
    case high, medium, low
}

struct Track: Identifiable, Equatable {
    enum Status: String, Equatable {
        case present
        case missing
    }

    let id: UUID
    var contentSHA256: String
    var title: String
    var artist: String
    var album: String?
    var year: Int?
    var genre: String?
    var durationFrames: Int64
    var sampleRate: Double
    var channelCount: Int
    var storageMode: StorageMode
    var sourcePath: URL
    var status: Status
    var missingSince: Date?
    var importedAt: Date
    /// Embedded BPM tag read at ingest (ID3 TBPM / MP4 tmpo / Vorbis BPM).
    var bpmTag: Double?
}

struct AudioAnalysis: Equatable {
    var contentSHA256: String
    var analyzerVersion: String
    var bpmTag: Double?
    var bpmDetected: Double?
    var bpmEffective: Double?
    var bpmState: BPMState
    /// A manual lock pins `bpmEffective` across analyzer-version reanalysis.
    var bpmLocked: Bool
    var octaveAmbiguous: Bool
    var integratedLUFS: Double?
    var truePeakDBTP: Double?
    var appliedGainDB: Double?
    var peakLimited: Bool
    var loudnessShortfallLU: Double?
}

struct Cut: Identifiable, Equatable {
    let id: UUID
    var inFrame: Int64
    var outFrame: Int64
    var fadeInSeconds: Double
    var fadeOutSeconds: Double
}

struct PlaylistItem: Identifiable, Equatable {
    let id: UUID
    var playlistID: UUID
    var position: Int
    var kind: Kind

    enum Kind: Equatable {
        // `nil` means "use the default 4 s crossfade"; Task 8 applies the default.
        case track(trackID: UUID, cutID: UUID?, transitionOutSeconds: Double?)
        case segment(id: UUID, name: String, durationSeconds: Double, childIDs: [UUID])
    }
}

struct PlaybackSnapshot: Codable, Equatable {
    var playlistID: UUID
    var itemIndex: Int
    var positionSeconds: Double
    var inCrossfade: Bool
    var savedAt: Date
}

enum PlaylistKind: String, Equatable {
    case `class`
    case template
}

struct Playlist: Identifiable, Equatable {
    let id: UUID
    var kind: PlaylistKind
    var name: String
    var notes: String
    var templateID: UUID?
    var version: Int
    var createdAt: Date
    var updatedAt: Date
}

struct WaveformPeaks: Equatable {
    var contentSHA256: String
    var resolvedPeaksPerSecond: Int
    var channels: Int
    var encoding: String
    var data: Data
    var generatedFromSHA256: String
}

struct EditEvent: Equatable {
    var seq: Int64?
    var entityType: String
    var entityID: UUID
    var op: String
    var beforeJSON: String?
    var afterJSON: String?
    var at: Date
}

struct ImportSource: Identifiable, Equatable {
    let id: UUID
    var kind: String
    var reference: String
    var importedAt: Date
}

struct LibrarySetting: Equatable {
    var key: String
    var value: String
}
