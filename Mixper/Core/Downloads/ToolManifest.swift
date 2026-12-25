import Foundation

struct ToolSpec: Equatable {
    enum Archive: Equatable {
        case rawExecutable
        case zip
    }

    let id: String
    let version: String
    let url: URL
    let sha256: String
    let archive: Archive
    let installedFiles: [String]
    let approximateBytes: Int
}

enum ToolManifest {
    static let ytDlp = ToolSpec(
        id: "yt-dlp",
        version: "2026.12.12",
        url: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos")!,
        sha256: "1f5896e8d8f6a29c97ce1b9831923284cbe852d086a52b9d7286065e5bbed619",
        archive: .rawExecutable,
        installedFiles: ["yt-dlp"],
        approximateBytes: 37_929_376
    )

    static let ffmpeg = ToolSpec(
        id: "ffmpeg",
        version: "9.1",
        url: URL(string: "https://github.com/KasperLuna/mixper/releases/download/tools-ffmpeg-v9.1/ffmpeg-lgpl-universal-macos.zip")!,
        sha256: "13e26369806d10eaa1a475713dd05fdf6e2b48cd5954bea4e93ee3385c3abb4c",
        archive: .zip,
        installedFiles: ["ffmpeg", "ffprobe"],
        approximateBytes: 43_006_990
    )

    static let all: [ToolSpec] = [ytDlp, ffmpeg]

    static var totalApproximateBytes: Int { all.reduce(0) { $0 + $1.approximateBytes } }
}
