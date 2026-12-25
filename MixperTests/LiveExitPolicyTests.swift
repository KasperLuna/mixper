import XCTest
@testable import Mixper

final class LiveExitPolicyTests: XCTestCase {
    private let entryID = UUID()

    private let allBannerKinds: [LiveBannerKind] = [
        .none,
        .readyPaused,
        .paused,
        .interruption,
        .restoredHold,
        .complete
    ]

    func testNilCurrentEntryNeverRequiresConfirmation() {
        for kind in allBannerKinds {
            XCTAssertFalse(
                LiveExitPolicy.requiresConfirmation(
                    currentEntryID: nil,
                    bannerKind: kind
                ),
                "expected no confirmation for \(kind) without a current entry"
            )
        }
    }

    func testActiveAndHeldKindsRequireConfirmationForCurrentEntry() {
        let confirmingKinds: [LiveBannerKind] = [
            .none,
            .paused,
            .interruption,
            .restoredHold
        ]
        for kind in confirmingKinds {
            XCTAssertTrue(
                LiveExitPolicy.requiresConfirmation(
                    currentEntryID: entryID,
                    bannerKind: kind
                ),
                "expected confirmation for \(kind)"
            )
        }
    }

    func testReadyPausedAndCompleteExitWithoutConfirmation() {
        XCTAssertFalse(
            LiveExitPolicy.requiresConfirmation(
                currentEntryID: entryID,
                bannerKind: .readyPaused
            )
        )
        XCTAssertFalse(
            LiveExitPolicy.requiresConfirmation(
                currentEntryID: entryID,
                bannerKind: .complete
            )
        )
    }
}
