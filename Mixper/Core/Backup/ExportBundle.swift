import Foundation
import GRDB
import ImageIO

// MARK: - Errors

enum ExportBundleError: Error, Equatable {
    case destinationExists(URL)
    case notADirectory(URL)
    case manifestMissing(URL)
    case manifestUnreadable(URL, reason: String)
    case databaseMissing(URL)
    case databaseUnreadable(URL, reason: String)
    case unsupportedSchemaVersion(found: Int, current: Int)
    case libraryExists(URL)
}

// MARK: - Reports

struct MissingFile: Equatable {
    enum Mode: String, Equatable {
        case managedCopy
        case reference
    }

    var trackID: UUID
    var title: String
    var storageMode: Mode
    var path: URL
}

struct ExportSummary: Equatable {
    var bundleURL: URL
    var exportedTrackCount: Int
    var copiedManagedFileCount: Int
    var copiedArtworkCount: Int
    var missingReport: [MissingFile]
}

struct ManagedAudioFailure: Equatable {
    var trackID: UUID
    var relativePath: String
    var expectedSHA256: String
    var actualSHA256: String?
}

struct ArtworkFailure: Equatable {
    var relativePath: String
    var reason: String
}

struct BundleImportSummary: Equatable {
    var bundleURL: URL
    var databaseURL: URL?
    var databaseInstalled: Bool
    var restoredTrackCount: Int
    var restoredPlaylistCount: Int
    var restoredCutCount: Int
    var restoredSegmentCount: Int
    var restoredCueCount: Int
    var restoredEditCount: Int
    var restoredSourceFolderCount: Int
    var restoredAnalysisCount: Int
    var restoredBeatCount: Int
    var copiedManagedFileCount: Int
    var missingReport: [MissingFile]
    var managedAudioFailures: [ManagedAudioFailure]
    var artworkFailures: [ArtworkFailure]
}

// MARK: - Manifest (index/report only; the database stays authoritative)

struct ManifestTrack: Codable, Equatable {
    enum Storage: String, Codable, Equatable {
        case managedCopy
        case reference
    }

    enum Availability: String, Codable, Equatable {
        case present
        case missing
        case deleted
    }

    var id: UUID
    var contentSHA256: String
    var storageMode: Storage
    var relativePath: String?
    var sourcePath: String?
    var title: String
    var artist: String
    var album: String?
    var year: Int?
    var genre: String?
    var durationFrames: Int64
    var sampleRate: Double
    var channelCount: Int
    var status: Availability

    init(
        id: UUID,
        contentSHA256: String,
        storageMode: Storage,
        relativePath: String?,
        sourcePath: String?,
        title: String,
        artist: String,
        album: String?,
        year: Int?,
        genre: String?,
        durationFrames: Int64,
        sampleRate: Double,
        channelCount: Int,
        status: Availability = .present
    ) {
        self.id = id
        self.contentSHA256 = contentSHA256
        self.storageMode = storageMode
        self.relativePath = relativePath
        self.sourcePath = sourcePath
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.genre = genre
        self.durationFrames = durationFrames
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        contentSHA256 = try container.decode(String.self, forKey: .contentSHA256)
        storageMode = try container.decode(Storage.self, forKey: .storageMode)
        relativePath = try container.decodeIfPresent(String.self, forKey: .relativePath)
        sourcePath = try container.decodeIfPresent(String.self, forKey: .sourcePath)
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decode(String.self, forKey: .artist)
        album = try container.decodeIfPresent(String.self, forKey: .album)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        genre = try container.decodeIfPresent(String.self, forKey: .genre)
        durationFrames = try container.decode(Int64.self, forKey: .durationFrames)
        sampleRate = try container.decode(Double.self, forKey: .sampleRate)
        channelCount = try container.decode(Int.self, forKey: .channelCount)
        status = try container.decodeIfPresent(Availability.self, forKey: .status) ?? .present
    }

    private enum CodingKeys: String, CodingKey {
        case id, contentSHA256, storageMode, relativePath, sourcePath, title, artist,
             album, year, genre, durationFrames, sampleRate, channelCount, status
    }
}

struct ManifestPlaylist: Codable, Equatable {
    var id: UUID
    var name: String
    var notes: String
    var autoNormalize: Bool

    init(id: UUID, name: String, notes: String, autoNormalize: Bool = true) {
        self.id = id
        self.name = name
        self.notes = notes
        self.autoNormalize = autoNormalize
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
        autoNormalize = try container.decodeIfPresent(Bool.self, forKey: .autoNormalize) ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, notes, autoNormalize
    }
}

