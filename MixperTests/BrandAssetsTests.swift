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
}
