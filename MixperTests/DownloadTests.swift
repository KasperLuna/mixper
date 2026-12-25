import XCTest
@testable import Mixper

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

    private final class GatedService: DownloadService {
        var isReleased = false
        var output: URL = URL(fileURLWithPath: "/tmp/out.mp3")
        func download(_ request: DownloadRequest) async throws -> URL {
            while !isReleased {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            return output
        }
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixperDownload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeExecutable(named name: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: url.path
        )
    }

    private func makeManifest(in directory: URL, versions: [String: String]) throws {
        try InstalledToolManifest(
            versions: versions,
            hashes: [:],
            installedAt: Date(timeIntervalSince1970: 0)
        ).write(to: directory.appendingPathComponent("manifest.json"))
    }

    func testSourceValidationAllowsYouTubeAndSoundCloudAndRejectsSpotify() throws {
        XCTAssertNoThrow(try DownloadSourceValidator.validate(URL(string: "https://www.youtube.com/watch?v=abc")!))
        XCTAssertNoThrow(try DownloadSourceValidator.validate(URL(string: "https://youtu.be/abc")!))
        XCTAssertNoThrow(try DownloadSourceValidator.validate(URL(string: "https://soundcloud.com/artist/track")!))
        XCTAssertNoThrow(try DownloadSourceValidator.validate(URL(string: "https://example.com/audio")!))
        XCTAssertThrowsError(try DownloadSourceValidator.validate(URL(string: "https://open.spotify.com/track/abc")!)) { error in
            XCTAssertEqual(error as? DownloadError, .spotifyUnsupported)
        }
        XCTAssertThrowsError(try DownloadSourceValidator.validate(URL(string: "http://example.com/audio")!)) { error in
            XCTAssertEqual(error as? DownloadError, .invalidURL)
        }
    }

    func testInstalledToolSetLocatorPrefersManagedManifest() throws {
        let toolsDirectory = try makeTempDir()
        for name in ["yt-dlp", "ffmpeg", "ffprobe"] {
            try makeExecutable(named: name, in: toolsDirectory)
        }
        let versions = ["yt-dlp": "2026.12.12", "ffmpeg": "9.1"]
        try makeManifest(in: toolsDirectory, versions: versions)
        let fallback = FakeLocator(tools: [
            "yt-dlp": URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            "ffmpeg": URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ])

        let locator = InstalledToolSetLocator(toolsDirectory: toolsDirectory, fallback: fallback)

        XCTAssertEqual(
            locator.locateSet(),
            InstalledToolSet(source: .managed, versions: versions)
        )
    }

    func testInstalledToolSetLocatorFallsBackToSystemTools() throws {
        let emptyToolsDirectory = try makeTempDir()
        let fallback = FakeLocator(tools: [
            "yt-dlp": URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            "ffmpeg": URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ])
        let locator = InstalledToolSetLocator(
            toolsDirectory: emptyToolsDirectory,
            fallback: fallback
        )

        XCTAssertEqual(
            locator.locateSet(),
            InstalledToolSet(source: .system, versions: [:])
        )

        let incompleteFallback = FakeLocator(tools: [
            "yt-dlp": URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp")
        ])
        let incompleteLocator = InstalledToolSetLocator(
            toolsDirectory: emptyToolsDirectory,
            fallback: incompleteFallback
        )
        XCTAssertNil(incompleteLocator.locateSet())
    }

    func testInstalledToolSetLocatorFallsBackWhenManagedFileMissingOrNotExecutable() throws {
        let fallback = FakeLocator(tools: [
            "yt-dlp": URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            "ffmpeg": URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ])
        let versions = ["yt-dlp": "2026.12.12", "ffmpeg": "9.1"]

        let missingFileDirectory = try makeTempDir()
        try makeExecutable(named: "yt-dlp", in: missingFileDirectory)
        try makeExecutable(named: "ffmpeg", in: missingFileDirectory)
        try makeManifest(in: missingFileDirectory, versions: versions)
        let missingFileLocator = InstalledToolSetLocator(
            toolsDirectory: missingFileDirectory,
            fallback: fallback
        )
        XCTAssertEqual(
            missingFileLocator.locateSet(),
            InstalledToolSet(source: .system, versions: [:])
        )

        let nonExecutableDirectory = try makeTempDir()
        try makeExecutable(named: "yt-dlp", in: nonExecutableDirectory)
        try makeExecutable(named: "ffmpeg", in: nonExecutableDirectory)
        let ffprobe = nonExecutableDirectory.appendingPathComponent("ffprobe")
        try Data("#!/bin/sh\n".utf8).write(to: ffprobe)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: ffprobe.path
        )
        try makeManifest(in: nonExecutableDirectory, versions: versions)
        let nonExecutableLocator = InstalledToolSetLocator(
            toolsDirectory: nonExecutableDirectory,
            fallback: fallback
        )
        XCTAssertEqual(
            nonExecutableLocator.locateSet(),
            InstalledToolSet(source: .system, versions: [:])
        )
    }

    func testInstalledToolSetLocatorFallsBackWhenManifestCorruptOrMissing() throws {
        let fallback = FakeLocator(tools: [
            "yt-dlp": URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            "ffmpeg": URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ])
        let corruptDirectory = try makeTempDir()
        for name in ["yt-dlp", "ffmpeg", "ffprobe"] {
            try makeExecutable(named: name, in: corruptDirectory)
        }
        try Data("not json".utf8).write(
            to: corruptDirectory.appendingPathComponent("manifest.json")
        )
        let corruptLocator = InstalledToolSetLocator(
            toolsDirectory: corruptDirectory,
            fallback: fallback
        )
        XCTAssertEqual(
            corruptLocator.locateSet(),
            InstalledToolSet(source: .system, versions: [:])
        )

        let missingManifestDirectory = try makeTempDir()
        for name in ["yt-dlp", "ffmpeg", "ffprobe"] {
            try makeExecutable(named: name, in: missingManifestDirectory)
        }
        let missingManifestLocator = InstalledToolSetLocator(
            toolsDirectory: missingManifestDirectory,
            fallback: fallback
        )
        XCTAssertEqual(
            missingManifestLocator.locateSet(),
            InstalledToolSet(source: .system, versions: [:])
        )

        let noFallback = FakeLocator(tools: [:])
        let unresolvedLocator = InstalledToolSetLocator(
            toolsDirectory: corruptDirectory,
            fallback: noFallback
        )
        XCTAssertNil(unresolvedLocator.locateSet())
    }

    func testToolUpdateGatingRequiresIdleQueueAndModel() {
        XCTAssertFalse(DownloadSheet.canUpdateTools(hasActiveJobs: true, isBusy: false))
        XCTAssertFalse(DownloadSheet.canUpdateTools(hasActiveJobs: false, isBusy: true))
        XCTAssertTrue(DownloadSheet.canUpdateTools(hasActiveJobs: false, isBusy: false))
        XCTAssertFalse(
            DownloadSheet.shouldStartAutoUpdate(
                autoUpdate: true,
                didAutoUpdate: false,
                hasActiveJobs: true
            )
        )
        XCTAssertFalse(
            DownloadSheet.shouldStartAutoUpdate(
                autoUpdate: false,
                didAutoUpdate: false,
                hasActiveJobs: false
            )
        )
        XCTAssertFalse(
            DownloadSheet.shouldStartAutoUpdate(
                autoUpdate: true,
                didAutoUpdate: true,
                hasActiveJobs: false
            )
        )
        XCTAssertTrue(
            DownloadSheet.shouldStartAutoUpdate(
                autoUpdate: true,
                didAutoUpdate: false,
                hasActiveJobs: false
            )
        )
    }

    func testInstalledToolLocatorPrefersManagedBinaries() throws {
        let toolsDirectory = try makeTempDir()
        try makeExecutable(named: "yt-dlp", in: toolsDirectory)
        let fallbackYtDlp = URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp")
        let fallbackFFmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        let fallback = FakeLocator(tools: [
            "yt-dlp": fallbackYtDlp,
            "ffmpeg": fallbackFFmpeg
        ])
        let locator = InstalledToolLocator(toolsDirectory: toolsDirectory, fallback: fallback)

        XCTAssertEqual(
            locator.locate("yt-dlp"),
            toolsDirectory.appendingPathComponent("yt-dlp")
        )
        XCTAssertEqual(locator.locate("ffmpeg"), fallbackFFmpeg)
        XCTAssertNil(locator.locate("ffprobe"))
    }

    func testDownloadErrorOffersToolUpdateOnlyForToolFailures() {
        XCTAssertTrue(DownloadError.processFailed("x").offersToolUpdate)
        XCTAssertTrue(DownloadError.missingTool("yt-dlp").offersToolUpdate)
        XCTAssertFalse(DownloadError.spotifyUnsupported.offersToolUpdate)
        XCTAssertFalse(DownloadError.invalidURL.offersToolUpdate)
        XCTAssertFalse(DownloadError.outputMissing.offersToolUpdate)
        XCTAssertFalse(DownloadError.unsupportedSource("example.com").offersToolUpdate)
    }

    func testMissingToolMessageHasNoHomebrewInstructions() {
        let message = DownloadError.missingTool("yt-dlp").localizedDescription
        XCTAssertFalse(message.contains("brew"))
        XCTAssertFalse(message.contains("Homebrew"))
        XCTAssertEqual(
            message,
            "Download tools are not installed. Open Download Audio and choose Update Tools."
        )
        XCTAssertEqual(DownloadError.invalidURL.localizedDescription, "Enter a valid https URL.")
        XCTAssertEqual(
            DownloadError.unsupportedSource("example.com").localizedDescription,
            "Unsupported source: example.com. Use a SoundCloud or other supported https URL."
        )
        XCTAssertEqual(
            DownloadError.spotifyUnsupported.localizedDescription,
            "Spotify audio is DRM-protected and cannot be downloaded. Use a SoundCloud or other supported https URL."
        )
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
        XCTAssertEqual(queue.jobs[1].state, .failed(.processFailed("boom")))
        guard case let .failed(error) = queue.jobs[1].state else {
            return XCTFail("Expected failed job, got \(queue.jobs[1].state)")
        }
        XCTAssertTrue(error.localizedDescription.contains("boom"))
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.0, output)
        XCTAssertEqual(delivered.first?.1, dir)
    }

    func testQueueMapsNonDownloadErrorsToProcessFailed() async throws {
        let dir = try makeTempDir()
        let service = FakeService()
        let url = URL(string: "https://www.youtube.com/watch?v=nse")!
        service.results[url.absoluteString] = .failure(
            NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "native failure"])
        )

        let queue = DownloadQueue(service: service)
        _ = queue.enqueue(urls: [url], destinationFolder: dir)
        for _ in 0..<200 {
            if queue.jobs.allSatisfy({ $0.isTerminal }) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        guard case let .failed(error) = try XCTUnwrap(queue.jobs.first).state else {
            return XCTFail("Expected failed job")
        }
        XCTAssertEqual(error, .processFailed("native failure"))
        XCTAssertTrue(error.localizedDescription.contains("native failure"))
    }

    func testHasActiveJobsTracksQueuedRunningAndTerminalStates() async throws {
        let dir = try makeTempDir()
        let service = GatedService()
        let url = URL(string: "https://www.youtube.com/watch?v=active")!
        let output = dir.appendingPathComponent("active.mp3")
        try Data([1]).write(to: output)
        service.output = output

        let queue = DownloadQueue(service: service)
        XCTAssertFalse(queue.hasActiveJobs)

        _ = queue.enqueue(urls: [url], destinationFolder: dir)
        XCTAssertEqual(queue.jobs.map(\.state), [.queued])
        XCTAssertTrue(queue.hasActiveJobs)

        for _ in 0..<200 {
            if case .running = queue.jobs.first?.state { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(queue.jobs.first?.state, .running)
        XCTAssertTrue(queue.hasActiveJobs)

        service.isReleased = true
        for _ in 0..<200 {
            if queue.jobs.allSatisfy({ $0.isTerminal }) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(queue.jobs.first?.state, .completed(output))
        XCTAssertFalse(queue.hasActiveJobs)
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
        XCTAssertEqual(vm.startDownload(urlsText: "not a url", folderID: folder.id), "Enter a valid https URL.")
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

    private final class FakeToolSetLocator: DownloadToolSetLocating {
        var set: InstalledToolSet?
        var locateCount = 0

        func locateSet() -> InstalledToolSet? {
            locateCount += 1
            return set
        }
    }

    private final class FakeToolInstaller: DownloadToolInstalling {
        var installCalls: [[ToolSpec]] = []
        var installHandler: ((
            _ specs: [ToolSpec],
            _ progress: @escaping (ToolInstallProgress) -> Void
        ) async throws -> ToolInstallResult)?
        var errorToThrow: Error?
        var result = ToolInstallResult(installedToolIDs: [])

        func install(
            specs: [ToolSpec],
            progress: @escaping (ToolInstallProgress) -> Void
        ) async throws -> ToolInstallResult {
            installCalls.append(specs)
            if let installHandler {
                return try await installHandler(specs, progress)
            }
            if let errorToThrow {
                throw errorToThrow
            }
            return result
        }
    }

    private func makeDownloadEnvironment(
        downloadTools: DownloadToolsModel? = nil
    ) throws -> (vm: LibraryViewModel, folder: SourceFolder) {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = try makeTempDir()
        let importer = Importer(store: store, libraryRoot: root)
        let repository = LibraryRepository(store: store, libraryRoot: root)
        let playlists = PlaylistRepository(store: store)
        let vm = LibraryViewModel(
            store: store,
            repository: repository,
            playlistRepository: playlists,
            importer: importer,
            downloadTools: downloadTools
        )
        let folder = try repository.addSourceFolder(url: root, mode: .copyDefault)
        vm.refresh()
        return (vm, folder)
    }

    func testValidateDownloadDoesNotEnqueueAndRejectsNonHTTPS() throws {
        let (vm, folder) = try makeDownloadEnvironment()

        let valid = vm.validateDownload(
            urlsText: "https://youtu.be/abc",
            folderID: folder.id
        )
        guard case let .success(input) = valid else {
            XCTFail("Expected success, got \(valid)")
            return
        }
        XCTAssertEqual(input.urls, [URL(string: "https://youtu.be/abc")!])
        XCTAssertEqual(input.destinationFolder, folder.path)
        XCTAssertTrue(vm.downloadQueue.jobs.isEmpty)
        XCTAssertNil(vm.errorMessage)

        vm.enqueueDownload(input)
        XCTAssertEqual(vm.downloadQueue.jobs.count, 1)

        let rejected = vm.validateDownload(
            urlsText: "http://example.com/audio",
            folderID: folder.id
        )
        guard case let .failure(error) = rejected else {
            XCTFail("Expected failure, got \(rejected)")
            return
        }
        XCTAssertEqual(error, DownloadValidationError(message: "Enter a valid https URL."))
        XCTAssertEqual(error.message, "Enter a valid https URL.")
        XCTAssertEqual(error.localizedDescription, "Enter a valid https URL.")
        XCTAssertEqual(vm.errorMessage, error.message)
        XCTAssertEqual(vm.downloadQueue.jobs.count, 1)
    }

    func testValidateDownloadFailureTypeIsLocalizedError() throws {
        let (vm, folder) = try makeDownloadEnvironment()

        let empty = vm.validateDownload(urlsText: "  \n ", folderID: folder.id)
        guard case let .failure(emptyError) = empty else {
            XCTFail("Expected failure, got \(empty)")
            return
        }
        XCTAssertEqual(emptyError.message, "Enter at least one URL.")
        XCTAssertEqual(emptyError.localizedDescription, "Enter at least one URL.")

        let missingFolder = vm.validateDownload(
            urlsText: "https://youtu.be/abc",
            folderID: UUID()
        )
        guard case let .failure(folderError) = missingFolder else {
            XCTFail("Expected failure, got \(missingFolder)")
            return
        }
        XCTAssertEqual(folderError.message, "Choose a Source Folder.")
        XCTAssertEqual(folderError.localizedDescription, "Choose a Source Folder.")
    }

    func testLibraryViewModelRefreshesCheckingDownloadTools() throws {
        let locator = FakeToolSetLocator()
        let set = InstalledToolSet(
            source: .system,
            versions: ["yt-dlp": "2026.01.01"]
        )
        locator.set = set
        let model = DownloadToolsModel(locator: locator, installer: FakeToolInstaller())
        XCTAssertEqual(model.state, .checking)

        let (vm, _) = try makeDownloadEnvironment(downloadTools: model)

        XCTAssertEqual(vm.downloadTools.state, .ready(set))
        XCTAssertEqual(locator.locateCount, 1)
    }

    func testStartDownloadStillValidatesAndEnqueues() throws {
        let (vm, folder) = try makeDownloadEnvironment()

        XCTAssertEqual(
            vm.startDownload(urlsText: "   ", folderID: folder.id),
            "Enter at least one URL."
        )
        XCTAssertEqual(
            vm.startDownload(urlsText: "http://example.com/audio", folderID: folder.id),
            "Enter a valid https URL."
        )
        XCTAssertEqual(
            vm.startDownload(
                urlsText: "https://open.spotify.com/track/x",
                folderID: folder.id
            ),
            DownloadError.spotifyUnsupported.localizedDescription
        )
        XCTAssertTrue(vm.downloadQueue.jobs.isEmpty)

        XCTAssertNil(
            vm.startDownload(urlsText: "https://youtu.be/abc", folderID: folder.id)
        )
        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.downloadQueue.jobs.count, 1)
    }

    func testStartDownloadAfterPreparingToolsOutcomes() async throws {
        let readySet = InstalledToolSet(
            source: .managed,
            versions: ["yt-dlp": "2026.12.12", "ffmpeg": "9.1"]
        )

        // Ready tools start immediately without installing.
        let readyLocator = FakeToolSetLocator()
        readyLocator.set = readySet
        let readyInstaller = FakeToolInstaller()
        let readyModel = DownloadToolsModel(
            locator: readyLocator,
            installer: readyInstaller
        )
        readyModel.refresh()
        let readyEnvironment = try makeDownloadEnvironment(downloadTools: readyModel)
        let started = await readyEnvironment.vm.startDownloadAfterPreparingTools(
            urlsText: "https://youtu.be/one",
            folderID: readyEnvironment.folder.id
        )
        XCTAssertEqual(started, .started)
        XCTAssertEqual(readyEnvironment.vm.downloadQueue.jobs.count, 1)
        XCTAssertTrue(readyInstaller.installCalls.isEmpty)

        // Installer failure reports the model's failure message and enqueues nothing.
        let failureLocator = FakeToolSetLocator()
        let failureInstaller = FakeToolInstaller()
        failureInstaller.errorToThrow = ToolInstallError.downloadFailed(
            tool: "ffmpeg",
            reason: "offline"
        )
        let failureModel = DownloadToolsModel(
            locator: failureLocator,
            installer: failureInstaller
        )
        failureModel.refresh()
        let failureEnvironment = try makeDownloadEnvironment(downloadTools: failureModel)
        let failed = await failureEnvironment.vm.startDownloadAfterPreparingTools(
            urlsText: "https://youtu.be/two",
            folderID: failureEnvironment.folder.id
        )
        guard case let .failed(message) = failed else {
            XCTFail("Expected failure, got \(failed)")
            return
        }
        XCTAssertTrue(message.contains("offline"))
        XCTAssertTrue(failureEnvironment.vm.downloadQueue.jobs.isEmpty)
        XCTAssertTrue(failureInstaller.installCalls.count == 1)

        // Cancelled install returns cancelled and enqueues nothing.
        let cancelLocator = FakeToolSetLocator()
        let cancelInstaller = FakeToolInstaller()
        cancelInstaller.installHandler = { _, _ in
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let cancelModel = DownloadToolsModel(
            locator: cancelLocator,
            installer: cancelInstaller
        )
        cancelModel.refresh()
        let cancelEnvironment = try makeDownloadEnvironment(downloadTools: cancelModel)
        let cancelTask = Task {
            await cancelEnvironment.vm.startDownloadAfterPreparingTools(
                urlsText: "https://youtu.be/three",
                folderID: cancelEnvironment.folder.id
            )
        }
        for _ in 0..<200 {
            await Task.yield()
            if cancelModel.isBusy { break }
        }
        XCTAssertTrue(cancelModel.isBusy)
        cancelModel.cancel()
        let cancelled = await cancelTask.value
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertTrue(cancelEnvironment.vm.downloadQueue.jobs.isEmpty)

        // Invalid input fails before touching the install model.
        let invalidLocator = FakeToolSetLocator()
        let invalidInstaller = FakeToolInstaller()
        let invalidSet = InstalledToolSet(source: .system, versions: [:])
        invalidLocator.set = invalidSet
        let invalidModel = DownloadToolsModel(
            locator: invalidLocator,
            installer: invalidInstaller
        )
        invalidModel.refresh()
        let invalidEnvironment = try makeDownloadEnvironment(downloadTools: invalidModel)
        let invalid = await invalidEnvironment.vm.startDownloadAfterPreparingTools(
            urlsText: "http://example.com/audio",
            folderID: invalidEnvironment.folder.id
        )
        XCTAssertEqual(invalid, .failed("Enter a valid https URL."))
        XCTAssertTrue(invalidEnvironment.vm.downloadQueue.jobs.isEmpty)
        XCTAssertTrue(invalidInstaller.installCalls.isEmpty)
    }

    func testCancelledStartTaskDoesNotEnqueueAfterToolsInstall() async throws {
        let readySet = InstalledToolSet(
            source: .managed,
            versions: ["yt-dlp": "2026.12.12", "ffmpeg": "9.1"]
        )
        let locator = FakeToolSetLocator()
        let installer = FakeToolInstaller()
        installer.installHandler = { _, _ in
            try? await Task.sleep(nanoseconds: 30_000_000)
            locator.set = readySet
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()
        let environment = try makeDownloadEnvironment(downloadTools: model)
        let task = Task {
            await environment.vm.startDownloadAfterPreparingTools(
                urlsText: "https://youtu.be/cancelled",
                folderID: environment.folder.id
            )
        }
        for _ in 0..<200 {
            await Task.yield()
            if model.isBusy { break }
        }
        XCTAssertTrue(model.isBusy)
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(environment.vm.downloadQueue.jobs.isEmpty)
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
