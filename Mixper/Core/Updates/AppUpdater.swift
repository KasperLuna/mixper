import Foundation
import Combine
import CryptoKit
import AppKit

// MARK: - Feed

/// The `appcast.json` asset attached to the latest GitHub Release.
///
/// JSON shape is fixed (see README "Update mechanism"):
/// `{ version, zipURL, sha256, signature }`, where `sha256` is the lowercase hex
/// digest of the zip bytes and `signature` is the base64 Ed25519 signature over
/// those same bytes.
struct ReleaseFeed: Codable, Equatable {
    var version: String
    var zipURL: String
    var sha256: String
    var signature: String
}

// MARK: - Errors

enum AppUpdaterError: Error, Equatable {
    case unconfiguredKey
    case checksumMismatch(expected: String, actual: String)
    case invalidSignature
    case feedRequestFailed(String)
    case appcastAssetMissing(String)
    case extractionFailed(String)
    case notAnAppBundle(URL)
    case previousVersionCollision(URL)
    case noPreviousVersion(URL)
}

enum UpdateCheckResult: Equatable {
    case frozen
    case upToDate(current: String, latest: String)
    case updateAvailable(ReleaseFeed)
    case failed(String)
}

// MARK: - Seams

protocol ReleaseFeedProviding {
    func latestRelease() async throws -> ReleaseFeed
}

protocol BundleDownloading {
    func download(from url: URL) async throws -> URL
}

/// Returns the `.app` extracted inside `stagingDirectory`.
protocol BundleExtracting {
    func extract(archive: URL, to stagingDirectory: URL) throws -> URL
}

/// Activation + self-termination after a short delay, so a test never exits.
protocol UpdateRelaunching {
    func relaunch(appURL: URL, terminateAfter delay: TimeInterval) throws
}

// MARK: - Production seams

/// GitHub Releases feed for the public app repository.
final class GitHubReleaseFeedProvider: ReleaseFeedProviding {
    static let owner = "KasperLuna"
    static let repo = "mixper"
    static let appcastAssetName = "appcast.json"

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            var name: String
            var browserDownloadURL: URL

            private enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        var assets: [Asset]
    }

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func latestRelease() async throws -> ReleaseFeed {
        let latestURL = URL(string: "https://api.github.com/repos/\(Self.owner)/\(Self.repo)/releases/latest")!
        let releaseData = try await fetch(latestURL, label: "latest release")
        let release: GitHubRelease
        do {
            release = try JSONDecoder().decode(GitHubRelease.self, from: releaseData)
        } catch {
            throw AppUpdaterError.feedRequestFailed("unreadable release JSON: \(error.localizedDescription)")
        }
        guard let asset = release.assets.first(where: { $0.name == Self.appcastAssetName }) else {
            throw AppUpdaterError.appcastAssetMissing(Self.appcastAssetName)
        }
        let feedData = try await fetch(asset.browserDownloadURL, label: Self.appcastAssetName)
        do {
            return try JSONDecoder().decode(ReleaseFeed.self, from: feedData)
        } catch {
            throw AppUpdaterError.feedRequestFailed("unreadable appcast.json: \(error.localizedDescription)")
        }
    }

    private func fetch(_ url: URL, label: String) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw AppUpdaterError.feedRequestFailed("\(label) HTTP \(status)")
        }
        return data
    }
}

final class URLSessionBundleDownloader: BundleDownloading {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func download(from url: URL) async throws -> URL {
        let (temporaryURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw AppUpdaterError.feedRequestFailed("download HTTP \(status)")
        }
        return temporaryURL
    }
}

final class DittoBundleExtractor: BundleExtracting {
    func extract(archive: URL, to stagingDirectory: URL) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, stagingDirectory.path]
        do {
            try process.run()
        } catch {
            throw AppUpdaterError.extractionFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AppUpdaterError.extractionFailed("ditto exited \(process.terminationStatus)")
        }

        let contents = try fileManager.contentsOfDirectory(
            at: stagingDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        guard let app = contents.first(where: { $0.pathExtension == "app" }) else {
            throw AppUpdaterError.notAnAppBundle(stagingDirectory)
        }
        return app
    }
}

