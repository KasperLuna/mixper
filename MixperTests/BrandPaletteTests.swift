import XCTest
import SwiftUI
import AppKit
@testable import Mixper

final class BrandPaletteTests: XCTestCase {
    func testBrandColorsMatchSpec() {
        assertColor(BrandPalette.accent, red: 254, green: 81, blue: 57)
        assertColor(BrandPalette.navy, red: 5, green: 16, blue: 53)
        assertColor(BrandPalette.alarm, red: 225, green: 29, blue: 72)
    }

    func testLiveBackgroundIsBrandNavy() {
        assertColor(BrandPalette.liveBackground, red: 5, green: 16, blue: 53)
    }

    func testAlarmDiffersFromAccent() {
        let alarm = NSColor(BrandPalette.alarm).usingColorSpace(.sRGB)!
        let accent = NSColor(BrandPalette.accent).usingColorSpace(.sRGB)!
        XCTAssertGreaterThan(abs(alarm.blueComponent - accent.blueComponent), 0.05)
    }

    private func assertColor(
        _ color: Color,
        red: Int,
        green: Int,
        blue: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let ns = NSColor(color).usingColorSpace(.sRGB)!
        XCTAssertEqual(ns.redComponent * 255, Double(red), accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(ns.greenComponent * 255, Double(green), accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(ns.blueComponent * 255, Double(blue), accuracy: 0.5, file: file, line: line)
    }
}
