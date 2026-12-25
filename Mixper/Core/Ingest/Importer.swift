import Foundation
import AVFoundation
import GRDB

enum StorageModeChoice: Equatable {
    case copyDefault
    case reference
}

enum ImportError: Error, Equatable {
    case undecodable(url: URL, reason: String)
    case copyFailed(url: URL, reason: String)
}

enum RelinkError: Error, Equatable {
    case trackNotFound(UUID)
    case contentHashMismatch(trackID: UUID, expected: String, actual: String)
}

struct ImportReport {
    var importedTrackIDs: [UUID] = []
    var revivedTrackIDs: [UUID] = []
    var undecodable: [(URL, reason: String)] = []
    var duplicatesByHash: [UUID] = []

    var importedIDCount: Int { importedTrackIDs.count }
}

/// UI-facing summary: file names + reasons for anything that did not import,
/// so a failed file is always named and never silently skipped.
struct ImportSummary {
    var importedTrackIDs: [UUID] = []
    var revivedTrackIDs: [UUID] = []
    var duplicateTrackIDs: [UUID] = []
    var undecodable: [(url: URL, reason: String)] = []

    var hasFailures: Bool { !undecodable.isEmpty }

    var failureLines: [String] {
        undecodable.map { "\($0.url.lastPathComponent): \($0.reason)" }
    }
}

extension ImportSummary {
    var hasNewTracks: Bool {
        !importedTrackIDs.isEmpty || !revivedTrackIDs.isEmpty
    }

    var resultLines: [String] {
        var lines: [String] = []
        if !importedTrackIDs.isEmpty {
            let count = importedTrackIDs.count
            lines.append("Added \(count) \(count == 1 ? "Track" : "Tracks").")
        }
        if !revivedTrackIDs.isEmpty {
            let count = revivedTrackIDs.count
            lines.append("Restored \(count) deleted \(count == 1 ? "Track" : "Tracks").")
        }
        if !duplicateTrackIDs.isEmpty {
            let count = duplicateTrackIDs.count
            lines.append("Skipped \(count) duplicate \(count == 1 ? "file" : "files").")
        }
        return lines.isEmpty ? ["No new audio files found."] : lines
    }

    var feedbackTitle: String {
        hasFailures ? "Import finished with issues" : "Import finished"
    }

    var feedbackLines: [String] {
        resultLines + failureLines.map { "Could not import \($0)" }
    }
}

enum TrackReconcileResult: Equatable {
    case present(trackID: UUID)
    case relinked(trackID: UUID, movedTo: URL)
    case missing(trackID: UUID, name: String)
}

struct ReconciliationReport {
    var results: [TrackReconcileResult]

    var present: [TrackReconcileResult] {
        results.filter { if case .present = $0 { return true } else { return false } }
    }

    var relinked: [TrackReconcileResult] {
        results.filter { if case .relinked = $0 { return true } else { return false } }
    }

    var missing: [TrackReconcileResult] {
        results.filter { if case .missing = $0 { return true } else { return false } }
    }
}

/// Hybrid copy/reference ingest. Files are identified by content SHA-256, copied
/// in chunks (never loaded whole into RAM), and probed through AVFoundation.
final class Importer {
    static let audioSubdirectory = "Audio"
    private static let copyChunkSize = 64 * 1024
    private static let decodeProbeFrames: AVAudioFrameCount = 4096

    private let store: LibraryStore
    private let libraryRoot: URL
    private var identity: FileIdentity
    private let artworkCache: ArtworkCache
    private let fileManager = FileManager.default

    init(store: LibraryStore, libraryRoot: URL, identity: FileIdentity = FileIdentity()) {
        self.store = store
        self.libraryRoot = libraryRoot
        self.identity = identity
        self.artworkCache = ArtworkCache(libraryRoot: libraryRoot)
    }

