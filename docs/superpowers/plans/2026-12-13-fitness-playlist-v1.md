# Fitness Playlist App v1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A fully local macOS app for a fitness instructor to build class playlists from DRM-free files, with detected BPM, loudness normalization, virtual cuts/transitions, timed segments, and a live-play mode that can never silently fail mid-class.

**Architecture:** Native SwiftUI/AppKit app (AppKit escape hatches where SwiftUI is weak) over AVAudioEngine sample-accurate playback, GRDB/SQLite persistence with an app-managed copy library (reference-in-place opt-in), and an offline background analysis pipeline (BeatThis! BPM/grid, libebur128 LUFS, waveform peaks) keyed by content hash. Two shells — dense Build mode and a locked read-only Live kiosk — share one playback journal whose contract is: after any interruption, restore exact position paused and wait for an explicit play press.

**Tech Stack:** Swift, SwiftUI/AppKit, AVFoundation/AVAudioEngine, GRDB (SQLite pinned ≥3.51.3, WAL), ONNX Runtime (arm64) + BeatThis! models, libebur128, CryptoKit SHA-256, XCTest; distribution via public GitHub Releases, non-sandboxed, ad-hoc signed (no Developer ID).

**Spec:** `docs/superpowers/specs/2026-12-13-fitness-playlist-design.md` (evidence: `docs/research/01`–`06`, `docs/SYNTHESIS.md`). Executors read both.

**Execution environment (hard prerequisite):** macOS 14+ on Apple Silicon, pinned Xcode/Swift and dependency versions recorded in `README.md` before Task 1 starts. `xcodebuild` steps below run there; a Linux host can edit docs only. Test fixtures: generated WAV/MP3 clicks and tones committed under `FitnessPlaylistAppTests/Fixtures/` (no copyrighted music in-tree); her real tracks enter only via the Task 13 calibration session.

## Global Constraints

- macOS 14+ minimum, Apple Silicon only; non-sandboxed; ad-hoc signed; **no paid Developer ID, no notarization** (one-time Gatekeeper “Open Anyway” per Mac, instructions in-app).
- Local DRM-free files only; Apple Music subscription/streamed/`.m4p` audio is out of scope by fact. Library built from zero by ingestion — no legacy playlist import.
- Source files are never modified in normal use; file tags are read-only in v1 (integer BPM in tags vs fractional in DB is moot until a future approved write-back).
- SQLite ≥3.51.3 pinned, WAL; backups only via `VACUUM INTO`/backup API — never raw-copy a live WAL. `quick_check`/`integrity_check` after migrations.
- Loudness: target **−16 LUFS**, tolerance **±1 LU**, true-peak ceiling **−1.5 dBTP**, gain-capped linear (no limiter by default), track gain. Gain = `min(target − I, ceiling − TP)`.
- BPM: BeatThis! `small0` default, `final0` on low confidence; pinned model+runtime versions stored per result; store `bpmTag`/`bpmDetected`/`bpmEffective` separately; explicit “no BPM” state; **no silent octave folding** (×2/÷2 explicit, ambiguity flagged); fixed-BPM filter band **±2 BPM**.
- Cuts: virtual, sample/frame-accurate, fork-on-edit; fade default **2 s**, crossfade default **4 s** (per-join editable); beat-aligned = downbeat snap each side + whole-beat-quantized crossfade length, no tempo-stretch/phase-lock.
- Segments: authoritative duration, containers of multiple items; unfilled remainder = silence; overrun truncation is ephemeral (never written as a cut).
- Interruption contract: position journaled continuously (**loss ≤1 s**); crash/sleep/device-change/missing-file ⇒ stop, restore exact position paused (mid-crossfade ⇒ earlier track at crossfade start), named banner, **audio only on explicit play**. No silent autoplay ever; normal in-class auto-advance between items is unaffected.
- Live transport: Play/Pause, Next (hard jump into next item’s fade-in), Back = restart current (no Prev-item, no loop), master volume, Duck = **−12 dB while held**; end of playlist = stop-and-hold “Class complete”.
- Updates: explicit in-app check-and-install only, GitHub Releases (public repo), previous `.app` retained for rollback, freeze toggle; never auto-download, never prompt in/before class.
- Analysis: background, resumable, prioritized on playlist-add, paused during Live; never blocks ingest or Go Live; results cached by content SHA-256 + analyzer version.
- Acceptance bars: BPM ≥90% within ±2 BPM auto / ≥98% after ≤1 ×2/÷2 / **0 silent octave errors** on her labeled set; adjacent tracks within ±1 LU unless TP-capped (shortfall reported).

## Review Focus

- Corrupt/truncated/undecodable file at ingest → named import error, app keeps running (Task 2 fuzz).
- Reference-mode file vanishes or volume unmounts mid-class → stop + hold paused + banner, never silent skip (Task 4).
- Crash/sleep/device-switch mid-crossfade → restore earlier track at crossfade start, paused, zero audio before play (Task 4).
- Half-time/double-time track → BPM flagged ambiguous, never silently folded into a fixed-BPM class (Task 6).
- Quiet track boosted toward −16 LUFS → true-peak cap engages and shortfall is reported, no clipping (Task 7).

