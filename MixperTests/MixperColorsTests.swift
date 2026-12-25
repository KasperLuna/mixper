import XCTest
import SwiftUI
import AppKit
@testable import Mixper

final class MixperColorsTests: XCTestCase {
    func testWarningContrastInBothSchemes() {
        assertContrast(MixperColors.warning, light: 6.34, dark: 6.87)
    }

    func testErrorContrastInBothSchemes() {
        assertContrast(MixperColors.error, light: 5.80, dark: 4.67)
    }

    func testSuccessContrastInBothSchemes() {
        assertContrast(MixperColors.success, light: 5.62, dark: 6.63)
    }

    func testInfoContrastInBothSchemes() {
        assertContrast(MixperColors.info, light: 5.96, dark: 5.77)
    }

    func testLiveCurrentRowContrast() {
        let background = MixperColors.liveCurrentRowBackground

        let primary = contrast(
            foregroundColor: MixperColors.liveCurrentRowText.hex(for: .light),
            backgroundColor: background.hex(for: .light)
        )
        XCTAssertEqual(primary, 13.53, accuracy: 0.05)
        XCTAssertGreaterThanOrEqual(primary, 4.5)

        let secondary = contrast(
            foregroundColor: MixperColors.liveCurrentRowSecondaryText.hex(for: .light),
            backgroundColor: background.hex(for: .light)
        )
        XCTAssertEqual(secondary, 8.84, accuracy: 0.05)
        XCTAssertGreaterThanOrEqual(secondary, 4.5)

        let stripe = contrast(
            foregroundColor: MixperColors.liveCurrentRowStripe.hex(for: .light),
            backgroundColor: background.hex(for: .light)
        )
        XCTAssertEqual(stripe, 4.16, accuracy: 0.05)
        XCTAssertGreaterThanOrEqual(stripe, 3.0)
    }

    func testLiveColorsAreFixedAcrossSchemes() {
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            XCTAssertEqual(MixperColors.liveCurrentRowBackground.hex(for: scheme), 0x3F2541)
            XCTAssertEqual(MixperColors.liveCurrentRowText.hex(for: scheme), 0xFFFFFF)
            XCTAssertEqual(MixperColors.liveCurrentRowSecondaryText.hex(for: scheme), 0xD5CFD5)
            XCTAssertEqual(MixperColors.liveCurrentRowStripe.hex(for: scheme), 0xFE5139)
        }
    }

    func testAdaptiveColorHexSelection() {
        let color = AdaptiveColor(light: 0x112233, dark: 0x445566)
        XCTAssertEqual(color.hex(for: .light), 0x112233)
        XCTAssertEqual(color.hex(for: .dark), 0x445566)
    }

    // MARK: - Helpers

    private func assertContrast(
        _ token: StatusColors,
        light: Double,
        dark: Double,
        minimum: Double = 4.5,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let lightContrast = contrast(
            foregroundColor: token.foreground.hex(for: .light),
            backgroundColor: token.surface.hex(for: .light)
        )
        XCTAssertEqual(lightContrast, light, accuracy: 0.05, file: file, line: line)
        XCTAssertGreaterThanOrEqual(lightContrast, minimum, file: file, line: line)

        let darkContrast = contrast(
            foregroundColor: token.foreground.hex(for: .dark),
            backgroundColor: token.surface.hex(for: .dark)
        )
        XCTAssertEqual(darkContrast, dark, accuracy: 0.05, file: file, line: line)
        XCTAssertGreaterThanOrEqual(darkContrast, minimum, file: file, line: line)
    }

    private func contrast(
        foregroundColor: UInt32,
        backgroundColor: UInt32
    ) -> Double {
        let first = relativeLuminance(foregroundColor)
        let second = relativeLuminance(backgroundColor)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private func relativeLuminance(_ hex: UInt32) -> Double {
        let red = linearChannel((hex >> 16) & 0xFF)
        let green = linearChannel((hex >> 8) & 0xFF)
        let blue = linearChannel(hex & 0xFF)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    private func linearChannel(_ component: UInt32) -> Double {
        let value = Double(component) / 255.0
        if value <= 0.04045 {
            return value / 12.92
        }
        return pow((value + 0.055) / 1.055, 2.4)
    }
}