    /// Pure embedded-BPM parser: accepts plain numeric strings only. Tags like
    /// "128", "128.0" and " 128.5 " parse; anything else ("128 BPM", "") is nil.
    static func parseBPMTag(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value > 0 else { return nil }
        return value
    }

    // MARK: - Import

    private enum ImportDisposition {
        case imported
        case revived
        case duplicate
        case suppressedDeleted
    }

    func importFile(at url: URL, mode: StorageModeChoice) throws -> Track {
        try performImport(at: url, mode: mode, allowDeletedRevival: true).track
    }

    /// `allowDeletedRevival` is true only for explicit user imports/downloads.
    /// Source-folder scans pass false so a deleted Track can never be revived by
    /// a scan even if deletion races the prefilter.
    func importBatch(
        at urls: [URL],
        mode: StorageModeChoice,
        allowDeletedRevival: Bool = true
    ) -> ImportReport {
        var report = ImportReport()
        for url in urls {
            do {
                let outcome = try performImport(
                    at: url,
                    mode: mode,
                    allowDeletedRevival: allowDeletedRevival
                )
                switch outcome.disposition {
                case .imported:
                    report.importedTrackIDs.append(outcome.track.id)
                case .revived:
                    report.revivedTrackIDs.append(outcome.track.id)
                case .duplicate:
                    report.duplicatesByHash.append(outcome.track.id)
                case .suppressedDeleted:
                    break
                }
            } catch {
                report.undecodable.append((url, Self.reason(for: error)))
            }
        }
        return report
    }

    private func performImport(
        at url: URL,
        mode: StorageModeChoice,
        allowDeletedRevival: Bool
    ) throws -> (track: Track, disposition: ImportDisposition) {
        let sourceURL = url.standardizedFileURL
        guard SourceFolderScanner.isSupportedAudioFile(sourceURL) else {
            throw ImportError.undecodable(url: sourceURL, reason: "not a supported audio file")
        }
        let hash = try identity.sha256(of: sourceURL)

        if let existing = try existingTrack(contentSHA256: hash) {
            if existing.status == .present {
                return (existing, .duplicate)
            }
            if existing.status == .deleted, !allowDeletedRevival {
                return (existing, .suppressedDeleted)
            }
            let revived = try revive(existing, from: sourceURL, mode: mode)
            return (revived, .revived)
        }

        let probe = try probeAudio(at: sourceURL, contentSHA256: hash)
        let now = Date()
        let storageMode: StorageMode
        let relPath: String?

        switch mode {
        case .copyDefault:
            let copied = try copyIntoLibrary(
                sourceURL: sourceURL,
                hash: hash,
                fileExtension: probe.fileExtension
            )
            storageMode = .managedCopy(copied.url)
            relPath = copied.relPath
        case .reference:
            storageMode = .reference(sourceURL)
            relPath = nil
        }

        let track = Track(
            id: UUID(),
            contentSHA256: hash,
            title: probe.title,
            artist: probe.artist,
            album: probe.album,
            year: probe.year,
            genre: probe.genre,
            durationFrames: probe.durationFrames,
            sampleRate: probe.sampleRate,
            channelCount: probe.channelCount,
            storageMode: storageMode,
            sourcePath: sourceURL,
            status: .present,
            missingSince: nil,
            importedAt: now,
            bpmTag: probe.bpmTag
        )
        try insert(track, fileRelPath: relPath)
        return (track, .imported)
    }

    /// Revives a deleted or missing row for identical content, preserving its
    /// identity, metadata, and Segments while refreshing its location.
    private func revive(
        _ existing: Track,
        from sourceURL: URL,
        mode: StorageModeChoice
    ) throws -> Track {
        var track = existing
        let relPath: String?
        switch mode {
        case .copyDefault:
            let copied = try copyIntoLibrary(
                sourceURL: sourceURL,
                hash: existing.contentSHA256,
                fileExtension: sourceURL.pathExtension.lowercased()
            )
            track.storageMode = .managedCopy(copied.url)
            relPath = copied.relPath
        case .reference:
            track.storageMode = .reference(sourceURL)
            relPath = nil
        }
        track.sourcePath = sourceURL
        track.status = .present
        track.missingSince = nil
        track.deletedAt = nil
        try updateRevivedTrack(track, fileRelPath: relPath)
        return track
    }

