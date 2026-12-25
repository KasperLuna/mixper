import XCTest
@testable import Mixper

final class ToolManifestTests: XCTestCase {
    func testManifestUsesHTTPSAndValidSHA256() {
        for spec in ToolManifest.all {
            XCTAssertEqual(spec.url.scheme, "https")
            XCTAssertEqual(spec.sha256.count, 64)
            XCTAssertTrue(spec.sha256.allSatisfy(\.isHexDigit))
            XCTAssertGreaterThan(spec.approximateBytes, 0)
            XCTAssertFalse(spec.installedFiles.isEmpty)
        }
    }

    func testManifestSpecsAndTotalBytes() {
        XCTAssertEqual(ToolManifest.ytDlp.id, "yt-dlp")
        XCTAssertEqual(ToolManifest.ytDlp.installedFiles, ["yt-dlp"])
        XCTAssertEqual(ToolManifest.ffmpeg.id, "ffmpeg")
        XCTAssertEqual(ToolManifest.ffmpeg.installedFiles, ["ffmpeg", "ffprobe"])
        XCTAssertEqual(ToolManifest.ffmpeg.archive, .zip)
        XCTAssertEqual(ToolManifest.totalApproximateBytes, ToolManifest.ytDlp.approximateBytes + ToolManifest.ffmpeg.approximateBytes)
    }

    func testManifestPinsExactVersionsURLsHashesArchivesAndSizes() {
        XCTAssertEqual(ToolManifest.ytDlp.id, "yt-dlp")
        XCTAssertEqual(ToolManifest.ytDlp.version, "2026.12.12")
        XCTAssertEqual(
            ToolManifest.ytDlp.url.absoluteString,
            "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos"
        )
        XCTAssertEqual(
            ToolManifest.ytDlp.sha256,
            "1f5896e8d8f6a29c97ce1b9831923284cbe852d086a52b9d7286065e5bbed619"
        )
        XCTAssertEqual(ToolManifest.ytDlp.archive, .rawExecutable)
        XCTAssertEqual(ToolManifest.ytDlp.installedFiles, ["yt-dlp"])
        XCTAssertEqual(ToolManifest.ytDlp.approximateBytes, 37_929_376)

        XCTAssertEqual(ToolManifest.ffmpeg.id, "ffmpeg")
        XCTAssertEqual(ToolManifest.ffmpeg.version, "9.1")
        XCTAssertEqual(
            ToolManifest.ffmpeg.url.absoluteString,
            "https://github.com/KasperLuna/mixper/releases/download/tools-ffmpeg-v9.1/ffmpeg-lgpl-universal-macos.zip"
        )
        XCTAssertEqual(
            ToolManifest.ffmpeg.sha256,
            "13e26369806d10eaa1a475713dd05fdf6e2b48cd5954bea4e93ee3385c3abb4c"
        )
        XCTAssertEqual(ToolManifest.ffmpeg.archive, .zip)
        XCTAssertEqual(ToolManifest.ffmpeg.installedFiles, ["ffmpeg", "ffprobe"])
        XCTAssertEqual(ToolManifest.ffmpeg.approximateBytes, 43_006_990)
        XCTAssertEqual(ToolManifest.all, [ToolManifest.ytDlp, ToolManifest.ffmpeg])
    }
}
