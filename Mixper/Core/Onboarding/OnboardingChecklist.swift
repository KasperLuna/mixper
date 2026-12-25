import Foundation

enum OnboardingChecklistAction: Equatable {
    case importAudio
    case createPlaylist
    case openPlaylist(UUID)
}

struct OnboardingChecklistItem: Identifiable, Equatable {
    enum Step: String, CaseIterable {
        case addMusic
        case createPlaylist
        case addTrack
        case tryLive
    }

    let step: Step
    let title: String
    let detail: String
    let isCompleted: Bool
    let action: OnboardingChecklistAction?
    var id: String { step.rawValue }
}

struct OnboardingChecklistState: Equatable {
    let hasAvailableTrack: Bool
    let hasPlaylist: Bool
    let firstPlaylistID: UUID?
    let playablePlaylistID: UUID?
    let hasEnteredLive: Bool
    let isDismissed: Bool

    init(
        hasAvailableTrack: Bool,
        playlistIDs: [UUID],
        playablePlaylistIDs: [UUID],
        hasEnteredLive: Bool,
        isDismissed: Bool
    ) {
        self.hasAvailableTrack = hasAvailableTrack
        self.hasPlaylist = !playlistIDs.isEmpty
        self.firstPlaylistID = playlistIDs.first
        self.playablePlaylistID = playlistIDs.first(where: playablePlaylistIDs.contains)
        self.hasEnteredLive = hasEnteredLive
        self.isDismissed = isDismissed
    }

    var items: [OnboardingChecklistItem] {
        [
            OnboardingChecklistItem(
                step: .addMusic,
                title: "Add music",
                detail: "Import audio files or add a Source Folder.",
                isCompleted: hasAvailableTrack,
                action: hasAvailableTrack ? nil : .importAudio
            ),
            OnboardingChecklistItem(
                step: .createPlaylist,
                title: "Create a playlist",
                detail: "Give your class a name.",
                isCompleted: hasPlaylist,
                action: hasPlaylist ? nil : .createPlaylist
            ),
            OnboardingChecklistItem(
                step: .addTrack,
                title: "Add a track to a playlist",
                detail: "Open a Playlist, choose Add Tracks, and pick Walk-in, Main, or Walk-out.",
                isCompleted: playablePlaylistID != nil,
                action: playablePlaylistID != nil
                    ? nil
                    : firstPlaylistID.map(OnboardingChecklistAction.openPlaylist)
            ),
            OnboardingChecklistItem(
                step: .tryLive,
                title: "Try Live",
                detail: "Open a playable Playlist, then choose Go Live.",
                isCompleted: hasEnteredLive,
                action: hasEnteredLive
                    ? nil
                    : playablePlaylistID.map(OnboardingChecklistAction.openPlaylist)
            )
        ]
    }

    var completedCount: Int {
        items.filter(\.isCompleted).count
    }

    var allCompleted: Bool {
        completedCount == items.count
    }

    var isVisible: Bool {
        !isDismissed && !allCompleted
    }
}