    /// Explicit restore of a deleted Track. Verifies exact content identity,
    /// preserves metadata/Segments/Cues/Edits, keeps Reference mode as a
    /// reference, and keeps managed copies in the managed Library.
    func restoreDeletedTrack(trackID: UUID, from sourceURL: URL) throws -> Track {
        guard let existing = try trackRow(id: trackID) else {
            throw TrackRestoreError.trackNotFound
        }
        guard existing.status == .deleted else {
            throw TrackRestoreError.notDeleted
        }
        let standardized = sourceURL.standardizedFileURL
        let actualHash: String
        do {
            actualHash = try identity.sha256(of: standardized)
        } catch {
            throw TrackRestoreError.fileUnreadable(standardized, Self.reason(for: error))
        }
        guard actualHash == existing.contentSHA256 else {
            throw TrackRestoreError.contentMismatch(
                expected: existing.contentSHA256,
                actual: actualHash
            )
        }

        var restored = existing
        restored.status = .present
        restored.missingSince = nil
        restored.deletedAt = nil
        let relPath: String?
        switch existing.storageMode {
        case let .managedCopy(currentURL):
            if currentURL.standardizedFileURL == standardized {
                relPath = relativePath(for: currentURL)
            } else {
                var copied = try copyIntoLibrary(
                    sourceURL: standardized,
                    hash: existing.contentSHA256,
                    fileExtension: standardized.pathExtension.lowercased()
                )
                var copiedHash = try identity.sha256(of: copied.url)
                if copiedHash != existing.contentSHA256 {
                    // A pre-existing content-addressed destination was corrupt.
                    // It lives inside the managed Library Audio tree, so remove
                    // it and copy once more from the hash-verified candidate.
                    try? fileManager.removeItem(at: copied.url)
                    copied = try copyIntoLibrary(
                        sourceURL: standardized,
                        hash: existing.contentSHA256,
                        fileExtension: standardized.pathExtension.lowercased()
                    )
                    copiedHash = try identity.sha256(of: copied.url)
                }
                guard copiedHash == existing.contentSHA256 else {
                    throw TrackRestoreError.copyFailed("copied file hash mismatch")
                }
                restored.storageMode = .managedCopy(copied.url)
                restored.sourcePath = standardized
                relPath = copied.relPath
            }
        case .reference:
            restored.storageMode = .reference(standardized)
            restored.sourcePath = standardized
            relPath = nil
        }
        try updateRevivedTrack(restored, fileRelPath: relPath)
        return restored
    }

    // MARK: - Relink

    /// Relinks an existing (possibly deleted or missing) Track row to content
    /// only when the exact content hash matches. Metadata and Segments stay
    /// untouched; identity is preserved.
    func relink(trackID: UUID, to url: URL, mode: StorageModeChoice) throws -> Track {
        let sourceURL = url.standardizedFileURL
        guard let existing = try trackRow(id: trackID) else {
            throw RelinkError.trackNotFound(trackID)
        }
        let hash = try identity.sha256(of: sourceURL)
        guard hash == existing.contentSHA256 else {
            throw RelinkError.contentHashMismatch(
                trackID: trackID,
                expected: existing.contentSHA256,
                actual: hash
            )
        }
        return try revive(existing, from: sourceURL, mode: mode)
    }