## File Structure

```
FitnessPlaylistApp/
  App/FitnessPlaylistApp.swift            app entry, DI wiring, freeze/update settings
  Core/Storage/LibraryStore.swift         GRDB DatabaseWriter, WAL config, migrations, integrity checks
  Core/Storage/Models.swift               Track, AudioAnalysis, Playlist, PlaylistItem, Cut, Segment, records/DTOs
  Core/Storage/PlaybackJournal.swift      PlaybackSnapshot persistence (≤1s loss)
  Core/Ingest/Importer.swift              hybrid copy/reference import, format report, reconciliation
  Core/Ingest/FileIdentity.swift          SHA-256 (fast gate size+mtime), container/codec probing via AVFoundation
  Core/Audio/PlaybackEngine.swift         AVAudioEngine graph, scheduleSegment, gapless, SRC, preload-head, gain node
  Core/Audio/RecoveryController.swift     interruption state machine (hold-paused contract)
  Core/Analysis/AnalysisQueue.swift       priority queue, Live pause/throttle, one-pass orchestration, caching
  Core/Analysis/BPMDetector.swift         BeatThis! ONNX detector + tempo/confidence/octave post-processing
  Core/Analysis/BeatGrid.swift            beat/downbeat types, median tempo, snap/quantize helpers
  Core/Analysis/LoudnessAnalyzer.swift    libebur128 wrapper + GainPolicy (pure)
  Core/Analysis/WaveformPeaks.swift       capped-resolution peaks
  Core/Domain/PlaylistScheduler.swift     program resolution: order, segments fill, ephemeral truncation, transitions
  Core/Domain/CutGeometry.swift           cut bounds validation, beat-snap/quantize (pure)
  Core/Backup/ExportBundle.swift          VACUUM INTO bundle export/import + manifest/missing report
  Core/Updates/AppUpdater.swift           explicit check/install/rollback/freeze (mechanism per Task 12 spike)
  Core/Diagnostics/DiagnosticsExport.swift local redacted diagnostics (no telemetry)
  Features/Build/LibraryView.swift        virtualized search/filter incl. ±2 BPM band, no-BPM exclusion
  Features/Build/PlaylistBuilderView.swift reorder, segments, target duration + overrun, playlist notes
  Features/Build/CutEditorView.swift      waveform overview, trim/fade/crossfade editing
  Features/Build/ReviewQueueView.swift    low-confidence BPM/LUFS, ×2/÷2, locks, no-BPM
  Features/Live/LiveView.swift            kiosk UI, banners, countdowns, wireless warning, hold-to-unlock
  Features/Live/LiveTransport.swift       Play/Pause/Next/Back/volume/Duck bindings
FitnessPlaylistAppTests/                  unit + integration + fixture tests per task below
```

Shared types (defined in Task 1–2, used verbatim thereafter):

```swift
enum StorageMode: Equatable { case managedCopy(URL); case reference(URL) }
enum BPMState: Equatable { case unmeasured; case measured(confidence: Confidence); case noBPM }
enum Confidence: Equatable { case high, medium, low }
struct Track: Identifiable, Equatable {
    let id: UUID; var contentSHA256: String; var title: String; var artist: String
    var album: String?; var year: Int?; var genre: String?
    var durationFrames: Int64; var sampleRate: Double; var channelCount: Int
    var storageMode: StorageMode; var sourcePath: URL   // provenance hint, hash is identity
}
struct AudioAnalysis: Equatable {
    var contentSHA256: String; var analyzerVersion: String
    var bpmTag: Double?; var bpmDetected: Double?; var bpmEffective: Double?
    var bpmState: BPMState; var octaveAmbiguous: Bool
    var integratedLUFS: Double?; var truePeakDBTP: Double?
    var appliedGainDB: Double?; var peakLimited: Bool; var loudnessShortfallLU: Double?
}
struct Cut: Identifiable, Equatable {
    let id: UUID; var inFrame: Int64; var outFrame: Int64
    var fadeInSeconds: Double; var fadeOutSeconds: Double   // defaults 2 / 2
}
struct PlaylistItem: Identifiable, Equatable {
    let id: UUID; var playlistID: UUID; var position: Int
    var kind: Kind
    enum Kind: Equatable {
        case track(trackID: UUID, cutID: UUID?, transitionOutSeconds: Double) // default 4
        case segment(id: UUID, name: String, durationSeconds: Double, childIDs: [UUID])
    }
}
struct PlaybackSnapshot: Codable, Equatable {
    var playlistID: UUID; var itemIndex: Int; var positionSeconds: Double
    var inCrossfade: Bool; var savedAt: Date
}
protocol PlaybackControlling: AnyObject {
    var onInterruption: ((Interruption) -> Void)? { get set }
    func load(program: [ResolvedItem], startAt index: Int)
    func play(); func pause(); func duck(_ on: Bool)
    func jumpToItem(_ index: Int)          // Next: hard jump honoring stored fade-in
    func restartCurrentItem()              // Back
}
enum Interruption: Equatable { case deviceChanged, outputUnavailable, fileMissing(trackID: UUID), engineStopped }
```

