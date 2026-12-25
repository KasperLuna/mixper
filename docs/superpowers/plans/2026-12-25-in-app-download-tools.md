# In-App Download Tool Installation — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Download Audio self-sufficient on a fresh Mac: install pinned `yt-dlp` and `ffmpeg`/`ffprobe` into app-managed storage with checksum verification, show progress/errors/update in the Download Audio sheet, and broaden link validation to HTTPS sites yt-dlp supports.

**Architecture:** A pinned `ToolManifest` in app source describes both tools. A `ToolInstaller` downloads to staging, verifies SHA-256, extracts, and commits atomically into `Application Support/Mixper/Tools/` with a local `manifest.json`. Locators prefer managed tools, then PATH. A `DownloadToolsModel` drives sheet state; `DownloadQueue` keeps structured errors so failed jobs can offer Update Tools.

**Tech Stack:** Swift 5, macOS 14+, SwiftUI, CryptoKit, URLSession, GRDB (existing), GitHub Actions + `gh` release assets.

**Spec:** `docs/superpowers/specs/2026-12-25-in-app-download-tools-design.md`

## Global Constraints

- Swift 5 language mode, macOS 14 minimum, SwiftUI + GRDB.
- Tests via `swift test`; after adding/removing files run `xcodegen generate`, and final `xcodebuild -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS' build`.
- No network or real tool binaries in automated tests; inject fakes.
- Only the literal HTTPS URLs in `ToolManifest` are fetched; never execute bytes whose SHA-256 differs from the manifest.
- No shell interpolation of URLs or titles; yt-dlp arguments stay an argument vector.
- Only `https` links accepted (Spotify still rejected).
- No remote manifest, no yt-dlp self-update, no YouTube JS runtime.
- No terminal/Homebrew instructions in user-facing copy.

## Review Focus

- Fresh Mac, no network: Download Audio surfaces a plain failure with Retry, installs nothing executable, and enqueues no jobs. Test in Task 6 (`DownloadStartOutcome.failed`, queue stays empty).
- Corrupt/truncated download or wrong hash: rejected before install; any previous install stays intact. Test in Task 3.
- Tools directory unwritable/occupied and staging cleanup: failure reported, old install preserved, no partial executable left. Test in Task 3.
- Cancelled or failed update mid-install: previous tools remain ready, no stale staging directory; no job auto-retry. Tests in Task 3 and Task 6.
- User links: `http`, Spotify, and arbitrary HTTPS hosts; argv-only invocation. Test in Task 4.

---

### Task 1: FFmpeg LGPL universal release artifact

**Files:**
- Create: `scripts/build-ffmpeg-universal.sh`
- Create: `.github/workflows/ffmpeg-release.yml`
- Verify release asset on GitHub (no Swift code yet)

**Interfaces:**
- Produces release tag `tools-ffmpeg-v<FFMPEG_VERSION>` with assets:
  - `ffmpeg-lgpl-universal-macos.zip` containing at archive root `ffmpeg`, `ffprobe`, `LICENSE-FFMPEG.txt`, `SOURCE-OFFER.txt`
  - `SHA256SUMS` (lines `<sha256>  <asset-name>`)
  - `LICENSE-FFMPEG.txt`, `SOURCE-OFFER.txt`
- Produces values for Task 2: `FFMPEG_VERSION`, asset URL, zip SHA-256, approximate zip/binary sizes.

- [ ] **Step 1: Write `scripts/build-ffmpeg-universal.sh`**

Interface: `scripts/build-ffmpeg-universal.sh <source-dir> <out-dir>`. Build `ffmpeg` and `ffprobe` separately for `arm64` and `x86_64` from the given FFmpeg source tree with static LGPL-only configure flags (`--disable-gpl --disable-nonfree --disable-version3 --disable-shared --enable-static --disable-doc --enable-libmp3lame`, default decoders/muxers kept so `-x --audio-format mp3`, `--embed-thumbnail`, and `--add-metadata` work), `lipo` each pair into `<out-dir>/ffmpeg` and `<out-dir>/ffprobe`, copy `COPYING.LGPLv2.1` and `LICENSE.md` into `<out-dir>/LICENSE-FFMPEG.txt`, write `<out-dir>/SOURCE-OFFER.txt` naming the pinned FFmpeg source tag/tarball URL and pointing to this script and the FFmpeg license page. Fail on any non-zero make/configure exit.

