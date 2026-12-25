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
}
