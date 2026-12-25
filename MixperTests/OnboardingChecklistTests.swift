import XCTest
@testable import Mixper

final class OnboardingChecklistTests: XCTestCase {
    private func item(
        _ step: OnboardingChecklistItem.Step,
        in state: OnboardingChecklistState
    ) -> OnboardingChecklistItem {
        state.items.first { $0.step == step }!
    }

    func testZeroProgressListsAllStepsIncompleteWithExactCopyAndAvailableActions() {
        let state = OnboardingChecklistState(
            hasAvailableTrack: false,
            playlistIDs: [],
            playablePlaylistIDs: [],
            hasEnteredLive: false,
            isDismissed: false
        )

        XCTAssertEqual(
            state.items.map(\.step),
            [.addMusic, .createPlaylist, .addTrack, .tryLive]
        )
        XCTAssertEqual(state.items.map(\.id), ["addMusic", "createPlaylist", "addTrack", "tryLive"])
        XCTAssertEqual(state.completedCount, 0)
        XCTAssertFalse(state.allCompleted)
        XCTAssertTrue(state.isVisible)

        let addMusic = item(.addMusic, in: state)
        XCTAssertEqual(addMusic.title, "Add music")
        XCTAssertEqual(addMusic.detail, "Import audio files or add a Source Folder.")
        XCTAssertFalse(addMusic.isCompleted)
        XCTAssertEqual(addMusic.action, .importAudio)

        let createPlaylist = item(.createPlaylist, in: state)
        XCTAssertEqual(createPlaylist.title, "Create a playlist")
        XCTAssertEqual(createPlaylist.detail, "Give your class a name.")
        XCTAssertFalse(createPlaylist.isCompleted)
        XCTAssertEqual(createPlaylist.action, .createPlaylist)

        let addTrack = item(.addTrack, in: state)
        XCTAssertEqual(addTrack.title, "Add a track to a playlist")
        XCTAssertEqual(
            addTrack.detail,
            "Open a Playlist, choose Add Tracks, and pick Walk-in, Main, or Walk-out."
        )
        XCTAssertFalse(addTrack.isCompleted)
        XCTAssertNil(addTrack.action)

        let tryLive = item(.tryLive, in: state)
        XCTAssertEqual(tryLive.title, "Try Live")
        XCTAssertEqual(tryLive.detail, "Open a playable Playlist, then choose Go Live.")
        XCTAssertFalse(tryLive.isCompleted)
        XCTAssertNil(tryLive.action)
    }

    func testPartialProgressCompletesFirstStepsAndMapsOpenPlaylistToFirstPlaylist() {
        let playlistA = UUID()
        let playlistB = UUID()
        let state = OnboardingChecklistState(
            hasAvailableTrack: true,
            playlistIDs: [playlistA, playlistB],
            playablePlaylistIDs: [],
            hasEnteredLive: false,
            isDismissed: false
        )

        XCTAssertEqual(state.completedCount, 2)
        XCTAssertFalse(state.allCompleted)
        XCTAssertTrue(state.isVisible)

        let addMusic = item(.addMusic, in: state)
        XCTAssertTrue(addMusic.isCompleted)
        XCTAssertNil(addMusic.action)

        let createPlaylist = item(.createPlaylist, in: state)
        XCTAssertTrue(createPlaylist.isCompleted)
        XCTAssertNil(createPlaylist.action)

        let addTrack = item(.addTrack, in: state)
        XCTAssertFalse(addTrack.isCompleted)
        XCTAssertEqual(addTrack.action, .openPlaylist(playlistA))

        let tryLive = item(.tryLive, in: state)
        XCTAssertFalse(tryLive.isCompleted)
        XCTAssertNil(tryLive.action, "no playable Playlist yet")
    }

    func testPlayableOnlyThirdStepAndTryLiveUsesFirstPlayablePlaylist() {
        let playlistA = UUID()
        let playableB = UUID()
        let playableC = UUID()
        let state = OnboardingChecklistState(
            hasAvailableTrack: false,
            playlistIDs: [playlistA, playableB, playableC],
            playablePlaylistIDs: [playableB, playableC],
            hasEnteredLive: false,
            isDismissed: false
        )

        XCTAssertEqual(state.completedCount, 2, "playlist exists and addTrack is completed")
        let addTrack = item(.addTrack, in: state)
        XCTAssertTrue(addTrack.isCompleted)
        XCTAssertNil(addTrack.action)

        let tryLive = item(.tryLive, in: state)
        XCTAssertFalse(tryLive.isCompleted)
        XCTAssertEqual(tryLive.action, .openPlaylist(playableB))
        XCTAssertFalse(item(.addMusic, in: state).isCompleted)
        XCTAssertTrue(state.isVisible)
    }

    func testAllCompleteHidesEvenWhenNotDismissed() {
        let playlist = UUID()
        let state = OnboardingChecklistState(
            hasAvailableTrack: true,
            playlistIDs: [playlist],
            playablePlaylistIDs: [playlist],
            hasEnteredLive: true,
            isDismissed: false
        )

        XCTAssertEqual(state.completedCount, 4)
        XCTAssertTrue(state.allCompleted)
        XCTAssertFalse(state.isVisible)
        XCTAssertTrue(state.items.allSatisfy(\.isCompleted))
        XCTAssertTrue(state.items.allSatisfy { $0.action == nil })
    }

    func testDismissedHidesEvenWhenIncomplete() {
        let state = OnboardingChecklistState(
            hasAvailableTrack: false,
            playlistIDs: [],
            playablePlaylistIDs: [],
            hasEnteredLive: false,
            isDismissed: true
        )

        XCTAssertFalse(state.allCompleted)
        XCTAssertFalse(state.isVisible)
        XCTAssertEqual(state.completedCount, 0)
        XCTAssertEqual(item(.addMusic, in: state).action, .importAudio)
    }

    func testEnteredLiveCompletesTryLiveEvenWithoutPlaylists() {
        let state = OnboardingChecklistState(
            hasAvailableTrack: false,
            playlistIDs: [],
            playablePlaylistIDs: [],
            hasEnteredLive: true,
            isDismissed: false
        )

        XCTAssertEqual(state.completedCount, 1)
        let tryLive = item(.tryLive, in: state)
        XCTAssertTrue(tryLive.isCompleted)
        XCTAssertNil(tryLive.action)
    }
}