final class NSWorkspaceRelauncher: UpdateRelaunching {
    func relaunch(appURL: URL, terminateAfter delay: TimeInterval) throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        DispatchQueue.main.async {
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
                if let error {
                    NSLog("Update relaunch failed: %@", error.localizedDescription)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

// MARK: - AppUpdater

/// Explicit, user-initiated self-update. Nothing here runs on its own: the app
/// asks, downloads, verifies checksum **and** Ed25519 signature, then swaps the
/// bundle while retaining the previous `.app` for rollback.
final class AppUpdater {
    /// Persisted freeze setting. Frozen prompts make zero network calls; a
    /// manual check still proceeds.
    static let freezeDefaultsKey = "Mixper.updatesFrozen"

    /// Base64 raw Ed25519 public key for the release signing key held outside
    /// the repository (`~/.config/mixper/release-ed25519.key`). A placeholder
    /// or any non-32-byte key fails closed.
    static let placeholderPublicKey = "REPLACE_AT_MAC_STEP"
    static let productionPublicKey = "ipPyqMGf7vn2VWFWqb/dlN8NGejCEFE0W04Vr/mv6l4="

    static let previousVersionsDirectoryName = "PreviousVersions"
    static let relaunchTerminateDelay: TimeInterval = 0.5

    private let feedProvider: ReleaseFeedProviding
    private let downloader: BundleDownloading
    private let extractor: BundleExtracting
    private let relauncher: UpdateRelaunching
    private let fileManager: FileManager
    private let defaults: UserDefaults
    private let appBundleURL: URL
    private let currentVersion: String
    private let publicKeyBase64: String

    init(
        appBundleURL: URL = Bundle.main.bundleURL,
        currentVersion: String? = nil,
        feedProvider: ReleaseFeedProviding = GitHubReleaseFeedProvider(),
        downloader: BundleDownloading = URLSessionBundleDownloader(),
        extractor: BundleExtracting = DittoBundleExtractor(),
        relauncher: UpdateRelaunching = NSWorkspaceRelauncher(),
        defaults: UserDefaults = .standard,
        publicKeyBase64: String? = nil,
        fileManager: FileManager = .default
    ) {
        self.appBundleURL = appBundleURL
        self.currentVersion = currentVersion ?? Self.bundleVersion()
        self.feedProvider = feedProvider
        self.downloader = downloader
        self.extractor = extractor
        self.relauncher = relauncher
        self.defaults = defaults
        self.publicKeyBase64 = publicKeyBase64 ?? Self.productionPublicKey
        self.fileManager = fileManager
    }

    // MARK: - Freeze

    var freezeUpdates: Bool {
        get { defaults.bool(forKey: Self.freezeDefaultsKey) }
        set { defaults.set(newValue, forKey: Self.freezeDefaultsKey) }
    }

    // MARK: - Check

    func checkForUpdates(manual: Bool) async -> UpdateCheckResult {
        if freezeUpdates && !manual {
            return .frozen
        }
        do {
            let feed = try await feedProvider.latestRelease()
            if Self.isVersion(feed.version, newerThan: currentVersion) {
                return .updateAvailable(feed)
            }
            return .upToDate(current: currentVersion, latest: feed.version)
        } catch {
            return .failed(String(describing: error))
        }
    }

    // MARK: - Install

    /// Downloads, verifies, extracts and swaps. Any failure before the swap
    /// leaves the running bundle untouched; the temporary archive/staging are
    /// always cleaned up.
    func installUpdate(_ feed: ReleaseFeed) async throws {
        guard let zipURL = URL(string: feed.zipURL) else {
            throw AppUpdaterError.feedRequestFailed("invalid zipURL")
        }
        let archiveURL = try await downloader.download(from: zipURL)
        defer { try? fileManager.removeItem(at: archiveURL) }

        let data: Data
        do {
            data = try Data(contentsOf: archiveURL)
        } catch {
            throw AppUpdaterError.feedRequestFailed(error.localizedDescription)
        }

        let actualSHA256 = Self.sha256Hex(of: data)
        guard actualSHA256.caseInsensitiveCompare(feed.sha256) == .orderedSame else {
            throw AppUpdaterError.checksumMismatch(
                expected: feed.sha256.lowercased(),
                actual: actualSHA256
            )
        }
        try Self.verifySignature(data: data, feed: feed, publicKeyBase64: publicKeyBase64)

        let stagingDirectory = appBundleURL.deletingLastPathComponent()
            .appendingPathComponent(".update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDirectory) }

        let stagedApp = try extractor.extract(archive: archiveURL, to: stagingDirectory)
        guard stagedApp.pathExtension == "app" else {
            throw AppUpdaterError.notAnAppBundle(stagedApp)
        }
        try swapIn(stagedApp, version: currentVersion)
    }

    // MARK: - Rollback

    /// Restores the newest retained previous bundle. The current bundle is
    /// displaced into `PreviousVersions` as `-failed` so a bad update remains
    /// inspectable instead of being destroyed.
    func rollback() throws {
        let parent = appBundleURL.deletingLastPathComponent()
        let previousDirectory = parent.appendingPathComponent(
            Self.previousVersionsDirectoryName,
            isDirectory: true
        )
        let candidates = try previousBundles(in: previousDirectory)
        guard let previous = candidates.first else {
            throw AppUpdaterError.noPreviousVersion(previousDirectory)
        }

        let baseName = appBundleURL.deletingPathExtension().lastPathComponent
        let failedURL = uniqueFailedURL(
            in: previousDirectory,
            baseName: "\(baseName)-\(currentVersion)-failed"
        )

        try fileManager.moveItem(at: appBundleURL, to: failedURL)
        do {
            try fileManager.moveItem(at: previous, to: appBundleURL)
        } catch {
            try? fileManager.moveItem(at: failedURL, to: appBundleURL)
            throw error
        }

        try? relauncher.relaunch(appURL: appBundleURL, terminateAfter: Self.relaunchTerminateDelay)
    }

    // MARK: - Swap

    private func swapIn(_ stagedApp: URL, version: String) throws {
        let parent = appBundleURL.deletingLastPathComponent()
        let previousDirectory = parent.appendingPathComponent(
            Self.previousVersionsDirectoryName,
            isDirectory: true
        )
        let baseName = appBundleURL.deletingPathExtension().lastPathComponent
        let previousURL = previousDirectory.appendingPathComponent(
            "\(baseName)-\(version).app",
            isDirectory: true
        )

        try fileManager.createDirectory(at: previousDirectory, withIntermediateDirectories: true)
        guard !fileManager.fileExists(atPath: previousURL.path) else {
            throw AppUpdaterError.previousVersionCollision(previousURL)
        }

        try fileManager.moveItem(at: appBundleURL, to: previousURL)
        do {
            try fileManager.moveItem(at: stagedApp, to: appBundleURL)
        } catch {
            try? fileManager.moveItem(at: previousURL, to: appBundleURL)
            throw error
        }

        try? relauncher.relaunch(appURL: appBundleURL, terminateAfter: Self.relaunchTerminateDelay)
    }

    // MARK: - Verification

    private static func verifySignature(
        data: Data,
        feed: ReleaseFeed,
        publicKeyBase64: String
    ) throws {
        guard publicKeyBase64 != AppUpdater.placeholderPublicKey,
              let keyData = Data(base64Encoded: publicKeyBase64),
              keyData.count == 32 else {
            throw AppUpdaterError.unconfiguredKey
        }
        guard let signature = Data(base64Encoded: feed.signature) else {
            throw AppUpdaterError.invalidSignature
        }
        let key: Curve25519.Signing.PublicKey
        do {
            key = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
        } catch {
            throw AppUpdaterError.unconfiguredKey
        }
        guard key.isValidSignature(signature, for: data) else {
            throw AppUpdaterError.invalidSignature
        }
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Helpers

    /// Newest by parsed dotted version; modification date only breaks ties.
    private func previousBundles(in directory: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        let contents = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )
        return contents
            .filter { $0.pathExtension == "app" && version(of: $0) != nil }
            .sorted { lhs, rhs in
                if let left = version(of: lhs), let right = version(of: rhs), left != right {
                    return Self.isVersion(left, newerThan: right)
                }
                let leftDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                let rightDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                return leftDate > rightDate
            }
    }

    private func version(of bundle: URL) -> String? {
        let baseName = appBundleURL.deletingPathExtension().lastPathComponent
        let name = bundle.deletingPathExtension().lastPathComponent
        let prefix = "\(baseName)-"
        guard name.hasPrefix(prefix) else { return nil }
        let version = String(name.dropFirst(prefix.count))
        guard !version.isEmpty, !version.contains("-failed") else { return nil }
        return version
    }

    private func uniqueFailedURL(in directory: URL, baseName: String) -> URL {
        var candidate = directory.appendingPathComponent("\(baseName).app", isDirectory: true)
        if fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(
                "\(baseName)-\(UUID().uuidString.prefix(8)).app",
                isDirectory: true
            )
        }
        return candidate
    }

    private static func bundleVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.0.0"
    }

    /// Numeric dotted-version comparison; "2.0.0" is newer than "1.9.9".
    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        func components(_ version: String) -> [Int] {
            version.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        }
        let left = components(candidate)
        let right = components(current)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let lhs = index < left.count ? left[index] : 0
            let rhs = index < right.count ? right[index] : 0
            if lhs != rhs { return lhs > rhs }
        }
        return false
    }
}

