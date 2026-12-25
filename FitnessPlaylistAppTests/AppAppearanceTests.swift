import XCTest
import SwiftUI
@testable import FitnessPlaylistApp

final class AppAppearanceTests: XCTestCase {
    func testRawValuesAndColorSchemeMapping() {
        XCTAssertEqual(AppAppearance.allCases, [.system, .light, .dark])
        XCTAssertEqual(AppAppearance.storageKey, "appAppearance")
        XCTAssertEqual(AppAppearance(rawValue: "system"), .system)
        XCTAssertEqual(AppAppearance(rawValue: "light"), .light)
        XCTAssertEqual(AppAppearance(rawValue: "dark"), .dark)
        XCTAssertNil(AppAppearance.system.colorScheme)
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
    }

    func testDefaultIsDarkAndInvalidStoredValueResolvesToDark() {
        XCTAssertEqual(AppAppearance.defaultAppearance, .dark)
        XCTAssertEqual(AppAppearance.resolved(rawValue: "dark"), .dark)
        XCTAssertEqual(AppAppearance.resolved(rawValue: "light"), .light)
        XCTAssertEqual(AppAppearance.resolved(rawValue: "system"), .system)
        XCTAssertEqual(AppAppearance.resolved(rawValue: "nonsense"), .dark)
        XCTAssertEqual(AppAppearance.resolved(rawValue: ""), .dark)
    }
}
