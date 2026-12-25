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
            return "Enter a valid http(s) URL."
        case let .unsupportedSource(host):
            return "Unsupported source: \(host). Use a YouTube or SoundCloud URL."
        case .spotifyUnsupported:
            return "Spotify audio is DRM-protected and cannot be downloaded. Use a YouTube or SoundCloud URL."
        case let .missingTool(name):
            return "\(name) is required for downloads. Install it (for example with Homebrew: brew install \(name))."
        case let .processFailed(reason):
            return "Download failed: \(reason)"
        case .outputMissing:
            return "Download finished but no audio file was produced."
        }
    }
}

enum DownloadSourceValidator {
    static func validate(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw DownloadError.invalidURL
        }
        if host == "spotify.com" || host.hasSuffix(".spotify.com") {
            throw DownloadError.spotifyUnsupported
        }
        let allowed = host == "youtu.be"
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "soundcloud.com"
            || host.hasSuffix(".soundcloud.com")
        guard allowed else {
            throw DownloadError.unsupportedSource(host)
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
        locator: DownloadToolLocating = PathToolLocator(),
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
