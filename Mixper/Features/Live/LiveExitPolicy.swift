import Foundation

enum LiveExitAction: Equatable {
    case returnToEdit
    case closeWorkspace
}

enum LiveExitPolicy {
    static func requiresConfirmation(
        currentEntryID: UUID?,
        bannerKind: LiveBannerKind
    ) -> Bool {
        guard currentEntryID != nil else { return false }
        switch bannerKind {
        case .none, .paused, .interruption, .restoredHold:
            return true
        case .readyPaused, .complete:
            return false
        }
    }
}