- [ ] **Step 2: Write `.github/workflows/ffmpeg-release.yml`**

Trigger on pushed tags `tools-ffmpeg-v*` and `workflow_dispatch` with a `version` input (default pinned FFmpeg release, e.g. current stable tag from https://ffmpeg.org/download.html). On `macos-14`: download `https://ffmpeg.org/releases/ffmpeg-<version>.tar.xz`, extract, run the script, zip the four files at root, generate `SHA256SUMS`, create/update the GitHub release for the tag with those assets and release notes containing the LGPL source offer, using the workflow `GH_TOKEN`.

- [ ] **Step 3: Publish and verify the artifact**

Run:
```bash
git tag tools-ffmpeg-v<version>
git push origin tools-ffmpeg-v<version>
gh run watch
gh release view tools-ffmpeg-v<version> --json assets,url
```
Expected: release exists with all assets; `curl -fsSL <asset-url> -o /tmp/ffmpeg.zip && shasum -a 256 /tmp/ffmpeg.zip` equals the `SHA256SUMS` line. Record `version`, URL, SHA-256, and `wc -c` sizes for Task 2. If tag push/CI cannot run, stop and report the blocked prerequisite instead of guessing checksums.

- [ ] **Step 4: Commit**

```bash
git add scripts/build-ffmpeg-universal.sh .github/workflows/ffmpeg-release.yml
git commit -m "build: add pinned LGPL universal ffmpeg release pipeline"
```

---

### Task 2: Pinned tool manifest

**Files:**
- Create: `Mixper/Core/Downloads/ToolManifest.swift`
- Test: `MixperTests/ToolManifestTests.swift`

**Interfaces:**
- Produces:
```swift
struct ToolSpec: Equatable {
    enum Archive: Equatable { case rawExecutable, zip }
    let id: String
    let version: String
    let url: URL
    let sha256: String
    let archive: Archive
    let installedFiles: [String]
    let approximateBytes: Int
}

enum ToolManifest {
    static let ytDlp: ToolSpec
    static let ffmpeg: ToolSpec
    static let all: [ToolSpec] = [ytDlp, ffmpeg]
    static var totalApproximateBytes: Int { all.reduce(0) { $0 + $1.approximateBytes } }
}
```

- [ ] **Step 1: Fetch yt-dlp pin values**

Run:
```bash
curl -fsSL https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/SHA2-256SUMS | grep ' yt-dlp_macos$'
curl -fsSLI https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos | grep -i '^content-length'
```
Expected: one lowercase SHA-256 for `yt-dlp_macos` and a size. If 2026.12.12 is unavailable, use the latest release tag and record it; never invent a hash. Use Task 1's URL/hash/size for FFmpeg.

- [ ] **Step 2: Write failing manifest tests**

```swift
final class ToolManifestTests: XCTestCase {
    func testManifestUsesHTTPSAndValidSHA256() {
        for spec in ToolManifest.all {
            XCTAssertEqual(spec.url.scheme, "https")
            XCTAssertEqual(spec.sha256.count, 64)
            XCTAssertTrue(spec.sha256.allSatisfy(\.isHexDigit))
            XCTAssertGreaterThan(spec.approximateBytes, 0)
            XCTAssertFalse(spec.installedFiles.isEmpty)
        }
    }

    func testManifestSpecsAndTotalBytes() {
        XCTAssertEqual(ToolManifest.ytDlp.id, "yt-dlp")
        XCTAssertEqual(ToolManifest.ytDlp.installedFiles, ["yt-dlp"])
        XCTAssertEqual(ToolManifest.ffmpeg.id, "ffmpeg")
        XCTAssertEqual(ToolManifest.ffmpeg.installedFiles, ["ffmpeg", "ffprobe"])
        XCTAssertEqual(ToolManifest.ffmpeg.archive, .zip)
        XCTAssertEqual(ToolManifest.totalApproximateBytes, ToolManifest.ytDlp.approximateBytes + ToolManifest.ffmpeg.approximateBytes)
    }
}
```

- [ ] **Step 3: Run tests to verify they fail**

Run: `swift test --filter ToolManifestTests`
Expected: FAIL — `ToolManifest` not defined.

- [ ] **Step 4: Implement `ToolManifest.swift`**

Add the types above with pinned literals: yt-dlp version/URL `.../download/<version>/yt-dlp_macos`, `.rawExecutable`; FFmpeg version/URL from Task 1, `.zip`. Use measured approximate byte sizes.

- [ ] **Step 5: Run tests to verify they pass**

Run: `xcodegen generate && swift test --filter ToolManifestTests`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Mixper/Core/Downloads/ToolManifest.swift MixperTests/ToolManifestTests.swift
git commit -m "feat: pin download tool versions, URLs, and checksums"
```

---

### Task 3: Tool installer

**Files:**
- Create: `Mixper/Core/Downloads/ToolInstaller.swift`
- Test: `MixperTests/ToolInstallerTests.swift`

**Interfaces:**
- Consumes: `ToolSpec`, `ToolManifest`.
- Produces:
```swift
enum ToolInstallError: Error, LocalizedError, Equatable {
    case downloadFailed(tool: String, reason: String)
    case checksumMismatch(tool: String)
    case installFailed(tool: String, reason: String)
    case cancelled
}

struct ToolInstallProgress: Equatable {
    enum Phase: Equatable { case downloading, installing }
    let toolID: String
    let phase: Phase
    let downloadedBytes: Int64
    let totalBytes: Int64?
}

struct ToolInstallResult: Equatable { let installedToolIDs: [String] }

protocol DownloadToolInstalling {
    func install(
        specs: [ToolSpec],
        progress: @escaping (ToolInstallProgress) -> Void
    ) async throws -> ToolInstallResult
}

protocol ToolDownloading {
    func download(
        from url: URL,
        progress: @escaping (_ downloadedBytes: Int64, _ totalBytes: Int64?) -> Void
    ) async throws -> URL
}

protocol ToolArchiveExtracting {
    func extract(archive: URL, to directory: URL) throws
}

enum ToolPaths {
    static func defaultToolsDirectory() -> URL
}

struct ToolInstaller: DownloadToolInstalling {
    init(
        toolsDirectory: URL,
        downloader: ToolDownloading,
        extractor: ToolArchiveExtracting,
        fileManager: FileManager = .default
    )
}
```
- Also produces `URLSessionToolDownloader: ToolDownloading` and `DittoToolArchiveExtractor: ToolArchiveExtracting` (production constructors no args).
- Installed state file: `<toolsDirectory>/manifest.json`, JSON of `InstalledToolManifest { versions: [String: String], hashes: [String: String], installedAt: Date }`.

- [ ] **Step 1: Write failing installer tests**

Use a temp `toolsDirectory`; fake downloader maps URLs to local source files and records calls; fake extractor copies fixture files named in the spec. Cover:
1. `testInstallFreshRawAndZipStagesVerifiesAndWritesManifest` — specs with SHA-256 computed in test; after install both binaries exist, are executable, `manifest.json` has both versions/hashes, result `installedToolIDs` has both ids.
2. `testInstallRejectsChecksumMismatchWithoutTouchingDisk` — wrong expected hash; throws `.checksumMismatch(tool: "yt-dlp")`; no binaries/manifest; staging removed.
3. `testUpdateSkipsUnchangedComponents` — pre-write manifest + binaries matching specs; install returns empty `installedToolIDs` and downloader call count 0.
4. `testFailedUpdatePreservesPreviousInstallAndStagingCleanup` — existing v1 files/manifest; update specs where second tool fails checksum; throws; old file bytes and `manifest.json` unchanged; no `.staging-*` directory remains.
5. `testCancelledInstallThrowsCancelledAndCleansStaging` — downloader throws `CancellationError`; throws `.cancelled`; old state unchanged; no staging.
6. `testInstallReportsDownloadAndInstallingProgress` — progress events include `.downloading` for installed tool ids and `.installing`.
7. `testInstallSurfacesUnwritableToolsDirectory` — `toolsDirectory` path is an existing regular file; throws `.installFailed` without crashing.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter ToolInstallerTests`
Expected: FAIL — `ToolInstaller` not defined.

- [ ] **Step 3: Implement `ToolInstaller.swift`**

Algorithm: load existing manifest if decodable; select specs whose version/hash differ or files missing; create `toolsDirectory`; stage everything under `.staging-<uuid>`: for each needed spec download via `downloader.download`, check `Task.checkCancellation()`, hash file with CryptoKit `SHA256` (lowercase hex compare), `.rawExecutable` uses downloaded file, `.zip` extracts via `extractor` and resolves each `installedFiles` name in the extraction dir; missing expected file → `.installFailed(tool:reason:)`. After all specs verify, commit: back up existing destination files inside staging, move new files into place with `chmod 0755`, write updated `manifest.json` atomically; on any commit error restore backups and throw `.installFailed`; always remove staging (defer). Map `CancellationError` → `.cancelled`, downloader/extractor errors → `.downloadFailed`/`.installFailed`. Emit progress for each spec on download byte updates and before install. `URLSessionToolDownloader` uses a `URLSessionDownloadDelegate` for byte progress and returns the temporary file; `DittoToolArchiveExtractor` runs `/usr/bin/ditto -x -k <archive> <directory>` and checks termination status.

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodegen generate && swift test --filter ToolInstallerTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Mixper/Core/Downloads/ToolInstaller.swift MixperTests/ToolInstallerTests.swift
git commit -m "feat: add verified atomic tool installer"
```

---

### Task 4: Managed tools locator and HTTPS-only link validation

**Files:**
- Modify: `Mixper/Core/Downloads/DownloadService.swift`
- Test: `MixperTests/DownloadTests.swift`

**Interfaces:**
- Consumes: `ToolSpec`, `ToolManifest`, `ToolPaths`, `InstalledToolManifest` (private decode can be re-read from `manifest.json`).
- Produces:
```swift
enum ToolSource: Equatable { case managed, system }

struct InstalledToolSet: Equatable {
    let source: ToolSource
    let versions: [String: String]
}

protocol DownloadToolSetLocating {
    func locateSet() -> InstalledToolSet?
}

struct InstalledToolSetLocator: DownloadToolSetLocating {
    init(toolsDirectory: URL, fallback: DownloadToolLocating = PathToolLocator())
}

struct InstalledToolLocator: DownloadToolLocating {
    init(toolsDirectory: URL, fallback: DownloadToolLocating = PathToolLocator())
}
```
- `DownloadError.offersToolUpdate` computed property (used in Task 5): true for `.processFailed` and `.missingTool`, false otherwise.
- `DownloadSourceValidator.validate` accepts any `https` host except Spotify; `http` throws `.invalidURL`. `DownloadError.missingTool` message: `"Download tools are not installed. Open Download Audio and choose Update Tools."`; `.invalidURL`: `"Enter a valid https URL."`
- `MediaDownloadService.init` default locator becomes `InstalledToolLocator(toolsDirectory: ToolPaths.defaultToolsDirectory())`.

- [ ] **Step 1: Update/add failing tests in `DownloadTests.swift`**

- Update source validation test: HTTPS YouTube, SoundCloud, and `https://example.com/audio` pass; `http://example.com/audio` throws `.invalidURL`; Spotify throws `.spotifyUnsupported`.
- Add `testInstalledToolSetLocatorPrefersManagedManifest` — temp tools dir with `yt-dlp`/`ffmpeg` executable files and `manifest.json`; locator returns `.managed` with versions; a fallback fake returning tools is ignored.
- Add `testInstalledToolSetLocatorFallsBackToSystemTools` — empty managed dir; fallback locates `yt-dlp` and `ffmpeg`; returns `.system` with empty versions; returns nil when fallback lacks `ffmpeg`.
- Add `testInstalledToolLocatorPrefersManagedBinaries` — managed `yt-dlp` wins over fallback path; missing managed file falls back.
- Add `testMissingToolMessageHasNoHomebrewInstructions` — localized description does not contain "brew" or "Homebrew".

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter DownloadTests`
Expected: FAIL — new locator types and validator behavior missing.

- [ ] **Step 3: Implement in `DownloadService.swift`**

Add locator types and `ToolSource`/`InstalledToolSet`; `InstalledToolSetLocator.locateSet()` reads `manifest.json`, requires every `ToolManifest.all` spec's `installedFiles` to be executable in `toolsDirectory`, else falls back to checking fallback for `"yt-dlp"` and `"ffmpeg"`. `InstalledToolLocator.locate(_:)` checks `toolsDirectory/<name>` executable first, then fallback. Update validator, error messages, and `MediaDownloadService` default init. Keep the `DownloadError.unsupportedSource(String)` case in the enum (unused by the validator) to preserve the documented error set.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter DownloadTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Mixper/Core/Downloads/DownloadService.swift MixperTests/DownloadTests.swift
git commit -m "feat: prefer managed download tools and accept HTTPS sources"
```

---

### Task 5: Structured download job errors and active-job signal

**Files:**
- Modify: `Mixper/Core/Downloads/DownloadQueue.swift`
- Modify: `Mixper/Features/Library/AnalysisQueuePopover.swift` (state switch only)
- Test: `MixperTests/DownloadTests.swift`

**Interfaces:**
- Consumes: `DownloadError.offersToolUpdate`.
- Produces:
```swift
// DownloadJob.State
case failed(DownloadError)

// DownloadQueue
var hasActiveJobs: Bool { get }   // true when any job is .queued or .running
```
- `AnalysisQueuePopover` detail text for `.failed` uses `error.localizedDescription`; `downloadStatusIcon` matches `.failed`.

- [ ] **Step 1: Update/add failing tests**

- Update existing queue failure assertions to `.failed(.processFailed("boom"))` and check `localizedDescription` contains "boom".
- Add `testQueueMapsNonDownloadErrorsToProcessFailed` — fake service throws `NSError`; state is `.failed(.processFailed(...))` containing localized description.
- Add `testHasActiveJobsTracksQueuedRunningAndTerminalStates` — true after enqueue while running/queued, false once all terminal.
- Add `testDownloadErrorOffersToolUpdateOnlyForToolFailures` — true for `.processFailed`, `.missingTool`; false for `.spotifyUnsupported`, `.invalidURL`, `.outputMissing`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter DownloadTests`
Expected: FAIL — `.failed` expects `String`.

- [ ] **Step 3: Implement**

Change `DownloadJob.State.failed` payload to `DownloadError`; in `DownloadQueue.process` catch, map `error as? DownloadError ?? .processFailed(error.localizedDescription)`. Add `hasActiveJobs`. Update `AnalysisQueuePopover` switches to use `error.localizedDescription`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter DownloadTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Mixper/Core/Downloads/DownloadQueue.swift Mixper/Features/Library/AnalysisQueuePopover.swift MixperTests/DownloadTests.swift
git commit -m "refactor: keep structured download job errors"
```

---

### Task 6: Download tools model and library download split

**Files:**
- Create: `Mixper/Features/Library/DownloadToolsModel.swift`
- Modify: `Mixper/Features/Library/LibraryViewModel.swift`
- Test: `MixperTests/DownloadToolsModelTests.swift`

**Interfaces:**
- Consumes: `DownloadToolSetLocating`, `DownloadToolInstalling`, `ToolManifest`, `ToolInstallProgress`.
- Produces:
```swift
@MainActor
final class DownloadToolsModel: ObservableObject {
    enum State: Equatable {
        case checking
        case needsInstall
        case ready(InstalledToolSet)
        case installing(progress: ToolInstallProgress, previous: InstalledToolSet?)
        case failed(message: String)
    }
    @Published private(set) var state: State
    @Published private(set) var notice: String?
    var isBusy: Bool { get }
    var isReady: Bool { get }
    init(
        locator: DownloadToolSetLocating,
        installer: DownloadToolInstalling,
        specs: [ToolSpec] = ToolManifest.all
    )
    func refresh()
    func prepareForDownload() async -> Bool
    func updateTools() async
    func cancel()
}

// LibraryViewModel
let downloadTools: DownloadToolsModel
struct DownloadInput: Equatable { let urls: [URL]; let destinationFolder: URL }
struct DownloadValidationError: Error, Equatable, LocalizedError { let message: String }
enum DownloadStartOutcome: Equatable { case started, cancelled, failed(String) }
func validateDownload(urlsText: String, folderID: UUID) -> Result<DownloadInput, DownloadValidationError>
func enqueueDownload(_ input: DownloadInput)
func startDownloadAfterPreparingTools(urlsText: String, folderID: UUID) async -> DownloadStartOutcome
```
- `LibraryViewModel.init` gains optional `downloadTools: DownloadToolsModel? = nil`; default uses `InstalledToolSetLocator(toolsDirectory: ToolPaths.defaultToolsDirectory())` and `ToolInstaller(toolsDirectory: ToolPaths.defaultToolsDirectory(), downloader: URLSessionToolDownloader(), extractor: DittoToolArchiveExtractor())`.
- `DownloadToolsModel` behavior: `.checking` → refresh resolves `.ready(set)` or `.needsInstall`; `prepareForDownload()` returns true immediately when ready, otherwise installs `specs` with progress mapped to `.installing(progress:previous:)`, refreshes on success and returns `isReady`; failure sets `.failed(message: error.localizedDescription)` and returns false; `updateTools()` installs, sets notice `"Download tools updated."` when `installedToolIDs` non-empty or `"Tools are up to date."` otherwise, refreshes; cancel while installing cancels the task, returns state to previous readiness (`.needsInstall` or `.ready(previous)`), notice nil; `isBusy` true only in `.installing`.

- [ ] **Step 1: Write failing `DownloadToolsModelTests`**

Use fake `DownloadToolSetLocating` with mutable stored set and fake `DownloadToolInstalling` recording calls/emitting progress/returning configured result or error. Cover:
1. `testRefreshResolvesReadyAndNeedsInstall`.
2. `testPrepareForDownloadInstallsMissingToolsAndBecomesReady` — state transitions through `.installing`, returns true, installer called with `ToolManifest.all`, locator refreshed to managed set.
3. `testPrepareForDownloadSkipsInstallWhenReady` — installer not called, returns true.
4. `testPrepareForDownloadFailureSurfacesMessageAndReturnsFalse` — fake installer throws `.downloadFailed(tool: "ffmpeg", reason: "offline")`; returns false; state `.failed(message:)` contains offline; no notice.
5. `testUpdateToolsReportsUpdatedAndUpToDateNotices`.
6. `testCancelDuringInstallRestoresPreviousReadiness` — suspendable fake installer; start `updateTools()` in a task, yield, call `cancel()`; task finishes; state returns to ready previous, notice nil.
7. `testIsBusyDuringInstall` — true while installing, false after.

Also add `LibraryViewModel` tests:
8. `testValidateDownloadDoesNotEnqueueAndRejectsNonHTTPS` — valid https input returns `.success` without adding jobs; `enqueueDownload` adds job; http returns failure message.
9. `testStartDownloadStillValidatesAndEnqueues` — keep existing behavior with new HTTPS/source rules.
10. `testStartDownloadAfterPreparingToolsOutcomes` — tools ready → `.started` and queue has one job; installer failure → `.failed(message)` and queue stays empty; cancelled install → `.cancelled` and queue stays empty; invalid input → `.failed` and queue empty. `startDownloadAfterPreparingTools` validates first, awaits `downloadTools.prepareForDownload()`, and enqueues only on success; on model failure it returns `.failed(message from state)`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter DownloadToolsModelTests`
Expected: FAIL — types missing.

- [ ] **Step 3: Implement `DownloadToolsModel.swift` and `LibraryViewModel` split**

Implement model as specified. In `LibraryViewModel`, factor `startDownload` into `validateDownload` (existing parsing/validation/folder lookup, sets `errorMessage` on failure) and `enqueueDownload` (clears `errorMessage`, calls `downloadQueue.enqueue`). Keep `startDownload(urlsText:folderID:) -> String?` calling both for existing callers. Add `downloadTools` property and init parameter. Wire default installer/locator.

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodegen generate && swift test --filter 'DownloadToolsModelTests|DownloadTests'`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Mixper/Features/Library/DownloadToolsModel.swift Mixper/Features/Library/LibraryViewModel.swift MixperTests/DownloadToolsModelTests.swift MixperTests/DownloadTests.swift
git commit -m "feat: add download tools state model and staged download input"
```

---

### Task 7: Download sheet UI, failed-job update affordance, docs

**Files:**
- Modify: `Mixper/Features/Library/DownloadSheet.swift`
- Modify: `Mixper/Features/Library/AnalysisQueuePopover.swift`
- Modify: `Mixper/Features/Library/LibraryView.swift`
- Modify: `README.md`
- Test: manual build + existing tests

**Interfaces:**
- Consumes: `DownloadToolsModel`, `LibraryViewModel.validateDownload`, `enqueueDownload`, `DownloadError.offersToolUpdate`, `ToolManifest`.
- Produces: `DownloadSheet(viewModel: LibraryViewModel, autoUpdate: Bool = false)`; `AnalysisQueuePopover(..., onUpdateTools: (() -> Void)?)`.

- [ ] **Step 1: Update `DownloadSheet`**

Observe `viewModel.downloadTools` as its own `@ObservedObject`. Copy: heading stays "Download Audio"; caption describes pasting audio links from SoundCloud and other supported sites, one per line; remove the "require yt-dlp and ffmpeg installed locally" sentence and remove Homebrew references. Add tool status area by state:
- `.checking` / `.needsInstall`: text stating the audio tools (yt-dlp and FFmpeg, formatted approximate total MB from `ToolManifest.totalApproximateBytes`) will be downloaded on first use.
- `.ready(set)`: show versions for managed sets (e.g. "yt-dlp 2026.12.12 · FFmpeg <version>"), or "Using system tools" for `.system`; show **Update Tools** button (disabled while `viewModel.downloadQueue.hasActiveJobs` or `isBusy`).
- `.installing(progress, _)`: show `ProgressView` determinate when `totalBytes != nil` else indeterminate, caption "Downloading <tool>…"/"Installing <tool>…", and a Cancel button calling `cancel()`.
- `.failed(message:)`: show warning label with message and Retry button calling `updateTools()`.
- Show `notice` text when non-nil.
Add license footnote with links for yt-dlp (GPLv3+, source `https://github.com/yt-dlp/yt-dlp`) and FFmpeg (LGPL-2.1+, `https://ffmpeg.org/legal.html`).
Start Download action: call `await viewModel.startDownloadAfterPreparingTools(urlsText:folderID:)` while showing progress via the model state; `.started` dismisses, `.cancelled` keeps the sheet open with no error, `.failed(message)` sets local `errorMessage`; tool-install failures also render in the status area. Disable Start while `downloadTools.isBusy` or folders empty. If `autoUpdate` is true, run `await viewModel.downloadTools.updateTools()` once on appear.

- [ ] **Step 2: Add Update Tools affordance to failed download jobs**

In `AnalysisQueuePopover.downloadsSection`, for `.failed(let error)` where `error.offersToolUpdate`, add `Button("Update Tools…") { onUpdateTools?() }` (small control) trailing the job row. Add `onUpdateTools: (() -> Void)? = nil` parameter. In `LibraryView`, pass closure that sets `autoUpdateTools = true` and `showingDownloadSheet = true`; reset `autoUpdateTools` on sheet dismiss (`onDismiss`). Render `DownloadSheet(viewModel: viewModel, autoUpdate: autoUpdateTools)`.

- [ ] **Step 3: Update README Downloads section**

Describe: Download Audio no longer needs Homebrew/terminal; first download installs pinned yt-dlp and FFmpeg into `~/Library/Application Support/Mixper/Tools/` with SHA-256 verification; Update Tools re-fetches pinned versions; links support any HTTPS site yt-dlp handles with Spotify rejected; link the design doc.

- [ ] **Step 4: Verify**

Run:
```bash
xcodegen generate
swift test
xcodebuild -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS' build
```
Expected: all tests pass; app builds. Manually inspect the sheet states in preview/run if possible.

- [ ] **Step 5: Commit**

```bash
git add Mixper/Features/Library/DownloadSheet.swift Mixper/Features/Library/AnalysisQueuePopover.swift Mixper/Features/Library/LibraryView.swift README.md
git commit -m "feat: install and update download tools from Download Audio"
```
