import XCTest
@testable import FitnessPlaylistApp

@MainActor
final class DownloadTests: XCTestCase {
    private struct FakeLocator: DownloadToolLocating {
        var tools: [String: URL]
        func locate(_ name: String) -> URL? { tools[name] }
    }

    private final class FakeRunner: DownloadToolRunning {
        var calls: [(executable: URL, arguments: [String])] = []
        var output: String = ""
        var error: Error?
        func run(executable: URL, arguments: [String]) async throws -> String {
            calls.append((executable, arguments))
            if let error { throw error }
            return output
        }
    }

    private final class FakeService: DownloadService {
        var calls: [DownloadRequest] = []
        var results: [String: Result<URL, Error>] = [:]
        func download(_ request: DownloadRequest) async throws -> URL {
            calls.append(request)
            switch results[request.url.absoluteString] {
            case let .success(url)?: return url
            case let .failure(error)?: throw error
            case nil: throw DownloadError.processFailed("no result")
            }
        }
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FitnessPlaylistDownload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testSourceValidationAllowsYouTubeAndSoundCloudAndRejectsSpotify() throws {
        XCTAssertNoThrow(try DownloadSourceValidator.validate(URL(string: "https://www.youtube.com/watch?v=abc")!))
        XCTAssertNoThrow(try DownloadSourceValidator.validate(URL(string: "https://youtu.be/abc")!))
        XCTAssertNoThrow(try DownloadSourceValidator.validate(URL(string: "https://soundcloud.com/artist/track")!))
        XCTAssertThrowsError(try DownloadSourceValidator.validate(URL(string: "https://open.spotify.com/track/abc")!)) { error in
            XCTAssertEqual(error as? DownloadError, .spotifyUnsupported)
        }
        XCTAssertThrowsError(try DownloadSourceValidator.validate(URL(string: "https://example.com/audio")!)) { error in
            XCTAssertEqual(error as? DownloadError, .unsupportedSource("example.com"))
        }
    }

    func testMediaDownloadServiceRunsYtDlpWith320kMP3AndDestination() async throws {
        let dir = try makeTempDir()
        let outputFile = dir.appendingPathComponent("Track.mp3")
        try Data([1, 2, 3]).write(to: outputFile)
        let runner = FakeRunner()
        runner.output = outputFile.path + "\n"
        let locator = FakeLocator(tools: [
            "yt-dlp": URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            "ffmpeg": URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ])
        let service = MediaDownloadService(locator: locator, runner: runner)
        let url = URL(string: "https://soundcloud.com/artist/track")!
        let result = try await service.download(
            DownloadRequest(url: url, destinationFolder: dir)
        )
        XCTAssertEqual(result, outputFile)
        let call = try XCTUnwrap(runner.calls.first)
        XCTAssertEqual(call.executable.path, "/opt/homebrew/bin/yt-dlp")
        let args = call.arguments
        XCTAssertTrue(args.contains("-x"))
        XCTAssertEqual(args.firstIndex(of: "--audio-format").map { args[$0 + 1] }, "mp3")
        XCTAssertEqual(args.firstIndex(of: "--audio-quality").map { args[$0 + 1] }, "320K")
        XCTAssertEqual(args.firstIndex(of: "--ffmpeg-location").map { args[$0 + 1] }, "/opt/homebrew/bin")
        XCTAssertEqual(args.firstIndex(of: "-o").map { args[$0 + 1] }, dir.appendingPathComponent("%(title)s.%(ext)s").path)
        XCTAssertEqual(args.last, url.absoluteString)
    }

    func testMediaDownloadServiceReportsMissingTools() async throws {
        let dir = try makeTempDir()
        let service = MediaDownloadService(
            locator: FakeLocator(tools: [
                "yt-dlp": URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp")
            ]),
            runner: FakeRunner()
        )
        do {
            _ = try await service.download(
                DownloadRequest(url: URL(string: "https://youtu.be/abc")!, destinationFolder: dir)
            )
            XCTFail("Expected missing tool")
        } catch let error as DownloadError {
            XCTAssertEqual(error, .missingTool("ffmpeg"))
        }
    }