    private func updateRevivedTrack(_ track: Track, fileRelPath: String?) throws {
        let modeRaw: String
        switch track.storageMode {
        case .managedCopy: modeRaw = "copy"
        case .reference: modeRaw = "reference"
        }
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                UPDATE track
                SET storage_mode = ?,
                    source_path = ?,
                    file_rel_path = ?,
                    status = ?,
                    missing_since = NULL,
                    deleted_at = NULL
                WHERE id = ?
                """,
                arguments: [
                    modeRaw,
                    track.sourcePath.path,
                    fileRelPath,
                    Track.Status.present.rawValue,
                    track.id.uuidString
                ]
            )
        }
    }

    // MARK: - Reconciliation

    func reconcile() throws -> ReconciliationReport {
        let tracks = try allTracks()
        var results: [TrackReconcileResult] = []

        for var track in tracks where track.status != .deleted {
            let currentURL = locationURL(for: track)
            let currentHash = try? identity.sha256(of: currentURL)

            if fileManager.fileExists(atPath: currentURL.path),
               currentHash == track.contentSHA256 {
                if track.status != .present {
                    track.status = .present
                    track.missingSince = nil
                    try updateStatus(for: track)
                }
                results.append(.present(trackID: track.id))
                continue
            }

            if let relocated = try relocate(track: track, excluding: currentURL) {
                try updateLocation(for: track, to: relocated)
                if track.status != .present {
                    track.status = .present
                    track.missingSince = nil
                    try updateStatus(for: track)
                }
                results.append(.relinked(trackID: track.id, movedTo: relocated))
                continue
            }

            if track.status != .missing {
                track.status = .missing
                track.missingSince = Date()
                try updateStatus(for: track)
            }
            results.append(.missing(trackID: track.id, name: missingName(for: track)))
        }

        return ReconciliationReport(results: results)
    }

    private func relocate(track: Track, excluding currentURL: URL) throws -> URL? {
        for candidate in try candidateFiles(for: track)
        where candidate.standardizedFileURL != currentURL.standardizedFileURL {
            guard let hash = try? identity.sha256(of: candidate) else { continue }
            if hash == track.contentSHA256 {
                return candidate
            }
        }
        return nil
    }

    // honey: relink scans the library audio root (copy) or the source directory
    // (reference); fine for a personal library, index if it grows past 10^4 files.
    private func candidateFiles(for track: Track) throws -> [URL] {
        switch track.storageMode {
        case .managedCopy:
            let audioRoot = libraryRoot
                .appendingPathComponent(Self.audioSubdirectory, isDirectory: true)
            guard let enumerator = fileManager.enumerator(
                at: audioRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { return [] }
            var urls: [URL] = []
            for case let url as URL in enumerator where isAudioCandidate(url) {
                urls.append(url)
            }
            return urls
        case .reference(let url):
            let directory = url.deletingLastPathComponent()
            let contents = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            return contents.filter(isAudioCandidate)
        }
    }

    private func isAudioCandidate(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && ext != "partial"
    }

    private func missingName(for track: Track) -> String {
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        return locationURL(for: track).lastPathComponent
    }

    // MARK: - Probing

    private struct Probe {
        var title: String
        var artist: String
        var album: String?
        var year: Int?
        var genre: String?
        var durationFrames: Int64
        var sampleRate: Double
        var channelCount: Int
        var fileExtension: String
        var bpmTag: Double?
    }

    private struct Metadata {
        var title: String?
        var artist: String?
        var album: String?
        var year: Int?
        var genre: String?
        var bpmTag: Double?
    }

    private func probeAudio(at url: URL, contentSHA256: String) throws -> Probe {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: url)
        } catch {
            throw ImportError.undecodable(
                url: url,
                reason: "unreadable container: \(Self.reason(for: error))"
            )
        }

        let format = audioFile.fileFormat
        let sampleRate = format.sampleRate
        let channelCount = Int(format.channelCount)
        guard sampleRate > 0, channelCount > 0 else {
            throw ImportError.undecodable(
                url: url,
                reason: "invalid audio format (sampleRate: \(sampleRate), channels: \(channelCount))"
            )
        }

        let frames = audioFile.length
        guard frames > 0 else {
            throw ImportError.undecodable(url: url, reason: "no decodable audio frames")
        }

        do {
            let probeFrames = AVAudioFrameCount(min(frames, Int64(Self.decodeProbeFrames)))
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: audioFile.processingFormat,
                frameCapacity: probeFrames
            ) else {
                throw ImportError.undecodable(url: url, reason: "could not allocate decode probe buffer")
            }
            try audioFile.read(into: buffer, frameCount: probeFrames)
            guard buffer.frameLength > 0 else {
                throw ImportError.undecodable(url: url, reason: "decode produced no samples")
            }
        } catch let error as ImportError {
            throw error
        } catch {
            throw ImportError.undecodable(url: url, reason: "decode failed: \(Self.reason(for: error))")
        }

        let asset = AVURLAsset(url: url)
        var items = asset.commonMetadata
        for format in asset.availableMetadataFormats {
            items.append(contentsOf: asset.metadata(forFormat: format))
        }
        let metadata = readMetadata(from: items)
        // Artwork is best-effort and must never affect the import result.
        if let artwork = artworkData(from: items) {
            _ = artworkCache.store(data: artwork, contentSHA256: contentSHA256)
        }
        return Probe(
            title: metadata.title ?? url.deletingPathExtension().lastPathComponent,
            artist: metadata.artist ?? "",
            album: metadata.album,
            year: metadata.year,
            genre: metadata.genre,
            durationFrames: frames,
            sampleRate: sampleRate,
            channelCount: channelCount,
            fileExtension: url.pathExtension.lowercased(),
            bpmTag: metadata.bpmTag
        )
    }

    private func readMetadata(from items: [AVMetadataItem]) -> Metadata {
        Metadata(
            title: stringValue(items, .commonIdentifierTitle),
            artist: stringValue(items, .commonIdentifierArtist),
            album: stringValue(items, .commonIdentifierAlbumName),
            year: yearValue(items, .commonIdentifierCreationDate),
            genre: genreValue(from: items),
            bpmTag: bpmTagValue(from: items)
        )
    }

    /// Genre has no common identifier; scan format-specific items (ID3 TCON,
    /// MP4/iTunes genre keys, QuickTime genre) by identifier/key text.
    private func genreValue(from items: [AVMetadataItem]) -> String? {
        for item in items {
            let keyText = [
                item.identifier?.rawValue ?? "",
                (item.key as? String) ?? ""
            ].joined(separator: " ").lowercased()
            guard keyText.contains("genre")
                || keyText.contains("tcon")
                || keyText.contains("contenttype") else { continue }
            if let string = item.value as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let number = item.numberValue {
                return number.stringValue
            }
        }
        return nil
    }

    /// Best-effort embedded BPM. Matches ID3 TBPM, MP4 `tmpo` and Vorbis BPM
    /// keys by identifier/key text; the value itself goes through the strict
    /// numeric parser so a malformed tag becomes nil, never a bogus BPM.
    private func bpmTagValue(from items: [AVMetadataItem]) -> Double? {
        for item in items {
            let keyText = [
                item.identifier?.rawValue ?? "",
                (item.key as? String) ?? ""
            ].joined(separator: " ").lowercased()
            guard keyText.contains("tbpm")
                || keyText.contains("tmpo")
                || keyText.contains("bpm") else { continue }
            if let number = item.numberValue {
                return Self.parseBPMTag(number.stringValue)
            }
            if let string = item.value as? String {
                return Self.parseBPMTag(string)
            }
        }
        return nil
    }

    private func artworkData(from items: [AVMetadataItem]) -> Data? {
        guard let item = AVMetadataItem.metadataItems(
            from: items,
            filteredByIdentifier: .commonIdentifierArtwork
        ).first else { return nil }
        if let data = item.dataValue, !data.isEmpty { return data }
        if let data = item.value as? Data, !data.isEmpty { return data }
        return nil
    }

    private func stringValue(
        _ items: [AVMetadataItem],
        _ identifier: AVMetadataIdentifier
    ) -> String? {
        guard let item = AVMetadataItem.metadataItems(
            from: items,
            filteredByIdentifier: identifier
        ).first else { return nil }
        if let string = item.value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return item.numberValue?.stringValue
    }

    private func yearValue(
        _ items: [AVMetadataItem],
        _ identifier: AVMetadataIdentifier
    ) -> Int? {
        guard let item = AVMetadataItem.metadataItems(
            from: items,
            filteredByIdentifier: identifier
        ).first else { return nil }
        if let number = item.numberValue { return number.intValue }
        if let string = item.value as? String {
            return Int(String(string.prefix(4)))
        }
        return nil
    }

    // MARK: - Copying

    func copyIntoLibrary(
        sourceURL: URL,
        hash: String,
        fileExtension: String
    ) throws -> (url: URL, relPath: String) {
        let shard = String(hash.prefix(2))
        let directory = libraryRoot
            .appendingPathComponent(Self.audioSubdirectory, isDirectory: true)
            .appendingPathComponent(shard, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let fileName = fileExtension.isEmpty ? hash : "\(hash).\(fileExtension)"
        let destination = directory.appendingPathComponent(fileName)
        let relPath = [Self.audioSubdirectory, shard, fileName].joined(separator: "/")

        if fileManager.fileExists(atPath: destination.path) {
            return (destination, relPath)
        }

        let partial = directory.appendingPathComponent(".\(hash).partial")
        try? fileManager.removeItem(at: partial)
        try streamCopy(from: sourceURL, to: partial)

        if fileManager.fileExists(atPath: destination.path) {
            try? fileManager.removeItem(at: partial)
            return (destination, relPath)
        }

        do {
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw ImportError.copyFailed(url: sourceURL, reason: error.localizedDescription)
        }
        return (destination, relPath)
    }

    private func streamCopy(from source: URL, to destination: URL) throws {
        guard fileManager.createFile(atPath: destination.path, contents: nil) else {
            throw ImportError.copyFailed(url: source, reason: "could not create destination")
        }

        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: source)
        } catch {
            throw ImportError.copyFailed(url: source, reason: error.localizedDescription)
        }
        defer { try? input.close() }

        let output: FileHandle
        do {
            output = try FileHandle(forWritingTo: destination)
        } catch {
            throw ImportError.copyFailed(url: source, reason: error.localizedDescription)
        }
        defer { try? output.close() }

        while true {
            let chunk: Data?
            do {
                chunk = try input.read(upToCount: Self.copyChunkSize)
            } catch {
                throw ImportError.copyFailed(url: source, reason: error.localizedDescription)
            }
            guard let data = chunk, !data.isEmpty else { break }
            do {
                try output.write(contentsOf: data)
            } catch {
                throw ImportError.copyFailed(url: source, reason: error.localizedDescription)
            }
        }
    }

    // MARK: - Persistence

    private func existingTrack(contentSHA256: String) throws -> Track? {
        try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM track WHERE content_sha256 = ?",
                arguments: [contentSHA256]
            ) else { return nil }
            return track(from: row)
        }
    }

    private func trackRow(id: UUID) throws -> Track? {
        try store.dbWriter.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT * FROM track WHERE id = ?",
                arguments: [id.uuidString]
            ) else { return nil }
            return track(from: row)
        }
    }

    private func allTracks() throws -> [Track] {
        try store.dbWriter.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM track").compactMap { track(from: $0) }
        }
    }

    private func track(from row: Row) -> Track? {
        guard let id = UUID(uuidString: row["id"]) else { return nil }
        let sourcePath: String = row["source_path"]
        let modeRaw: String = row["storage_mode"]
        let relPath: String? = row["file_rel_path"]

        let storageMode: StorageMode
        if modeRaw == "copy" {
            let absolute = relPath.map { libraryRoot.appendingPathComponent($0) }
                ?? URL(fileURLWithPath: sourcePath)
            storageMode = .managedCopy(absolute)
        } else {
            storageMode = .reference(URL(fileURLWithPath: sourcePath))
        }

        let statusRaw: String = row["status"]
        let importedAtRaw: Int64 = row["imported_at"]
        let missingSinceRaw: Int64? = row["missing_since"]
        let deletedAtRaw: Int64? = row["deleted_at"]

        return Track(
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
            storageMode: storageMode,
            sourcePath: URL(fileURLWithPath: sourcePath),
            status: Track.Status(rawValue: statusRaw) ?? .present,
            missingSince: missingSinceRaw.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            importedAt: Date(timeIntervalSince1970: TimeInterval(importedAtRaw)),
            bpmTag: row["bpm_tag"],
            deletedAt: deletedAtRaw.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    private func insert(_ track: Track, fileRelPath: String?) throws {
        let modeRaw: String
        switch track.storageMode {
        case .managedCopy: modeRaw = "copy"
        case .reference: modeRaw = "reference"
        }
        try store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO track (
                    id, content_sha256, title, artist, album, year, genre,
                    duration_frames, sample_rate, channel_count, storage_mode,
                    source_path, file_rel_path, status, missing_since, imported_at,
                    bpm_tag, deleted_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    track.id.uuidString,
                    track.contentSHA256,
                    track.title,
                    track.artist,
                    track.album,
                    track.year,
                    track.genre,
                    track.durationFrames,
                    track.sampleRate,
                    track.channelCount,
                    modeRaw,
                    track.sourcePath.path,
                    fileRelPath,
                    track.status.rawValue,
                    track.missingSince.map { Int64($0.timeIntervalSince1970) },
                    Int64(track.importedAt.timeIntervalSince1970),
                    track.bpmTag,
                    track.deletedAt.map { Int64($0.timeIntervalSince1970) }
                ]
            )
        }
    }

    private func updateStatus(for track: Track) throws {
        try store.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE track SET status = ?, missing_since = ? WHERE id = ?",
                arguments: [
                    track.status.rawValue,
                    track.missingSince.map { Int64($0.timeIntervalSince1970) },
                    track.id.uuidString
                ]
            )
        }
    }

    private func updateLocation(for track: Track, to url: URL) throws {
        switch track.storageMode {
        case .managedCopy:
            try store.dbWriter.write { db in
                try db.execute(
                    sql: "UPDATE track SET file_rel_path = ? WHERE id = ?",
                    arguments: [relativePath(for: url), track.id.uuidString]
                )
            }
        case .reference:
            try store.dbWriter.write { db in
                try db.execute(
                    sql: "UPDATE track SET source_path = ? WHERE id = ?",
                    arguments: [url.path, track.id.uuidString]
                )
            }
        }
    }

    private func locationURL(for track: Track) -> URL {
        switch track.storageMode {
        case .managedCopy(let url), .reference(let url): return url
        }
    }

    private func relativePath(for url: URL) -> String {
        let root = libraryRoot.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        return url.lastPathComponent
    }

    // MARK: - Errors

    private static func reason(for error: Error) -> String {
        if let importError = error as? ImportError {
            switch importError {
            case let .undecodable(_, reason): return reason
            case let .copyFailed(_, reason): return reason
            }
        }
        if let identityError = error as? FileIdentityError {
            switch identityError {
            case let .fileUnreadable(_, reason): return reason
            case let .notARegularFile(url): return "not a regular file: \(url.lastPathComponent)"
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSOSStatusErrorDomain {
            return "OSStatus \(nsError.code)"
        }
        let message = nsError.localizedDescription
        return message.isEmpty ? String(describing: error) : message
    }
}
