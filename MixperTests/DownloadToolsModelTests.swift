import Combine
import XCTest
@testable import Mixper

@MainActor
final class DownloadToolsModelTests: XCTestCase {
    private final class FakeLocator: DownloadToolSetLocating {
        var set: InstalledToolSet?
        var locateCount = 0

        func locateSet() -> InstalledToolSet? {
            locateCount += 1
            return set
        }
    }

    private final class FakeInstaller: DownloadToolInstalling {
        var installedSpecCalls: [[ToolSpec]] = []
        var installHandler: ((
            _ specs: [ToolSpec],
            _ progress: @escaping (ToolInstallProgress) -> Void
        ) async throws -> ToolInstallResult)?
        var progressEvents: [ToolInstallProgress] = []
        var result = ToolInstallResult(installedToolIDs: [])
        var errorToThrow: Error?

        func install(
            specs: [ToolSpec],
            progress: @escaping (ToolInstallProgress) -> Void
        ) async throws -> ToolInstallResult {
            installedSpecCalls.append(specs)
            if let installHandler {
                return try await installHandler(specs, progress)
            }
            for event in progressEvents {
                progress(event)
            }
            if let errorToThrow {
                throw errorToThrow
            }
            return result
        }
    }

    @MainActor
    private final class Gate {
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { continuation in
                continuations.append(continuation)
            }
        }

