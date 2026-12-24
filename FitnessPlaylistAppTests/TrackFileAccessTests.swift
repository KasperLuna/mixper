import XCTest
@testable import FitnessPlaylistApp

final class TrackFileAccessTests: XCTestCase {
    private func makeTrack(storageMode: StorageMode) -> Track {
        let url: URL
        switch storageMode {
        case .managedCopy(let managedURL), .reference(let managedURL):
            url = managedURL
        }
        return Track(
            id: UUID(),
            contentSHA256: UUID().uuidString,
            title: "Track",
            artist: "Artist",
            album: nil,
            year: nil,
            genre: nil,
            durationFrames: 1_000,
            sampleRate: 1_000,
            channelCount: 2,
            storageMode: storageMode,
            sourcePath: url,
            status: .present,
            missingSince: nil,
            importedAt: Date(),
            bpmTag: nil
        )
    }

    func testLocationForManagedCopyAndReference() {
        let managedURL = URL(fileURLWithPath: "/tmp/managed-copy.wav")
        let referenceURL = URL(fileURLWithPath: "/tmp/reference.wav")

        let managed = TrackFileAccess.location(for: makeTrack(storageMode: .managedCopy(managedURL)))
        XCTAssertEqual(managed.url, managedURL)
        XCTAssertEqual(managed.kind, .managedCopy)
        XCTAssertEqual(managed.label, "Managed copy")

        let reference = TrackFileAccess.location(for: makeTrack(storageMode: .reference(referenceURL)))
        XCTAssertEqual(reference.url, referenceURL)
        XCTAssertEqual(reference.kind, .reference)
        XCTAssertEqual(reference.label, "Reference")
    }

    func testCanRevealHonorsFileExistence() {
        let url = URL(fileURLWithPath: "/tmp/can-reveal.wav")
        let track = makeTrack(storageMode: .managedCopy(url))

        var probedPath: String?
        XCTAssertTrue(TrackFileAccess.canReveal(track) { path in
            probedPath = path
            return true
        })
        XCTAssertEqual(probedPath, url.path)

        XCTAssertFalse(TrackFileAccess.canReveal(track) { _ in false })

        let missing = URL(fileURLWithPath: "/tmp/definitely-missing-\(UUID().uuidString).wav")
        XCTAssertFalse(TrackFileAccess.canReveal(makeTrack(storageMode: .reference(missing))))
    }

    func testRevealDoesNothingForMissingFile() {
        let missing = URL(fileURLWithPath: "/tmp/definitely-missing-\(UUID().uuidString).wav")
        XCTAssertNoThrow(TrackFileAccess.reveal(makeTrack(storageMode: .managedCopy(missing))))
        XCTAssertNoThrow(TrackFileAccess.reveal(makeTrack(storageMode: .reference(missing))))
    }
}
