import Foundation

enum DownloadError: Error, LocalizedError, Equatable {
    case invalidURL
    case unsupportedSource(String)
    case spotifyUnsupported
    case missingTool(String)
    case processFailed(String)
    case outputMissing

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid https URL."
        case let .unsupportedSource(host):
            return "Unsupported source: \(host). Use a SoundCloud or other supported https URL."
        case .spotifyUnsupported:
            return "Spotify audio is DRM-protected and cannot be downloaded. Use a SoundCloud or other supported https URL."
        case .missingTool:
            return "Download tools are not installed. Open Download Audio and choose Update Tools."
        case let .processFailed(reason):
            return "Download failed: \(reason)"
        case .outputMissing:
            return "Download finished but no audio file was produced."
        }
    }

    var offersToolUpdate: Bool {
        switch self {
        case .processFailed, .missingTool:
            return true
        case .invalidURL, .unsupportedSource, .spotifyUnsupported, .outputMissing:
            return false
        }
    }
}

enum DownloadSourceValidator {
    static func validate(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw DownloadError.invalidURL
        }
        if host == "spotify.com" || host.hasSuffix(".spotify.com") {
            throw DownloadError.spotifyUnsupported
        }
    }
}

struct DownloadRequest: Equatable {
    let url: URL
    let destinationFolder: URL
    let bitrateKbps: Int

    init(url: URL, destinationFolder: URL, bitrateKbps: Int = 320) {
        self.url = url
        self.destinationFolder = destinationFolder
        self.bitrateKbps = bitrateKbps
    }
}

protocol DownloadService {
    func download(_ request: DownloadRequest) async throws -> URL
}

protocol DownloadToolLocating {
    func locate(_ name: String) -> URL?
}

protocol DownloadToolRunning {
    func run(executable: URL, arguments: [String]) async throws -> String
}

struct PathToolLocator: DownloadToolLocating {
    private let extraDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    func locate(_ name: String) -> URL? {
        let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        for directory in pathDirectories + extraDirectories {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}

enum ToolSource: Equatable {
    case managed
    case system
}

struct InstalledToolSet: Equatable {
    let source: ToolSource
    let versions: [String: String]
}

protocol DownloadToolSetLocating {
    func locateSet() -> InstalledToolSet?
}

struct InstalledToolSetLocator: DownloadToolSetLocating {
    private let toolsDirectory: URL
    private let fallback: DownloadToolLocating

    init(toolsDirectory: URL, fallback: DownloadToolLocating = PathToolLocator()) {
        self.toolsDirectory = toolsDirectory
        self.fallback = fallback
    }

    func locateSet() -> InstalledToolSet? {
        let manifestURL = toolsDirectory.appendingPathComponent("manifest.json")
        if let manifest = InstalledToolManifest.load(from: manifestURL),
           ToolManifest.all.allSatisfy({ spec in
               spec.installedFiles.allSatisfy { name in
                   FileManager.default.isExecutableFile(
                       atPath: toolsDirectory.appendingPathComponent(name).path
                   )
               }
           }) {
            return InstalledToolSet(source: .managed, versions: manifest.versions)
        }
        guard fallback.locate("yt-dlp") != nil,
              fallback.locate("ffmpeg") != nil else {
            return nil
        }
        return InstalledToolSet(source: .system, versions: [:])
    }
}

struct InstalledToolLocator: DownloadToolLocating {
    private let toolsDirectory: URL
    private let fallback: DownloadToolLocating

    init(toolsDirectory: URL, fallback: DownloadToolLocating = PathToolLocator()) {
        self.toolsDirectory = toolsDirectory
        self.fallback = fallback
    }

    func locate(_ name: String) -> URL? {
        let managed = toolsDirectory.appendingPathComponent(name)
        if FileManager.default.isExecutableFile(atPath: managed.path) {
            return managed
        }
        return fallback.locate(name)
    }
}

struct ProcessToolRunner: DownloadToolRunning {
    func run(executable: URL, arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.terminationHandler = { finished in
                let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errorData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: outputData, encoding: .utf8) ?? ""
                let errorOutput = String(data: errorData, encoding: .utf8) ?? ""
                if finished.terminationStatus == 0 {
                    continuation.resume(returning: output)
                } else {
                    let trimmed = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                    let reason = trimmed.isEmpty
                        ? "\(executable.lastPathComponent) exited with status \(finished.terminationStatus)"
                        : String(trimmed.suffix(600))
                    continuation.resume(throwing: DownloadError.processFailed(reason))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(
                    throwing: DownloadError.processFailed(
                        "Could not run \(executable.lastPathComponent): \(error.localizedDescription)"
                    )
                )
            }
        }
    }
}

/// Explicit user-initiated downloader. Uses local `yt-dlp` + `ffmpeg` if
/// installed; never bundles binaries and never runs without an explicit URL.
struct MediaDownloadService: DownloadService {
    private let locator: DownloadToolLocating
    private let runner: DownloadToolRunning

    init(
        locator: DownloadToolLocating = InstalledToolLocator(
            toolsDirectory: ToolPaths.defaultToolsDirectory()
        ),
        runner: DownloadToolRunning = ProcessToolRunner()
    ) {
        self.locator = locator
        self.runner = runner
    }

    func download(_ request: DownloadRequest) async throws -> URL {
        try DownloadSourceValidator.validate(request.url)
        guard let ytDlp = locator.locate("yt-dlp") else {
            throw DownloadError.missingTool("yt-dlp")
        }
        guard let ffmpeg = locator.locate("ffmpeg") else {
            throw DownloadError.missingTool("ffmpeg")
        }
        let outputTemplate = request.destinationFolder
            .appendingPathComponent("%(title)s.%(ext)s")
            .path
        let arguments = [
            "--no-playlist",
            "--no-progress",
            "--no-simulate",
            "-x",
            "--audio-format", "mp3",
            "--audio-quality", "\(request.bitrateKbps)K",
            "--embed-thumbnail",
            "--add-metadata",
            "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path,
            "-o", outputTemplate,
            "--print", "after_move:filepath",
            request.url.absoluteString
        ]
        let output = try await runner.run(executable: ytDlp, arguments: arguments)
        let path = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last(where: { !$0.isEmpty })
        guard let path, FileManager.default.fileExists(atPath: path) else {
            throw DownloadError.outputMissing
        }
        return URL(fileURLWithPath: path)
    }
}
