import XCTest
import UniformTypeIdentifiers
@testable import Mixper

final class BrandIdentityTests: XCTestCase {
    func testDragPayloadTypeIdentifier() {
        XCTAssertEqual(UTType.libraryTrackIDs.identifier, "com.kasperluna.mixper.library-track-ids")
    }

    func testExportBundleExtension() {
        XCTAssertEqual(ExportBundle.bundleExtension, "mixperlibrary")
    }

    func testUpdatesFreezeDefaultsKey() {
        XCTAssertEqual(AppUpdater.freezeDefaultsKey, "Mixper.updatesFrozen")
    }

    func testDefaultLibraryRootUsesMixperFolder() {
        XCTAssertEqual(AppShell.defaultLibraryRoot().lastPathComponent, "Mixper")
    }
}
