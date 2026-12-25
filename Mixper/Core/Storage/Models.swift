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
        case deleted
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
    var deletedAt: Date? = nil
    var comment: String = ""
    var playCount: Int = 0
    var folderID: UUID? = nil
}

struct LibraryFolder: Identifiable, Equatable {
    let id: UUID
    var name: String
    var createdAt: Date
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

struct PlaybackSnapshot: Codable, Equatable {
    var playlistID: UUID
    var itemIndex: Int
    var positionSeconds: Double
    var inCrossfade: Bool
    var savedAt: Date
    /// Logical Playlist Entry for the journaled chunk.
    var entryID: UUID? = nil
    /// Effective Time inside that logical entry (cuts compressed away).
    var effectivePositionSeconds: Double? = nil
    /// Source Time in the Track for the same point (cut-shifted).
    var sourcePositionSeconds: Double? = nil
}

struct SourceFolder: Identifiable, Equatable {
    let id: UUID
    var path: URL
    var mode: StorageModeChoice
    var addedAt: Date
    var lastScanAt: Date?
}

struct WaveformPeaks: Equatable {
    var contentSHA256: String
    var resolvedPeaksPerSecond: Int
    var channels: Int
    var encoding: String
    var data: Data
    var generatedFromSHA256: String
}

struct LibrarySetting: Equatable {
    var key: String
    var value: String
}
