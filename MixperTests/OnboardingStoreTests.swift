import XCTest
@testable import Mixper

@MainActor
final class OnboardingStoreTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "OnboardingStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: name)
        }
        return (defaults, name)
    }

    func testDefaultsToIncompleteNotDismissedAndHintUnseen() {
        let (defaults, _) = makeDefaults()
        let store = OnboardingStore(defaults: defaults)

        XCTAssertFalse(store.checklistDismissed)
        XCTAssertFalse(store.hasEnteredLive)
        XCTAssertFalse(store.hasSeenLiveHint)
    }

    func testDismissChecklistWritesExactKeyAndPersists() {
        let (defaults, _) = makeDefaults()
        let store = OnboardingStore(defaults: defaults)

        store.dismissChecklist()

        XCTAssertTrue(store.checklistDismissed)
        XCTAssertEqual(
            defaults.object(forKey: OnboardingStore.Key.checklistDismissed) as? Bool,
            true
        )
        XCTAssertEqual(OnboardingStore.Key.checklistDismissed, "onboarding.checklistDismissed")
        let reread = OnboardingStore(defaults: defaults)
        XCTAssertTrue(reread.checklistDismissed)
        XCTAssertFalse(reread.hasEnteredLive)
        XCTAssertFalse(reread.hasSeenLiveHint)
    }

    func testRecordLiveEntryWritesExactKeyAndRemainsTrueOnceSet() {
        let (defaults, _) = makeDefaults()
        let store = OnboardingStore(defaults: defaults)

        store.recordLiveEntry()
        XCTAssertTrue(store.hasEnteredLive)
        XCTAssertEqual(
            defaults.object(forKey: OnboardingStore.Key.hasEnteredLive) as? Bool,
            true
        )
        XCTAssertEqual(OnboardingStore.Key.hasEnteredLive, "onboarding.hasEnteredLive")

        store.recordLiveEntry()
        XCTAssertTrue(store.hasEnteredLive)

        let reread = OnboardingStore(defaults: defaults)
        XCTAssertTrue(reread.hasEnteredLive)
        XCTAssertFalse(reread.checklistDismissed)
        XCTAssertFalse(reread.hasSeenLiveHint)

        reread.recordLiveEntry()
        XCTAssertTrue(reread.hasEnteredLive)
        XCTAssertTrue(store.hasEnteredLive)
    }

    func testMarkLiveHintSeenWritesExactKeyAndRemainsTrueOnceSet() {
        let (defaults, _) = makeDefaults()
        let store = OnboardingStore(defaults: defaults)

        store.markLiveHintSeen()
        XCTAssertTrue(store.hasSeenLiveHint)
        XCTAssertEqual(
            defaults.object(forKey: OnboardingStore.Key.hasSeenLiveHint) as? Bool,
            true
        )
        XCTAssertEqual(OnboardingStore.Key.hasSeenLiveHint, "onboarding.hasSeenLiveHint")

        store.markLiveHintSeen()
        XCTAssertTrue(store.hasSeenLiveHint)

        let reread = OnboardingStore(defaults: defaults)
        XCTAssertTrue(reread.hasSeenLiveHint)
        XCTAssertFalse(reread.checklistDismissed)
        XCTAssertFalse(reread.hasEnteredLive)

        reread.markLiveHintSeen()
        XCTAssertTrue(reread.hasSeenLiveHint)
        XCTAssertTrue(store.hasSeenLiveHint)
    }

    func testReadsPreviouslyPersistedValuesOnInit() {
        let (defaults, _) = makeDefaults()
        defaults.set(true, forKey: OnboardingStore.Key.checklistDismissed)
        defaults.set(true, forKey: OnboardingStore.Key.hasEnteredLive)
        defaults.set(true, forKey: OnboardingStore.Key.hasSeenLiveHint)

        let store = OnboardingStore(defaults: defaults)

        XCTAssertTrue(store.checklistDismissed)
        XCTAssertTrue(store.hasEnteredLive)
        XCTAssertTrue(store.hasSeenLiveHint)
    }
}