// MARK: - UpdateFlowController

/// Testable state machine behind the menu commands. All decisions (Live
/// refusal, frozen semantics, confirm-then-install, rollback, diagnostics)
/// live here; AppKit panels stay in `AppShell`.
@MainActor
final class UpdateFlowController: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case updateAvailable(ReleaseFeed)
        case installing
        case installed(version: String)
        case upToDate(latest: String)
        case failed(String)
        case frozen
    }

    @Published private(set) var state: State = .idle

    let updater: AppUpdater
    var diagnostics: DiagnosticsExport?

    init(updater: AppUpdater, diagnostics: DiagnosticsExport? = nil) {
        self.updater = updater
        self.diagnostics = diagnostics
    }

    var isBusy: Bool {
        switch state {
        case .checking, .installing: return true
        default: return false
        }
    }

    var failureMessage: String? {
        if case let .failed(message) = state { return message }
        return nil
    }

    /// Returns false when refused (Live active or already busy); a refusal
    /// makes no feed call. Frozen manual checks still proceed.
    @discardableResult
    func checkForUpdates(manual: Bool, isLiveActive: Bool) async -> Bool {
        guard !isLiveActive, !isBusy else { return false }
        state = .checking
        switch await updater.checkForUpdates(manual: manual) {
        case .frozen:
            state = .frozen
        case let .upToDate(_, latest):
            state = .upToDate(latest: latest)
        case let .updateAvailable(feed):
            state = .updateAvailable(feed)
        case let .failed(message):
            state = .failed(message)
        }
        return true
    }

    /// Installs the feed currently presented as available.
    @discardableResult
    func installAvailableUpdate() async -> Bool {
        guard case let .updateAvailable(feed) = state else { return false }
        state = .installing
        do {
            try await updater.installUpdate(feed)
            state = .installed(version: feed.version)
            return true
        } catch {
            state = .failed(String(describing: error))
            return false
        }
    }

    @discardableResult
    func rollback() -> Bool {
        do {
            try updater.rollback()
            state = .idle
            return true
        } catch {
            state = .failed(String(describing: error))
            return false
        }
    }

    func exportDiagnostics() throws -> URL {
        guard let diagnostics else {
            throw DiagnosticsExportError.unavailable
        }
        return try diagnostics.makeRedactedLog()
    }

    func dismiss() {
        state = .idle
    }
}