        func open() {
            isOpen = true
            let pending = continuations
            continuations = []
            for continuation in pending {
                continuation.resume()
            }
        }
    }

    private let managedSet = InstalledToolSet(
        source: .managed,
        versions: ["yt-dlp": "2026.12.12", "ffmpeg": "9.1"]
    )

    func testRefreshResolvesReadyAndNeedsInstall() {
        let locator = FakeLocator()
        let installer = FakeInstaller()
        let model = DownloadToolsModel(locator: locator, installer: installer)

        XCTAssertEqual(model.state, .checking)
        XCTAssertNil(model.notice)

        locator.set = nil
        model.refresh()
        XCTAssertEqual(model.state, .needsInstall)

        locator.set = managedSet
        model.refresh()
        XCTAssertEqual(model.state, .ready(managedSet))
        XCTAssertEqual(locator.locateCount, 2)
    }

    func testPrepareForDownloadInstallsMissingToolsAndBecomesReady() async {
        let locator = FakeLocator()
        let installer = FakeInstaller()
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()
        XCTAssertEqual(model.state, .needsInstall)

        let progress = ToolInstallProgress(
            toolID: "yt-dlp",
            phase: .downloading,
            downloadedBytes: 12,
            totalBytes: 100
        )
        var states: [DownloadToolsModel.State] = []
        let cancellable = model.$state.sink { states.append($0) }
        defer { cancellable.cancel() }

        installer.installHandler = { _, emit in
            emit(progress)
            for _ in 0..<200 {
                await Task.yield()
                let isInstalling = await MainActor.run {
                    model.state == .installing(progress: progress, previous: nil)
                }
                if isInstalling { break }
            }
            locator.set = self.managedSet
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }

        let ready = await model.prepareForDownload()

        XCTAssertTrue(ready)
        XCTAssertEqual(model.state, .ready(managedSet))
        XCTAssertEqual(installer.installedSpecCalls, [ToolManifest.all])
        XCTAssertTrue(
            states.contains { state in
                if case .installing = state { return true }
                return false
            }
        )
        XCTAssertTrue(
            states.contains(.installing(progress: progress, previous: nil))
        )
        XCTAssertGreaterThanOrEqual(locator.locateCount, 2)
    }

    func testPrepareForDownloadSkipsInstallWhenReady() async {
        let locator = FakeLocator()
        locator.set = managedSet
        let installer = FakeInstaller()
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        let ready = await model.prepareForDownload()

        XCTAssertTrue(ready)
        XCTAssertTrue(installer.installedSpecCalls.isEmpty)
        XCTAssertEqual(model.state, .ready(managedSet))
    }

    func testPrepareForDownloadFailureSurfacesMessageAndReturnsFalse() async {
        let locator = FakeLocator()
        let installer = FakeInstaller()
        installer.errorToThrow = ToolInstallError.downloadFailed(
            tool: "ffmpeg",
            reason: "offline"
        )
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        let ready = await model.prepareForDownload()

        XCTAssertFalse(ready)
        guard case let .failed(message) = model.state else {
            XCTFail("Expected failed state, got \(model.state)")
            return
        }
        XCTAssertTrue(message.contains("offline"))
        XCTAssertNil(model.notice)
    }

    func testUpdateToolsReportsUpdatedAndUpToDateNotices() async {
        let locator = FakeLocator()
        let previous = InstalledToolSet(
            source: .managed,
            versions: ["yt-dlp": "2026.01.01", "ffmpeg": "8.0"]
        )
        locator.set = previous
        let installer = FakeInstaller()
        installer.installHandler = { _, _ in
            locator.set = self.managedSet
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        await model.updateTools()

        XCTAssertEqual(model.notice, "Download tools updated.")
        XCTAssertEqual(model.state, .ready(managedSet))

        installer.installHandler = { _, _ in
            ToolInstallResult(installedToolIDs: [])
        }
        await model.updateTools()

        XCTAssertEqual(model.notice, "Tools are up to date.")
        XCTAssertEqual(model.state, .ready(managedSet))
    }

    func testCancelDuringInstallRestoresPreviousReadiness() async {
        let locator = FakeLocator()
        locator.set = managedSet
        let installer = FakeInstaller()
        installer.installHandler = { _, progress in
            progress(
                ToolInstallProgress(
                    toolID: "yt-dlp",
                    phase: .downloading,
                    downloadedBytes: 0,
                    totalBytes: nil
                )
            )
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        let task = Task { await model.updateTools() }
        for _ in 0..<200 {
            await Task.yield()
            if model.isBusy { break }
        }
        XCTAssertTrue(model.isBusy)

        model.cancel()
        await task.value

        XCTAssertEqual(model.state, .ready(managedSet))
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isBusy)
    }

    func testIsBusyDuringInstall() async {
        let locator = FakeLocator()
        let installer = FakeInstaller()
        let gate = Gate()
        installer.installHandler = { _, _ in
            await gate.wait()
            locator.set = self.managedSet
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        let task = Task { await model.prepareForDownload() }
        for _ in 0..<200 {
            await Task.yield()
            if model.isBusy { break }
        }
        XCTAssertTrue(model.isBusy)
        XCTAssertFalse(model.isReady)

        gate.open()
        let ready = await task.value

        XCTAssertTrue(ready)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(model.isReady)
    }

    func testPrepareForDownloadFromCheckingRefreshesBeforeInstalling() async {
        let locator = FakeLocator()
        let systemSet = InstalledToolSet(source: .system, versions: [:])
        locator.set = systemSet
        let installer = FakeInstaller()
        let model = DownloadToolsModel(locator: locator, installer: installer)
        XCTAssertEqual(model.state, .checking)

        let ready = await model.prepareForDownload()

        XCTAssertTrue(ready)
        XCTAssertEqual(model.state, .ready(systemSet))
        XCTAssertTrue(installer.installedSpecCalls.isEmpty)
        XCTAssertEqual(locator.locateCount, 1)

        let missingLocator = FakeLocator()
        let missingInstaller = FakeInstaller()
        missingInstaller.installHandler = { _, _ in
            missingLocator.set = systemSet
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let missingModel = DownloadToolsModel(
            locator: missingLocator,
            installer: missingInstaller
        )
        XCTAssertEqual(missingModel.state, .checking)

        let installed = await missingModel.prepareForDownload()

        XCTAssertTrue(installed)
        XCTAssertEqual(missingModel.state, .ready(systemSet))
        XCTAssertEqual(missingInstaller.installedSpecCalls, [ToolManifest.all])
    }

    func testRefreshDoesNotOverwriteInstallingState() async {
        let locator = FakeLocator()
        let installer = FakeInstaller()
        let started = Gate()
        let release = Gate()
        installer.installHandler = { _, _ in
            await MainActor.run { started.open() }
            await release.wait()
            locator.set = self.managedSet
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()
        XCTAssertEqual(model.state, .needsInstall)

        let task = Task { await model.prepareForDownload() }
        await started.wait()
        XCTAssertTrue(model.isBusy)

        let other = InstalledToolSet(source: .system, versions: ["yt-dlp": "system"])
        locator.set = other
        model.refresh()

        XCTAssertTrue(model.isBusy)
        guard case .installing = model.state else {
            XCTFail("Expected installing state, got \(model.state)")
            return
        }

        release.open()
        let ready = await task.value

        XCTAssertTrue(ready)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.state, .ready(managedSet))
    }

    func testPrepareForDownloadClearsStaleNotice() async {
        let locator = FakeLocator()
        locator.set = managedSet
        let installer = FakeInstaller()
        installer.result = ToolInstallResult(installedToolIDs: [])
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()
        await model.updateTools()
        XCTAssertEqual(model.notice, "Tools are up to date.")
        let installCount = installer.installedSpecCalls.count

        let ready = await model.prepareForDownload()

        XCTAssertTrue(ready)
        XCTAssertNil(model.notice)
        XCTAssertEqual(installer.installedSpecCalls.count, installCount)
    }

    func testLateCompletionAfterCancelDoesNotClobberNewerState() async {
        let locator = FakeLocator()
        locator.set = managedSet
        let installer = FakeInstaller()
        let started = Gate()
        let release = Gate()
        installer.installHandler = { _, _ in
            await MainActor.run { started.open() }
            await release.wait()
            return ToolInstallResult(installedToolIDs: ["yt-dlp", "ffmpeg"])
        }
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        let task = Task { await model.updateTools() }
        await started.wait()
        XCTAssertTrue(model.isBusy)

        model.cancel()
        XCTAssertEqual(model.state, .ready(managedSet))
        XCTAssertNil(model.notice)

        let newer = InstalledToolSet(
            source: .system,
            versions: ["yt-dlp": "system"]
        )
        locator.set = newer
        model.refresh()
        XCTAssertEqual(model.state, .ready(newer))

        release.open()
        await task.value

        XCTAssertEqual(model.state, .ready(newer))
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isBusy)
    }

    func testFailedUpdateFromManagedStillAllowsDownloadWithPreviousTools() async {
        let locator = FakeLocator()
        let previous = InstalledToolSet(
            source: .managed,
            versions: ["yt-dlp": "2026.01.01", "ffmpeg": "8.0"]
        )
        locator.set = previous
        let installer = FakeInstaller()
        installer.errorToThrow = ToolInstallError.downloadFailed(
            tool: "ffmpeg",
            reason: "offline"
        )
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        await model.updateTools()

        guard case .failed = model.state else {
            XCTFail("Expected failed state, got \(model.state)")
            return
        }
        XCTAssertEqual(installer.installedSpecCalls.count, 1)

        let ready = await model.prepareForDownload()

        XCTAssertTrue(ready)
        XCTAssertEqual(model.state, .ready(previous))
        XCTAssertEqual(installer.installedSpecCalls.count, 1)
        XCTAssertNil(model.notice)
    }

    func testFailedUpdateFromSystemStillAllowsDownloadWithPreviousTools() async {
        let locator = FakeLocator()
        let previous = InstalledToolSet(source: .system, versions: [:])
        locator.set = previous
        let installer = FakeInstaller()
        installer.errorToThrow = ToolInstallError.downloadFailed(
            tool: "yt-dlp",
            reason: "offline"
        )
        let model = DownloadToolsModel(locator: locator, installer: installer)
        model.refresh()

        await model.updateTools()

        guard case .failed = model.state else {
            XCTFail("Expected failed state, got \(model.state)")
            return
        }
        XCTAssertEqual(installer.installedSpecCalls.count, 1)

        let ready = await model.prepareForDownload()

        XCTAssertTrue(ready)
        XCTAssertEqual(model.state, .ready(previous))
        XCTAssertEqual(installer.installedSpecCalls.count, 1)
        XCTAssertNil(model.notice)
    }
}
