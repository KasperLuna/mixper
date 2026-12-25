import XCTest
import SwiftUI
import AppKit
@testable import Mixper

final class BrandAssetsTests: XCTestCase {
    func testCompiledAssetCatalogIsInBrandBundle() {
        XCTAssertNotNil(BrandAssets.bundle.url(forResource: "Assets", withExtension: "car"))
    }

    func testAccentColorAssetIsBrandCoral() {
        let color = NSColor(named: "AccentColor", bundle: BrandAssets.bundle)?.usingColorSpace(.sRGB)
        XCTAssertNotNil(color)
        XCTAssertEqual(color!.redComponent * 255, 254, accuracy: 1)
        XCTAssertEqual(color!.greenComponent * 255, 81, accuracy: 1)
        XCTAssertEqual(color!.blueComponent * 255, 57, accuracy: 1)
    }

    func testBrandLockupImageLoadsFromBrandBundle() {
        XCTAssertNotNil(BrandAssets.bundle.image(forResource: "BrandLockup"))
    }

    func testBrandWordmarkImageLoadsFromBrandBundle() {
        XCTAssertNotNil(BrandAssets.bundle.image(forResource: "BrandWordmark"))
    }

    func testAppIconHasStandardMacOSMargin() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent(
            "Mixper/Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png"
        )
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        func alpha(x: Int, y: Int) -> CGFloat {
            rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
        }
        XCTAssertEqual(alpha(x: 0, y: 0), 0, accuracy: 0.01)
        XCTAssertEqual(alpha(x: width - 1, y: height - 1), 0, accuracy: 0.01)
        var left = 0
        while left < width && alpha(x: left, y: height / 2) < 0.9 {
            left += 1
        }
        let margin = Double(left) / Double(width)
        XCTAssertGreaterThanOrEqual(margin, 0.08)
        XCTAssertLessThanOrEqual(margin, 0.12)
    }
}