---

### Task 1: Scaffold, persistence, migrations

**Files:**
- Create: `FitnessPlaylistApp/App/FitnessPlaylistApp.swift`, `Core/Storage/LibraryStore.swift`, `Core/Storage/Models.swift`, `Core/Storage/PlaybackJournal.swift`
- Test: `FitnessPlaylistAppTests/StorageTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces: `LibraryStore` (GRDB `DatabaseWriter`, WAL, `synchronous=FULL` for journal table writes path), tables `track, audio_analysis, waveform_peaks, playlist, playlist_item, cut, edit_event, import_source, library_setting, playback_state`; `PlaybackJournal.swift` writes `PlaybackSnapshot` (single-row table) — `func save(_: PlaybackSnapshot)`, `func load() -> PlaybackSnapshot?`, `func clear()`.

- [ ] **Step 1: Write the failing test**

```swift
func testMigrationsAndIntegrity() throws {
    let store = try LibraryStore.makeInMemoryForTesting()
    XCTAssertNoThrow(try store.runIntegrityChecks()) // quick_check + integrity_check == ok
}
func testJournalRoundTrip() throws {
    let j = PlaybackJournal(store: try LibraryStore.makeInMemoryForTesting())
    let s = PlaybackSnapshot(playlistID: UUID(), itemIndex: 3, positionSeconds: 61.25, inCrossfade: false, savedAt: Date())
    j.save(s); XCTAssertEqual(j.load(), s)
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme FitnessPlaylistApp -destination 'platform=macOS' -only-testing:FitnessPlaylistAppTests/StorageTests`
Expected: FAIL — `LibraryStore`/`PlaybackJournal` not defined.

- [ ] **Step 3: Implement `LibraryStore.makeInMemoryForTesting()`, migrations, `PlaybackJournal`**

GRDB bookmark in `FitnessPlaylistApp.xcodeproj` (pin version in `README.md`); WAL + `VACUUM INTO` helper `func backup(to: URL)` lands here (used by Task 11). Record schema version on every launch.

- [ ] **Step 4: Run test to verify it passes**

Run: same `xcodebuild test … StorageTests`. Expected: PASS (both tests).

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp FitnessPlaylistAppTests project.pbxproj README.md
git commit -m "feat: scaffold app, GRDB WAL store, migrations, playback journal"
```

### Task 2: Hybrid ingest, identity, format report

**Files:**
- Create: `Core/Ingest/Importer.swift`, `Core/Ingest/FileIdentity.swift`
- Test: `FitnessPlaylistAppTests/IngestTests.swift`, `FitnessPlaylistAppTests/Fixtures/` (tiny WAV/MP3/AIFF + one truncated MP3)

**Interfaces:**
- Consumes: Task 1 `LibraryStore`, `Track`.
- Produces: `Importer.importFile(at: URL, mode: StorageModeChoice) throws -> Track` (`enum StorageModeChoice { case copyDefault, reference }`); `Importer.importBatch(at: [URL], mode:) -> ImportReport` where `ImportReport { importedIDCount, undecodable: [(URL, reason)], duplicatesByHash: [UUID] }`; `FileIdentity.sha256(of: URL) -> String` with size+mtime fast gate; `reconcile()` re-links moved files by hash, flags missing by name.

- [ ] **Step 1: Write the failing test**

```swift
func testCopyImportDuplicatesContentAndReferenceDoesNot() throws { /* copy lands under Library/Audio/<hash-prefix>/; reference stores original URL */ }
func testSameContentDifferentPathsIsOneTrack() throws { /* hash identity */ }
func testTruncatedFileIsNamedErrorNotCrash() throws {
    let report = importer.importBatch(at: [truncatedFixture], mode: .copyDefault)
    XCTAssertEqual(report.importedTrackIDs.count, 0)
    XCTAssertEqual(report.undecodable.count, 1) // named, never silent skip
}
func testMissingReferenceFlaggedByName() throws { /* delete fixture copy → reconcile() reports .missing(trackID:) */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … IngestTests`. Expected: FAIL — types undefined.

- [ ] **Step 3: Implement `Importer`/`FileIdentity`**

Probe container/codec/duration via `AVAudioFile`/`AVAsset` metadata (title/artist/album/year/genre, artwork cached downscaled); undecodable (incl. Ogg/Opus/WMA — an FFmpeg fallback is a post-first-ingestion decision per spec Risks #2, amended into the plan only if ingestion reports show need) → `undecodable` entry with reason string. Copy streams (no whole-file RAM load: hash+copy in chunks). Reference mode stores URL only. Fuzz corpus (random/truncated headers) must only ever produce `undecodable`.

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … IngestTests`. Expected: PASS incl. fuzz cases named above.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Ingest FitnessPlaylistAppTests
git commit -m "feat: hybrid copy/reference ingest with hash identity and format report"
```

### Task 3: Playback engine core

**Files:**
- Create: `Core/Audio/PlaybackEngine.swift`
- Test: `FitnessPlaylistAppTests/PlaybackEngineTests.swift` (generated WAV fixtures; render-to-buffer/null-output harness, no audible hardware required)

**Interfaces:**
- Consumes: `Track` (URL/frames/sampleRate), `Cut`, Tasks 4/8 `ResolvedItem` (defined Task 8 — engine accepts `[ResolvedItem]`; stub type with `trackID, url, inFrame, outFrame, fadeInSeconds, transitionOutSeconds, gainDB` until Task 8 finalizes the resolver).
- Produces: `PlaybackEngine: PlaybackControlling`; `func setMasterGainDB(_: Double)`, `func setDuckHeld(_: Bool)` (−12 dB); notifies `onInterruption` on `AVAudioEngineConfigurationChange`/device/sample-rate change/`outputUnavailable`.

- [ ] **Step 1: Write the failing test**

```swift
func testGaplessJoinIsSampleAccurateAcrossSampleRates() throws {
    // render two fixtures (44.1k + 48k) back-to-back; assert zero-gap, frame-exact join in output buffers
}
func testScheduleSegmentHonorsCutFrames() throws {
    // cut inFrame/outFrame → rendered audio starts/ends at exactly those frames
}
func testPerTrackGainNodeApplied() throws { /* gainDB from appliedGainDB scales rendered RMS by expected factor */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … PlaybackEngineTests`. Expected: FAIL.

- [ ] **Step 3: Implement `PlaybackEngine`**

`AVAudioEngine` + `AVAudioPlayerNode`/`AVAudioMixerNode`; `scheduleSegment` per cut; mixed rates via `AVAudioConverter` into graph format; stream via `scheduleFile`, preload only next item’s head; hold `ProcessInfo` activity; register for engine-configuration-change and media-services notifications → `onInterruption`. Two-node gain ramps for stored transitions (pre-rendered buffers only where Task 8 specifies).

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … PlaybackEngineTests`. Expected: PASS (frame-exact assertions).

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Audio FitnessPlaylistAppTests
git commit -m "feat: AVAudioEngine playback with sample-accurate cuts and gapless joins"
```

### Task 4: Interruption contract + recovery state machine

**Files:**
- Create: `Core/Audio/RecoveryController.swift`
- Test: `FitnessPlaylistAppTests/RecoveryTests.swift`

**Interfaces:**
- Consumes: Task 1 `PlaybackJournal`/`PlaybackSnapshot`; Task 3 `PlaybackControlling.onInterruption`.
- Produces: `RecoveryController` with `func beginLive(playlistID:startAt:)`, `func handle(_ interruption: Interruption)`, `func resumeFromHold()`, `var state: RecoveryState` (`.playing`, `.heldPaused(reason: String, snapshot: PlaybackSnapshot)`); journals position on a ≤1 s timer while playing; relaunch path `func restoreHeldStateOnLaunch() -> PlaybackSnapshot?`.

- [ ] **Step 1: Write the failing test**

```swift
func testDeviceChangeHoldsPausedAtPosition() { /* interrupt → state .heldPaused; engine paused; no play() issued */ }
func testMidCrossfadeRestoresEarlierTrackAtCrossfadeStart() { /* snapshot.inCrossfade=true → resume point = earlier item, position = join − transitionOut */ }
func testMissingFileMidClassNeverSkips() { /* .fileMissing → heldPaused naming track; next item NOT started */ }
func testJournalLossBound() { /* playing 5s with fake clock → load() within 1s of last position */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … RecoveryTests`. Expected: FAIL.

- [ ] **Step 3: Implement `RecoveryController`**

Single writer of journal snapshots (timer + on-pause/on-transition); any `Interruption` → pause engine, persist snapshot, publish `.heldPaused` with plain-language reason + device/track name; `resumeFromHold()` is the only path back to audio and requires explicit play. Launch: if snapshot exists → `.heldPaused` banner state, engine loaded paused at position.

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … RecoveryTests`. Expected: PASS (all four).

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Audio FitnessPlaylistAppTests
git commit -m "feat: interruption contract — hold position paused, never silent autoplay"
```

### Task 5: Analysis orchestration + waveform

**Files:**
- Create: `Core/Analysis/AnalysisQueue.swift`, `Core/Analysis/WaveformPeaks.swift`
- Test: `FitnessPlaylistAppTests/AnalysisQueueTests.swift`

**Interfaces:**
- Consumes: Task 2 `Track.contentSHA256`; Tasks 6–7 detector/analyzer protocols (defined there; stub protocols `BPMDetecting`, `LoudnessMeasuring` with fixture impls here).
- Produces: `AnalysisQueue.enqueue(trackIDs: [UUID], priority: Priority)` (`.playlistAdd` > `.batch`), `func setLiveActive(_: Bool)` (pauses/throttles), `var onProgress: ((UUID, AudioAnalysis?) -> Void)?`; one decode pass per track feeding BPM (T6), LUFS (T7), peaks; cache key `(contentSHA256, analyzerVersion)` in `audio_analysis`; `WaveformPeaks.peaks(for:resolvedPeaksPerSecond:)` capped resolution, invalidated on hash change.

- [ ] **Step 1: Write the failing test**

```swift
func testReanalysisSkippedWhenHashAndVersionUnchanged() { /* second enqueue is a no-op */ }
func testLiveActivePausesQueue() { /* enqueue while live → no detector calls until setLiveActive(false) */ }
func testPlaylistAddJumpsBatchQueue() { /* .playlistAdd processed before earlier .batch items */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … AnalysisQueueTests`. Expected: FAIL.

- [ ] **Step 3: Implement `AnalysisQueue` + `WaveformPeaks`**

Serial background `OperationQueue` (low QoS), resumable across launches (pending = `audio_analysis` missing/stale row), results persisted atomically per track; placeholder state distinct from measured (UI, Task 9, shows “analyzing”).

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … AnalysisQueueTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Analysis FitnessPlaylistAppTests
git commit -m "feat: background analysis queue with hash-keyed caching and peaks"
```

### Task 6: BPM + beat grid (BeatThis!)

**Files:**
- Create: `Core/Analysis/BPMDetector.swift`, `Core/Analysis/BeatGrid.swift`
- Test: `FitnessPlaylistAppTests/BPMTests.swift`, fixtures = synthetic click tracks at known BPM incl. half/double-time patterns

**Interfaces:**
- Consumes: Task 5 decode pass (PCM buffers + sampleRate).
- Produces: `struct Beat { var timeSeconds: Double; var isDownbeat: Bool }`; `protocol BPMDetecting { func detect(pcm: AudioBufferList, sampleRate: Double) throws -> BPMResult }`; `struct BPMResult { var beats: [Beat]; var bpmDetected: Double; var confidence: Confidence; var octaveAmbiguous: Bool }`; `BeatGrid.medianBPM(beats:) -> Double`; manual ops `applyOctaveShift(_ analysis: inout AudioAnalysis, factor: Double)`, `markNoBPM(_:)`, `lockEffectiveBPM(_:_:)`; `BeatGrid.snapToDownbeat(_ seconds: Double, beats: [Beat]) -> Double`, `quantizeCrossfade(seconds:beats:) -> Double` (whole beats of outgoing track).

- [ ] **Step 1: Write the failing test**

```swift
func testClickTrack128DetectedWithin2BPM() throws { /* 128.0 click → bpmDetected ∈ [126,130], confidence != .low */ }
func testHalfTimePatternFlaggedAmbiguousNeverFolded() throws { /* 64↔128 pattern → octaveAmbiguous == true; bpmEffective unchanged until explicit shift */ }
func testNoBPMStateExcludesFromFixedBandFilter() { /* markNoBPM → filter(±2 of 128) excludes it */ }
func testSnapAndQuantize() { /* snap → nearest downbeat; quantize(4.0s on 128bpm grid) → whole beats */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … BPMTests`. Expected: FAIL.

- [ ] **Step 3: Implement `BPMDetector` (BeatThis! via ONNX Runtime, arm64)**

`small0` first pass; `final0` retry when confidence `.low`; median-interval tempo; octave-ambiguity detector (energy at ½/2× interval); store pinned `analyzerVersion` (model+runtime). Runtime linked as dynamic lib; non-sandboxed app so no library-validation issue. If ONNX integration proves infeasible in the pinned toolchain, STOP and escalate — do not substitute Essentia (AGPL) or madmom (NC) without spec change.

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … BPMTests`. Expected: PASS incl. ambiguity flagging. (Real-library ≥90%/≥98% bars are Task 13, not here.)

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Analysis FitnessPlaylistAppTests
git commit -m "feat: BeatThis! BPM/beat-grid detection with octave flagging, no silent folding"
```

### Task 7: Loudness measurement + gain policy

**Files:**
- Create: `Core/Analysis/LoudnessAnalyzer.swift`
- Test: `FitnessPlaylistAppTests/LoudnessTests.swift`

**Interfaces:**
- Consumes: Task 5 decode pass.
- Produces: `protocol LoudnessMeasuring { func measure(pcm:sampleRate:) throws -> LoudnessResult }`; `struct LoudnessResult { var integratedLUFS: Double; var truePeakDBTP: Double }`; `enum GainPolicy { static func appliedGain(integratedLUFS: Double, truePeakDBTP: Double, target: Double = -16, ceiling: Double = -1.5) -> (gainDB: Double, peakLimited: Bool, shortfallLU: Double) }` returning `min(target−I, ceiling−TP)`.

- [ ] **Step 1: Write the failing test**

```swift
func testGainFormulaCapsAtCeiling() {
    let r = GainPolicy.appliedGain(integratedLUFS: -28, truePeakDBTP: -2.0)
    XCTAssertEqual(r.gainDB, 0.5, accuracy: 0.01)        // ceiling −1.5 − TP(−2.0) = 0.5, not 12
    XCTAssertTrue(r.peakLimited); XCTAssertEqual(r.shortfallLU, 11.5, accuracy: 0.01)
}
func testGainFormulaUncapped() {
    let r = GainPolicy.appliedGain(integratedLUFS: -20, truePeakDBTP: -6)
    XCTAssertEqual(r.gainDB, 4.0, accuracy: 0.01); XCTAssertFalse(r.peakLimited)
}
func testKnownToneMeasuresExpectedLUFS() throws { /* 1kHz tone fixture → integrated within ±0.5 LU of reference value */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … LoudnessTests`. Expected: FAIL.

- [ ] **Step 3: Implement `LoudnessAnalyzer` (libebur128, ≥4× true-peak oversampling)**

Pin libebur128 version; feed Task 5 PCM; persist `integratedLUFS/truePeakDBTP/appliedGainDB/peakLimited/loudnessShortfallLU` with analyzer version. Playback applies `appliedGainDB` in Task 3 gain node; files untouched.

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … LoudnessTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Analysis FitnessPlaylistAppTests
git commit -m "feat: libebur128 loudness measurement and capped gain policy (−16 LUFS / −1.5 dBTP)"
```

### Task 8: Playlist domain + scheduler (cuts, segments, transitions)

**Files:**
- Create: `Core/Domain/PlaylistScheduler.swift`, `Core/Domain/CutGeometry.swift`
- Test: `FitnessPlaylistAppTests/SchedulerTests.swift`

**Interfaces:**
- Consumes: `Track`, `Cut`, `PlaylistItem`, `AudioAnalysis` (Tasks 1–2, 6–7), `BeatGrid` snap/quantize (Task 6).
- Produces: `struct ResolvedItem { var sourceItemID: UUID; var trackID: UUID?; var url: URL?; var isSilence: Bool; var durationSeconds: Double; var inFrame: Int64; var outFrame: Int64; var fadeInSeconds: Double; var fadeOutSeconds: Double; var transitionOutSeconds: Double; var gainDB: Double; var segmentID: UUID? }` (`trackID == nil && isSilence == true` = segment remainder silence); `PlaylistScheduler.resolve(playlist:items:cuts:analyses:) -> [ResolvedItem]` (expands segment containers, ephemeral truncation, silence remainders as `isSilence` items); `CutGeometry.validate(cut:trackFrames:) throws`, `forkCutForEdit(_ cut: Cut) -> Cut` (new UUID, used by Task 9 editor); ordering ops keeping `position` unique per playlist; `Playlist.notes: String`.

- [ ] **Step 1: Write the failing test**

```swift
func testSegmentContainerFillsThenSilenceThenAdvances() { /* 2 tracks in 60s segment; total 45s → 15s silence item, then next top-level item */ }
func testOverrunTruncatedEphemerallyNotStored() { /* 90s track in 60s segment → outFrame=cut at 60s; stored Cut unchanged; extending segment restores 90s */ }
func testForkOnEditLeavesOtherPlaylistUntouched() { /* edit via fork → original cut bit-identical */ }
func testCrossfadeBoundClampedToAvailableAudio() { /* transitionOut > remaining → throws/clamps per validate(), never negative frames */ }
func testDuplicateTrackInPlaylistIsDistinctItemWithOwnCut() { }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … SchedulerTests`. Expected: FAIL.

- [ ] **Step 3: Implement `PlaylistScheduler` + `CutGeometry`**

Pure functions over Tasks 1–2 types (no AVFoundation I/O except URL resolution); segment expansion recursive one level (segments contain tracks only — nested segments rejected by construction); silence remainders explicit items so Task 10 countdowns are honest; append-only `edit_event` rows written by callers via `LibraryStore` on every mutation (undo data, Task 9).

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … SchedulerTests`. Expected: PASS (all five).

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Domain FitnessPlaylistAppTests
git commit -m "feat: playlist scheduler — segments, ephemeral truncation, fork-on-edit cuts"
```

### Task 9: Build mode UI

**Files:**
- Create: `Features/Build/LibraryView.swift`, `Features/Build/PlaylistBuilderView.swift`, `Features/Build/CutEditorView.swift`, `Features/Build/ReviewQueueView.swift`
- Test: `FitnessPlaylistAppTests/BuildUITests.swift` (view-model tests; snapshot/visual checks manual per Task 13)

**Interfaces:**
- Consumes: Tasks 2 (`Importer`), 5 (`AnalysisQueue` states), 6 (BPM ops), 8 (scheduler, `forkCutForEdit`), `Playlist.notes`.
- Produces: view models `LibraryViewModel` (search, ±2 BPM band filter around target, no-BPM/unmeasured states, virtualized list), `PlaylistBuilderViewModel` (reorder, segment add/resize, target-duration sum + overrun warning, notes editing, Go Live preflight: missing/unanalyzed named), `CutEditorViewModel` (waveform peaks, trim/fade/crossfade 2 s/4 s defaults, beat-snap suggestion confirm/nudge), `ReviewQueueViewModel` (low-confidence list, ×2/÷2, lock, mark-no-BPM). Editing a cut always forks (Task 8); ⌘Z build-only undo from `edit_event`.

- [ ] **Step 1: Write the failing test**

```swift
func testFixedBPFilterBandAndNoBPMExclusion() { /* target 128 ±2 → 126.5 in, 130 out, noBPM out, unmeasured shown separately */ }
func testGoLivePreflightNamesMissingFiles() { /* deleted reference → preflight blocked, names track, Live never starts */ }
func testCutEditForksInsteadOfMutatingSharedCut() { }
func testTargetDurationOverrunFlagged() { /* segments 60+60, target 90 → overrun warning == true */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … BuildUITests`. Expected: FAIL.

- [ ] **Step 3: Implement the four Build views/view-models**

SwiftUI lists/tables (virtualized — no loading 10⁴ rows into memory); AppKit only where SwiftUI drag/reorder or waveform drawing is inadequate (record the split in code comments). Waveform from Task 5 peaks; analysis placeholders (“analyzing”, confidence badges, LUFS + peak-limited shortfall shown).

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … BuildUITests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Features/Build FitnessPlaylistAppTests
git commit -m "feat: Build mode — library, playlist builder, cut editor, review queue"
```

### Task 10: Live mode kiosk

**Files:**
- Create: `Features/Live/LiveView.swift`, `Features/Live/LiveTransport.swift`
- Test: `FitnessPlaylistAppTests/LiveTests.swift` (state-machine tests against a fake `PlaybackControlling`)

**Interfaces:**
- Consumes: Task 3 `PlaybackControlling`, Task 4 `RecoveryController.state`, Task 8 `ResolvedItem`s, Task 9 preflight result.
- Produces: `LiveViewModel` — `.playing / .heldPaused(reason:snapshot) / .complete` states; transport `togglePlayPause(), next(), restartCurrent(), setVolume(_:), duckHeld(_:)`; hold-to-confirm unlock (≥1.2 s press) to exit to Build; sleep-block assertion lives here (Task 3 activity); wireless warning from output-device info where available (device name + “wireless — latency” class, never blocks).

- [ ] **Step 1: Write the failing test**

```swift
func testHeldBannerOffersOnlyResume() { /* heldPaused → primary action resumeFromHold; no skip control enabled */ }
func testEndOfPlaylistStopsAndHolds() { /* last item ends → .complete, engine paused, no loop */ }
func testUnlockRequiresHold() { /* tap <1.2s does not exit Live; hold does */ }
func testAutoAdvanceUsesStoredTransitions() { /* fake engine records load+transition per item */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … LiveTests`. Expected: FAIL.

- [ ] **Step 3: Implement `LiveView` + `LiveTransport`**

Dark-first, ≥24 pt type / ≥44 pt targets, no color-only state; current + named-next + per-item/segment countdown + remaining-class-time; playlist notes optionally small; recovery banners from Task 4 verbatim (device/track names included). Single-window only (OS mirroring for projector/TV).

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … LiveTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Features/Live FitnessPlaylistAppTests
git commit -m "feat: Live kiosk — locked transport, hold banners, countdowns"
```

### Task 11: Export bundle (backup/portability)

**Files:**
- Create: `Core/Backup/ExportBundle.swift`
- Test: `FitnessPlaylistAppTests/ExportTests.swift`

**Interfaces:**
- Consumes: Task 1 `LibraryStore.backup(to:)` (`VACUUM INTO`), Task 2 storage modes.
- Produces: `ExportBundle.export(to: URL) throws` (bundle dir: `library.sqlite` via VACUUM INTO + `Audio/` copied files + `manifest.json` [tracks by hash, playlists, items, cuts, analyses, notes] + reference-mode entries as manifest-only with missing-file report); `ExportBundle.importBundle(at: URL) throws -> ImportSummary` restoring DB-verbatim so **zero re-analysis** occurs; rejects bundles with schema-version > app version by name.

- [ ] **Step 1: Write the failing test**

```swift
func testBundleRoundTripRestoresWithoutReanalysis() throws { /* export → wipe → import → analyses/cuts identical, detector call count 0 */ }
func testReferenceEntriesExportAsManifestWithMissingReport() throws { /* referenced-but-deleted file listed, import still succeeds */ }
func testFutureSchemaVersionRejectedByName() throws { }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … ExportTests`. Expected: FAIL.

- [ ] **Step 3: Implement `ExportBundle`**

Atomic staging dir → rename to final `.fitnesslibrary` bundle; manifest schema-versioned; copied audio verified by SHA-256 on import.

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … ExportTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Backup FitnessPlaylistAppTests
git commit -m "feat: exportable library bundle (DB + copied audio + manifest)"
```

### Task 12: Updater, diagnostics, distribution (spike-gated)

**Files:**
- Create: `Core/Updates/AppUpdater.swift`, `Core/Diagnostics/DiagnosticsExport.swift`; modify: `App/FitnessPlaylistApp.swift` (freeze setting), `README.md` (Gatekeeper one-time instructions, release process)
- Test: `FitnessPlaylistAppTests/UpdaterTests.swift` (fake release-feed fixtures)

**Interfaces:**
- Consumes: Task 1 version pinning; public GitHub Releases feed format decided by the spike below.
- Produces: `AppUpdater.checkForUpdates()`, `installUpdate()`, `rollback()` (previous `.app` retained alongside), `freezeUpdates: Bool` setting (persisted; when frozen, no check prompts — manual check still allowed, nothing auto-downloads); `DiagnosticsExport.makeRedactedLog() -> URL` (versions, schema, counts, last errors — **no file paths with usernames beyond placeholders, no audio, no telemetry**).

- [ ] **Step 0: Spike (throwaway, before Step 1)**

Build tiny ad-hoc signed stub; test Sparkle-vs-custom-updater under ad-hoc signing from GitHub Releases: signature continuity across updates, quarantine behavior of app-delivered updates, rollback swap. Record decision + spike branch name in `README.md`; delete spike code before Step 3 (kept only in git history/throwaway branch).

- [ ] **Step 1: Write the failing test**

```swift
func testFreezeSuppressesPromptsButNotManualCheck() { }
func testUpdateVerifiesChecksumBeforeSwapAndKeepsPrevious() { /* bad checksum → no swap, previous untouched */ }
func testRollbackRestoresPreviousBundle() { }
func testDiagnosticsContainNoUserPaths() { /* redaction assertions on sample log */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … UpdaterTests`. Expected: FAIL.

- [ ] **Step 3: Implement per spike outcome**

Appcast/feed = GitHub Releases JSON or Sparkle appcast as spiked; EdDSA/checksum verification mandatory before swap; swap = stage new bundle beside running app, atomic rename, keep previous until next successful launch; freeze toggle in Settings + Live-adjacent “updates frozen” indicator never during playback. Release checklist in `README.md`: sign ad-hoc, zip, GitHub Release (public repo), feed update, previous-version retention.

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … UpdaterTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Updates FitnessPlaylistApp/Core/Diagnostics FitnessPlaylistApp/App README.md FitnessPlaylistAppTests
git commit -m "feat: explicit in-app updates with rollback/freeze, redacted diagnostics"
```

### Task 13: Hardening + acceptance (calibration-gated)

**Files:**
- Create: `FitnessPlaylistAppTests/AcceptanceTests.swift`, `docs/acceptance-checklist.md`
- Modify: `README.md` (pinned versions final: Xcode/Swift/GRDB/SQLite/ONNX/libebur128/model versions)

**Interfaces:**
- Consumes: Tasks 1–12 complete.
- Produces: an executed acceptance record — automated drills in `AcceptanceTests` (crash-kill relaunch restored paused via journal fixture, device-switch simulation, corrupt-ingest fuzz corpus, 10⁴-track synthetic library scroll/filter/Go Live timing, loudness adjacency on fixture playlist) plus manual checklist outcomes from the two scheduled instructor sessions (BPM ground-truth labeling on her ingested tracks; live rehearsal in her room/PA).

- [ ] **Step 1: Write the failing test**

```swift
func testCrashDrillRestoresPausedWithin1s() throws { /* kill -9 a test host mid-play → relaunch → .heldPaused, |saved−actual| ≤1s, zero audio before play */ }
func testTenThousandTrackLibraryStaysResponsive() throws { /* synthetic 10k rows: search+filter+preflight < 1s budgets asserted */ }
func testFixturePlaylistLoudnessAdjacency() throws { /* adjacent applied loudness within ±1 LU unless peakLimited (then shortfall>0 recorded) */ }
```

- [ ] **Step 2: Run, verify fail**

Run: `xcodebuild test … AcceptanceTests` + walk `docs/acceptance-checklist.md`. Expected: initially FAIL/red on any unmet bar — each red item is a bug against Tasks 1–12, fixed in its owning task (no hardening-only hacks).

- [ ] **Step 3: Execute calibration sessions**

Session A: she ingests her real files; label ≥30 representative tracks’ true BPM; assert **≥90% within ±2 auto, ≥98% after ≤1 ×2/÷2, 0 silent octave errors** — misses go to review-queue UX fixes in Task 9, not threshold tweaks. Session B: full class rehearsal on her PA (wired + one wireless warning check, distance/legibility, loudness target sanity vs room — retune −16 default only by spec amendment if the room demands hotter).

- [ ] **Step 4: Run, verify pass**

Run: `xcodebuild test … AcceptanceTests`; checklist signed off in `docs/acceptance-checklist.md`. Expected: all green + both sessions recorded. **No class-critical use before this passes.**

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistAppTests docs/acceptance-checklist.md README.md
git commit -m "test: acceptance drills + calibration record (BPM/loudness/live rehearsal)"
```