struct ManifestJoin: Codable, Equatable {
    var entryID: UUID
    var playlistID: UUID
    var mode: String
    var outSeconds: Double
    var inSeconds: Double
    var beatSnap: Bool
}

struct ManifestAnalysisKey: Codable, Equatable {
    var contentSHA256: String
    var analyzerVersion: String
}

/// Manifest is an index/report only: inventories name what the database holds
/// so a bundle is self-describing, but the SQLite snapshot is the source of
/// truth and its payloads are never duplicated here.
struct ExportManifest: Codable, Equatable {
    var schemaVersion: Int
    var appVersion: String?
    var exportedAt: Date
    var tracks: [ManifestTrack]
    var playlists: [ManifestPlaylist]
    var itemCount: Int
    var cutIDs: [String]
    var analysisKeys: [ManifestAnalysisKey]
    var beatCount: Int
    var trackSegmentCount: Int
    var playlistCueCount: Int
    var playlistEditCount: Int
    var joins: [ManifestJoin]
    var sourceFolderCount: Int

    static let fileName = "manifest.json"

    init(
        schemaVersion: Int,
        appVersion: String?,
        exportedAt: Date,
        tracks: [ManifestTrack],
        playlists: [ManifestPlaylist] = [],
        itemCount: Int = 0,
        cutIDs: [String] = [],
        analysisKeys: [ManifestAnalysisKey] = [],
        beatCount: Int = 0,
        trackSegmentCount: Int = 0,
        playlistCueCount: Int = 0,
        playlistEditCount: Int = 0,
        joins: [ManifestJoin] = [],
        sourceFolderCount: Int = 0
    ) {
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.tracks = tracks
        self.playlists = playlists
        self.itemCount = itemCount
        self.cutIDs = cutIDs
        self.analysisKeys = analysisKeys
        self.beatCount = beatCount
        self.trackSegmentCount = trackSegmentCount
        self.playlistCueCount = playlistCueCount
        self.playlistEditCount = playlistEditCount
        self.joins = joins
        self.sourceFolderCount = sourceFolderCount
    }

