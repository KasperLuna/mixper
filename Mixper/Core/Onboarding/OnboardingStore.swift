import Foundation
import Combine

@MainActor
final class OnboardingStore: ObservableObject {
    enum Key {
        static let checklistDismissed = "onboarding.checklistDismissed"
        static let hasEnteredLive = "onboarding.hasEnteredLive"
        static let hasSeenLiveHint = "onboarding.hasSeenLiveHint"
    }

    @Published private(set) var checklistDismissed: Bool
    @Published private(set) var hasEnteredLive: Bool
    @Published private(set) var hasSeenLiveHint: Bool

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.checklistDismissed = defaults.bool(forKey: Key.checklistDismissed)
        self.hasEnteredLive = defaults.bool(forKey: Key.hasEnteredLive)
        self.hasSeenLiveHint = defaults.bool(forKey: Key.hasSeenLiveHint)
    }

    func dismissChecklist() {
        guard !checklistDismissed else { return }
        checklistDismissed = true
        defaults.set(true, forKey: Key.checklistDismissed)
    }

    func recordLiveEntry() {
        guard !hasEnteredLive else { return }
        hasEnteredLive = true
        defaults.set(true, forKey: Key.hasEnteredLive)
    }

    func markLiveHintSeen() {
        guard !hasSeenLiveHint else { return }
        hasSeenLiveHint = true
        defaults.set(true, forKey: Key.hasSeenLiveHint)
    }
}
