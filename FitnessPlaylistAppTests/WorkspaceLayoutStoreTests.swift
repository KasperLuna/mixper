import XCTest
@testable import FitnessPlaylistApp

@MainActor
final class WorkspaceLayoutStoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "WorkspaceLayoutStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testDefaultsWhenEmpty() {
        let store = WorkspaceLayoutStore(defaults: makeDefaults())
        XCTAssertEqual(store.sidebarWidth, 300)
        XCTAssertEqual(store.topBandHeight, 120)
    }

    func testPersistsAcrossInstances() {
        let defaults = makeDefaults()
        let store = WorkspaceLayoutStore(defaults: defaults)
        store.sidebarWidth = 420
        store.topBandHeight = 180
        let second = WorkspaceLayoutStore(defaults: defaults)
        XCTAssertEqual(second.sidebarWidth, 420)
        XCTAssertEqual(second.topBandHeight, 180)
    }

    func testClampsOutOfRangeAndNaN() {
        let defaults = makeDefaults()
        defaults.set(9999.0, forKey: WorkspaceLayoutStore.sidebarWidthKey)
        defaults.set(1.0, forKey: WorkspaceLayoutStore.topBandHeightKey)
        let clamped = WorkspaceLayoutStore(defaults: defaults)
        XCTAssertEqual(clamped.sidebarWidth, 520)
        XCTAssertEqual(clamped.topBandHeight, 104)
        clamped.sidebarWidth = .nan
        clamped.topBandHeight = 10_000
        XCTAssertEqual(clamped.sidebarWidth, 300)
        XCTAssertEqual(clamped.topBandHeight, 280)
    }
}