    // Bundles are same-app-version artifacts: older exports without the
    // inventory keys decode to empty/zero rather than failing.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        tracks = try container.decodeIfPresent([ManifestTrack].self, forKey: .tracks) ?? []
        playlists = try container.decodeIfPresent([ManifestPlaylist].self, forKey: .playlists) ?? []
        itemCount = try container.decodeIfPresent(Int.self, forKey: .itemCount) ?? 0
        cutIDs = try container.decodeIfPresent([String].self, forKey: .cutIDs) ?? []
        analysisKeys = try container.decodeIfPresent(
            [ManifestAnalysisKey].self,
            forKey: .analysisKeys
        ) ?? []
        beatCount = try container.decodeIfPresent(Int.self, forKey: .beatCount) ?? 0
        trackSegmentCount = try container.decodeIfPresent(
            Int.self,
            forKey: .trackSegmentCount
        ) ?? 0
        playlistCueCount = try container.decodeIfPresent(
            Int.self,
            forKey: .playlistCueCount
        ) ?? 0
        playlistEditCount = try container.decodeIfPresent(
            Int.self,
            forKey: .playlistEditCount
        ) ?? 0
        joins = try container.decodeIfPresent([ManifestJoin].self, forKey: .joins) ?? []
        sourceFolderCount = try container.decodeIfPresent(
            Int.self,
            forKey: .sourceFolderCount
        ) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, appVersion, exportedAt, tracks, playlists, itemCount,
             cutIDs, analysisKeys, beatCount, trackSegmentCount, playlistCueCount,
             playlistEditCount, joins, sourceFolderCount
    }

    static func load(from url: URL) throws -> ExportManifest {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ExportBundleError.manifestMissing(url)
        }
        do {
            let data = try Data(contentsOf: url)
            return try makeDecoder().decode(ExportManifest.self, from: data)
        } catch {
            throw ExportBundleError.manifestUnreadable(url, reason: error.localizedDescription)
        }
    }

    func write(to url: URL) throws {
        let data = try Self.makeEncoder().encode(self)
        try data.write(to: url, options: .atomic)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - Export / import

/// Portable library bundle: a `VACUUM INTO` database snapshot, the managed
/// audio and cached artwork, plus a manifest index. The database is the source
/// of truth for playlists, cuts, analyses and beats, so an import restores them
/// verbatim with zero re-analysis. Reference-mode tracks travel as manifest
/// entries only; their bytes are never copied.
struct ExportBundle {
    static let bundleExtension = "fitnesslibrary"
    static let databaseFileName = "library.sqlite"
    static let audioSubdirectory = "Audio"
    static let artworkSubdirectory = "Artwork"
    static let targetDatabaseFileName = "Library.sqlite"

    let store: LibraryStore
    let libraryRoot: URL

    init(store: LibraryStore, libraryRoot: URL) {
        self.store = store
        self.libraryRoot = libraryRoot
    }

    // MARK: - Export

    @discardableResult
    func export(to bundleURL: URL) throws -> ExportSummary {
        let fileManager = FileManager.default
        let parent = bundleURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        guard !fileManager.fileExists(atPath: bundleURL.path) else {
            throw ExportBundleError.destinationExists(bundleURL)
        }

        let staging = parent.appendingPathComponent(
            ".\(bundleURL.lastPathComponent).staging-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        let tracks = try loadTrackRows()
        var summary = ExportSummary(
            bundleURL: bundleURL,
            exportedTrackCount: tracks.count,
            copiedManagedFileCount: 0,
            copiedArtworkCount: 0,
            missingReport: []
        )
        var manifestTracks: [ManifestTrack] = []

        for track in tracks {
            let isManaged = track.storageMode == "copy"
            manifestTracks.append(
                ManifestTrack(
                    id: track.id,
                    contentSHA256: track.contentSHA256,
                    storageMode: isManaged ? .managedCopy : .reference,
                    relativePath: isManaged ? track.fileRelPath : nil,
                    sourcePath: track.sourcePath,
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    year: track.year,
                    genre: track.genre,
                    durationFrames: track.durationFrames,
                    sampleRate: track.sampleRate,
                    channelCount: track.channelCount,
                    status: ManifestTrack.Availability(rawValue: track.status) ?? .present
                )
            )

            if isManaged {
                let relativePath = track.fileRelPath
                let sourceURL = relativePath.map { libraryRoot.appendingPathComponent($0) }
                if let relativePath, let sourceURL,
                   fileManager.fileExists(atPath: sourceURL.path) {
                    let destination = staging.appendingPathComponent(relativePath)
                    try fileManager.createDirectory(
                        at: destination.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try fileManager.copyItem(at: sourceURL, to: destination)
                    summary.copiedManagedFileCount += 1
                } else {
                    summary.missingReport.append(
                        MissingFile(
                            trackID: track.id,
                            title: track.title,
                            storageMode: .managedCopy,
                            path: sourceURL ?? URL(fileURLWithPath: track.sourcePath)
                        )
                    )
                }
            } else {
                let sourceURL = URL(fileURLWithPath: track.sourcePath)
                if !fileManager.fileExists(atPath: sourceURL.path) {
                    summary.missingReport.append(
                        MissingFile(
                            trackID: track.id,
                            title: track.title,
                            storageMode: .reference,
                            path: sourceURL
                        )
                    )
                }
            }
        }

        let artworkCache = ArtworkCache(libraryRoot: libraryRoot)
        let artworkRoot = staging.appendingPathComponent(Self.artworkSubdirectory, isDirectory: true)
        var seenHashes = Set<String>()
        for track in tracks where seenHashes.insert(track.contentSHA256).inserted {
            guard let cached = artworkCache.cachedURL(contentSHA256: track.contentSHA256) else {
                continue
            }
            try fileManager.createDirectory(at: artworkRoot, withIntermediateDirectories: true)
            let destination = artworkRoot.appendingPathComponent(cached.lastPathComponent)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            try fileManager.copyItem(at: cached, to: destination)
            summary.copiedArtworkCount += 1
        }

        try store.backup(to: staging.appendingPathComponent(Self.databaseFileName))

        let inventory = try loadInventory()
        let manifest = ExportManifest(
            schemaVersion: LibraryStore.schemaVersion,
            appVersion: Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString"
            ) as? String,
            exportedAt: Date(),
            tracks: manifestTracks,
            playlists: inventory.playlists,
            itemCount: inventory.itemCount,
            cutIDs: inventory.cutIDs,
            analysisKeys: inventory.analysisKeys,
            beatCount: inventory.beatCount,
            trackSegmentCount: inventory.trackSegmentCount,
            playlistCueCount: inventory.playlistCueCount,
            playlistEditCount: inventory.playlistEditCount,
            joins: inventory.joins,
            sourceFolderCount: inventory.sourceFolderCount
        )
        try manifest.write(to: staging.appendingPathComponent(ExportManifest.fileName))

        try fileManager.moveItem(at: staging, to: bundleURL)
        return summary
    }

    // MARK: - Import

    @discardableResult
    static func importBundle(
        at bundleURL: URL,
        into libraryRoot: URL,
        replacingExisting: Bool = false
    ) throws -> BundleImportSummary {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: bundleURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ExportBundleError.notADirectory(bundleURL)
        }

        let targetDatabaseURL = libraryRoot.appendingPathComponent(targetDatabaseFileName)
        if !replacingExisting, fileManager.fileExists(atPath: targetDatabaseURL.path) {
            throw ExportBundleError.libraryExists(targetDatabaseURL)
        }

        let manifest = try ExportManifest.load(
            from: bundleURL.appendingPathComponent(ExportManifest.fileName)
        )
        let currentVersion = LibraryStore.schemaVersion
        guard manifest.schemaVersion <= currentVersion else {
            throw ExportBundleError.unsupportedSchemaVersion(
                found: manifest.schemaVersion,
                current: currentVersion
            )
        }

        let bundleDatabaseURL = bundleURL.appendingPathComponent(databaseFileName)
        guard fileManager.fileExists(atPath: bundleDatabaseURL.path) else {
            throw ExportBundleError.databaseMissing(bundleDatabaseURL)
        }

        try fileManager.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let staging = libraryRoot.appendingPathComponent(
            ".import-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        // Read the bundle database from a staged copy with a normal connection:
        // a read-only connection cannot open a WAL-mode file without its sidecars,
        // and the bundle itself must never be touched.
        let stagedDatabase = staging.appendingPathComponent("imported.sqlite")
        do {
            try fileManager.copyItem(at: bundleDatabaseURL, to: stagedDatabase)
        } catch {
            throw ExportBundleError.databaseUnreadable(
                bundleDatabaseURL,
                reason: error.localizedDescription
            )
        }
        let databaseSummary = try readDatabaseSummary(
            at: stagedDatabase,
            currentSchemaVersion: currentVersion
        )

        var summary = BundleImportSummary(
            bundleURL: bundleURL,
            databaseURL: nil,
            databaseInstalled: false,
            restoredTrackCount: 0,
            restoredPlaylistCount: 0,
            restoredCutCount: 0,
            restoredSegmentCount: 0,
            restoredCueCount: 0,
            restoredEditCount: 0,
            restoredSourceFolderCount: 0,
            restoredAnalysisCount: 0,
            restoredBeatCount: 0,
            copiedManagedFileCount: 0,
            missingReport: [],
            managedAudioFailures: [],
            artworkFailures: []
        )
        var stagedFiles: [(source: URL, destination: URL)] = []

        for track in manifest.tracks {
            switch track.storageMode {
            case .managedCopy:
                let relativePath = track.relativePath ?? ""
                var actualHash: String?
                if !relativePath.isEmpty, isSafeRelativePath(relativePath) {
                    let source = bundleURL.appendingPathComponent(relativePath)
                    let staged = staging.appendingPathComponent(relativePath)
                    if fileManager.fileExists(atPath: source.path) {
                        try fileManager.createDirectory(
                            at: staged.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        do {
                            try fileManager.copyItem(at: source, to: staged)
                            actualHash = try FileIdentity.hashContents(of: staged)
                        } catch {
                            actualHash = nil
                        }
                    }
                    if actualHash == track.contentSHA256 {
                        summary.copiedManagedFileCount += 1
                        stagedFiles.append((
                            source: staged,
                            destination: libraryRoot.appendingPathComponent(relativePath)
                        ))
                    }
                }
                let missingAllowedForUnavailable = track.status != .present
                    && actualHash == nil
                if actualHash != track.contentSHA256 && !missingAllowedForUnavailable {
                    summary.managedAudioFailures.append(
                        ManagedAudioFailure(
                            trackID: track.id,
                            relativePath: relativePath,
                            expectedSHA256: track.contentSHA256,
                            actualSHA256: actualHash
                        )
                    )
                }

            case .reference:
                let sourcePath = track.sourcePath ?? ""
                let sourceURL = URL(fileURLWithPath: sourcePath)
                if sourcePath.isEmpty || !fileManager.fileExists(atPath: sourceURL.path) {
                    summary.missingReport.append(
                        MissingFile(
                            trackID: track.id,
                            title: track.title,
                            storageMode: .reference,
                            path: sourceURL
                        )
                    )
                }
            }
        }

        let bundleArtwork = bundleURL.appendingPathComponent(
            artworkSubdirectory,
            isDirectory: true
        )
        if fileManager.fileExists(atPath: bundleArtwork.path) {
            let artworkFiles = (try? fileManager.contentsOfDirectory(
                at: bundleArtwork,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            for file in artworkFiles where file.pathExtension.lowercased() == "jpg" {
                let relativePath = "\(artworkSubdirectory)/\(file.lastPathComponent)"
                let staged = staging
                    .appendingPathComponent(artworkSubdirectory, isDirectory: true)
                    .appendingPathComponent(file.lastPathComponent)
                try fileManager.createDirectory(
                    at: staged.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try fileManager.copyItem(at: file, to: staged)
                guard isDecodableImage(at: staged) else {
                    summary.artworkFailures.append(
                        ArtworkFailure(
                            relativePath: relativePath,
                            reason: "not a decodable image"
                        )
                    )
                    continue
                }
                stagedFiles.append((
                    source: staged,
                    destination: libraryRoot
                        .appendingPathComponent(artworkSubdirectory, isDirectory: true)
                        .appendingPathComponent(file.lastPathComponent)
                ))
            }
        }

        // No half-restored library: any managed-audio or artwork mismatch
        // aborts the database install.
        guard summary.managedAudioFailures.isEmpty, summary.artworkFailures.isEmpty else {
            return summary
        }

        for file in stagedFiles {
            try fileManager.createDirectory(
                at: file.destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: file.destination.path) {
                try fileManager.removeItem(at: file.destination)
            }
            try fileManager.moveItem(at: file.source, to: file.destination)
        }

        let databaseURL = targetDatabaseURL
        if fileManager.fileExists(atPath: databaseURL.path) {
            try fileManager.removeItem(at: databaseURL)
        }
        try fileManager.moveItem(at: stagedDatabase, to: databaseURL)

        summary.databaseURL = databaseURL
        summary.databaseInstalled = true
        summary.restoredTrackCount = databaseSummary.tracks
        summary.restoredPlaylistCount = databaseSummary.playlists
        summary.restoredCutCount = databaseSummary.cuts
        summary.restoredSegmentCount = databaseSummary.segments
        summary.restoredCueCount = databaseSummary.cues
        summary.restoredEditCount = databaseSummary.edits
        summary.restoredSourceFolderCount = databaseSummary.sourceFolders
        summary.restoredAnalysisCount = databaseSummary.analyses
        summary.restoredBeatCount = databaseSummary.beats
        return summary
    }

    // MARK: - Database inspection

    /// Bundle contents are untrusted input: only relative paths that stay
    /// inside the staging directory may be written.
    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false)
            .contains("..")
    }

    private static func isDecodableImage(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return false
        }
        return CGImageSourceGetCount(source) > 0
    }

    private struct DatabaseSummary {
        var tracks: Int
        var playlists: Int
        var cuts: Int
        var segments: Int
        var cues: Int
        var edits: Int
        var sourceFolders: Int
        var analyses: Int
        var beats: Int
    }

    private static func readDatabaseSummary(
        at url: URL,
        currentSchemaVersion: Int
    ) throws -> DatabaseSummary {
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(path: url.path)
        } catch {
            throw ExportBundleError.databaseUnreadable(url, reason: error.localizedDescription)
        }

        do {
            return try queue.read { db in
                let storedVersion = try String.fetchOne(
                    db,
                    sql: "SELECT value FROM library_setting WHERE key = 'schema_version'"
                ).flatMap(Int.init)
                if let storedVersion, storedVersion > currentSchemaVersion {
                    throw ExportBundleError.unsupportedSchemaVersion(
                        found: storedVersion,
                        current: currentSchemaVersion
                    )
                }
                func count(_ table: String) -> Int {
                    (try? Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)")) ?? 0
                }
                let hardCutCount = (try? Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM playlist_edit WHERE kind = 'hardCut'"
                )) ?? 0
                return DatabaseSummary(
                    tracks: count("track"),
                    playlists: count("playlist"),
                    cuts: hardCutCount,
                    segments: count("track_segment"),
                    cues: count("playlist_cue"),
                    edits: count("playlist_edit"),
                    sourceFolders: count("source_folder"),
                    analyses: count("audio_analysis"),
                    beats: count("beat")
                )
            }
        } catch let error as ExportBundleError {
            throw error
        } catch {
            throw ExportBundleError.databaseUnreadable(
                url,
                reason: error.localizedDescription
            )
        }
    }

    // MARK: - Manifest inventory

    private struct Inventory {
        var playlists: [ManifestPlaylist]
        var itemCount: Int
        var cutIDs: [String]
        var analysisKeys: [ManifestAnalysisKey]
        var beatCount: Int
        var trackSegmentCount: Int
        var playlistCueCount: Int
        var playlistEditCount: Int
        var joins: [ManifestJoin]
        var sourceFolderCount: Int
    }

    private func loadInventory() throws -> Inventory {
        try store.dbWriter.read { db in
            let playlists = try Row.fetchAll(
                db,
                sql: "SELECT id, name, auto_normalize FROM playlist ORDER BY created_at, id"
            ).compactMap { row -> ManifestPlaylist? in
                guard let id = UUID(uuidString: row["id"]) else { return nil }
                let autoNormalize: Bool = row["auto_normalize"]
                return ManifestPlaylist(
                    id: id,
                    name: row["name"],
                    notes: "",
                    autoNormalize: autoNormalize
                )
            }
            let itemCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM playlist_entry"
            ) ?? 0
            let cutIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM playlist_edit WHERE kind = 'hardCut' ORDER BY id"
            )
            let analysisKeys = try Row.fetchAll(
                db,
                sql: """
                SELECT content_sha256, analyzer_version FROM audio_analysis
                ORDER BY content_sha256, analyzer_version
                """
            ).map { row in
                ManifestAnalysisKey(
                    contentSHA256: row["content_sha256"],
                    analyzerVersion: row["analyzer_version"]
                )
            }
            let beatCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM beat") ?? 0
            let trackSegmentCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM track_segment"
            ) ?? 0
            let playlistCueCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM playlist_cue"
            ) ?? 0
            let playlistEditCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM playlist_edit"
            ) ?? 0
            let joins = try Row.fetchAll(
                db,
                sql: """
                SELECT id, playlist_id, join_mode, join_out_seconds,
                       join_in_seconds, join_beat_snap
                FROM playlist_entry
                ORDER BY playlist_id, position, id
                """
            ).compactMap { row -> ManifestJoin? in
                guard let entryID = UUID(uuidString: row["id"]),
                      let playlistID = UUID(uuidString: row["playlist_id"]) else {
                    return nil
                }
                let outSeconds: Double = row["join_out_seconds"]
                let inSeconds: Double = row["join_in_seconds"]
                let beatSnap: Bool = row["join_beat_snap"]
                return ManifestJoin(
                    entryID: entryID,
                    playlistID: playlistID,
                    mode: row["join_mode"],
                    outSeconds: outSeconds,
                    inSeconds: inSeconds,
                    beatSnap: beatSnap
                )
            }
            let sourceFolderCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM source_folder"
            ) ?? 0
            return Inventory(
                playlists: playlists,
                itemCount: itemCount,
                cutIDs: cutIDs,
                analysisKeys: analysisKeys,
                beatCount: beatCount,
                trackSegmentCount: trackSegmentCount,
                playlistCueCount: playlistCueCount,
                playlistEditCount: playlistEditCount,
                joins: joins,
                sourceFolderCount: sourceFolderCount
            )
        }
    }

    // MARK: - Source rows

    private struct TrackRow {
        var id: UUID
        var contentSHA256: String
        var title: String
        var artist: String
        var album: String?
        var year: Int?
        var genre: String?
        var durationFrames: Int64
        var sampleRate: Double
        var channelCount: Int
        var storageMode: String
        var sourcePath: String
        var fileRelPath: String?
        var status: String
    }

    private func loadTrackRows() throws -> [TrackRow] {
        try store.dbWriter.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM track ORDER BY imported_at, id"
            ).compactMap { row in
                guard let id = UUID(uuidString: row["id"]) else { return nil }
                return TrackRow(
                    id: id,
                    contentSHA256: row["content_sha256"],
                    title: row["title"],
                    artist: row["artist"],
                    album: row["album"],
                    year: row["year"],
                    genre: row["genre"],
                    durationFrames: row["duration_frames"],
                    sampleRate: row["sample_rate"],
                    channelCount: row["channel_count"],
                    storageMode: row["storage_mode"],
                    sourcePath: row["source_path"],
                    fileRelPath: row["file_rel_path"],
                    status: row["status"]
                )
            }
        }
    }
}