    func testQueueRunsSequentiallyAndIsolatesFailures() async throws {
        let dir = try makeTempDir()
        let service = FakeService()
        let goodURL = URL(string: "https://www.youtube.com/watch?v=ok")!
        let badURL = URL(string: "https://soundcloud.com/artist/bad")!
        let output = dir.appendingPathComponent("good.mp3")
        try Data([1]).write(to: output)
        service.results[goodURL.absoluteString] = .success(output)
        service.results[badURL.absoluteString] = .failure(DownloadError.processFailed("boom"))

        let queue = DownloadQueue(service: service)
        var delivered: [(URL, URL)] = []
        queue.onFileDownloaded = { file, folder in delivered.append((file, folder)) }
        let ids = queue.enqueue(urls: [goodURL, badURL], destinationFolder: dir)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(queue.jobs.map(\.state), [.queued, .queued])

        for _ in 0..<200 {
            if queue.jobs.allSatisfy({ $0.isTerminal }) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(service.calls.map(\.url), [goodURL, badURL])
        XCTAssertEqual(queue.jobs[0].state, .completed(output))
        guard case let .failed(message) = queue.jobs[1].state else {
            return XCTFail("Expected failed job, got \(queue.jobs[1].state)")
        }
        XCTAssertTrue(message.contains("boom"))
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.0, output)
        XCTAssertEqual(delivered.first?.1, dir)
    }

    func testStartDownloadValidatesInputAndFolder() throws {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTempDir()
        let importer = Importer(store: store, libraryRoot: root)
        let repository = LibraryRepository(store: store, libraryRoot: root)
        let playlists = PlaylistRepository(store: store)
        let vm = LibraryViewModel(
            store: store,
            repository: repository,
            playlistRepository: playlists,
            importer: importer
        )
        let folder = try repository.addSourceFolder(url: root, mode: .copyDefault)
        vm.refresh()

        XCTAssertEqual(vm.startDownload(urlsText: "   ", folderID: folder.id), "Enter at least one URL.")
        XCTAssertEqual(vm.startDownload(urlsText: "not a url", folderID: folder.id), "Enter a valid http(s) URL.")
        let spotifyError = vm.startDownload(
            urlsText: "https://open.spotify.com/track/x",
            folderID: folder.id
        )
        XCTAssertNotNil(spotifyError)
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertTrue(vm.downloadQueue.jobs.isEmpty)
        XCTAssertNil(vm.startDownload(urlsText: "https://youtu.be/abc", folderID: folder.id))
        XCTAssertEqual(vm.downloadQueue.jobs.count, 1)
    }

    func testQueueDeduplicatesURLsAndNeverProcessesOrDeliversTwice() async throws {
        let dir = try makeTempDir()
        let service = FakeService()
        let url = URL(string: "https://www.youtube.com/watch?v=dup")!
        let output = dir.appendingPathComponent("once.mp3")
        try Data([1]).write(to: output)
        service.results[url.absoluteString] = .success(output)

        let queue = DownloadQueue(service: service)
        var delivered: [URL] = []
        queue.onFileDownloaded = { file, _ in delivered.append(file) }

        let firstIDs = queue.enqueue(urls: [url, url], destinationFolder: dir)
        XCTAssertEqual(firstIDs.count, 1)
        XCTAssertEqual(queue.jobs.count, 1)
        XCTAssertTrue(queue.enqueue(urls: [url], destinationFolder: dir).isEmpty)

        for _ in 0..<200 {
            if queue.jobs.allSatisfy({ $0.isTerminal }) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertEqual(delivered, [output])

        XCTAssertTrue(queue.enqueue(urls: [url], destinationFolder: dir).isEmpty)
        XCTAssertEqual(queue.jobs.count, 1)
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertEqual(delivered.count, 1)
    }

    func testQueueDeliversSharedOutputPathOnlyOnce() async throws {
        let dir = try makeTempDir()
        let service = FakeService()
        let urlA = URL(string: "https://www.youtube.com/watch?v=a")!
        let urlB = URL(string: "https://www.youtube.com/watch?v=b")!
        let output = dir.appendingPathComponent("same.mp3")
        try Data([1]).write(to: output)
        service.results[urlA.absoluteString] = .success(output)
        service.results[urlB.absoluteString] = .success(output)

        let queue = DownloadQueue(service: service)
        var deliveryCount = 0
        queue.onFileDownloaded = { _, _ in deliveryCount += 1 }
        _ = queue.enqueue(urls: [urlA, urlB], destinationFolder: dir)
        for _ in 0..<200 {
            if queue.jobs.allSatisfy({ $0.isTerminal }) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(queue.jobs.count, 2)
        XCTAssertEqual(deliveryCount, 1)
    }
}
