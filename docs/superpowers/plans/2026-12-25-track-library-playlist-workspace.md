# Track Library, Playlist Catalog, and Playlist Workspace Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild the app around a Track Library, a Playlist catalog with Walk-in/Main/Walk-out entries, a demo-matching Playlist Workspace with Track Segments and Playlist-bound Cues/Edits/Joins, Auto Normalize, tombstone/relink flows, and a Locked Live mode per `docs/superpowers/specs/2026-12-25-track-library-playlist-workspace-design.md`.

**Architecture:** Schema v5 is a clean cutover (local data is disposable). New domain modules hold pure annotation, timing, playback-program, and Live-traversal logic; `LibraryRepository` and `PlaylistRepository` own storage; `PlaybackProgramBuilder` expands edited entries into contiguous engine `ResolvedItem` chunks sharing one Playlist Entry identity. SwiftUI workspace shells are backed by observable view models, and one `PlaybackEngine` serves Edit preview and Live.

**Tech Stack:** macOS 14+, Apple Silicon, Swift 5 language mode (Swift 6.4.4 toolchain), SwiftUI/AppKit, GRDB/SQLite (schema v5), AVFoundation/AVAudioEngine, XCTest, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-25-track-library-playlist-workspace-design.md`
**Language:** `CONTEXT.md`

## Global Constraints

- macOS 14+, arm64, non-sandboxed, ad-hoc signed; no new third-party dependencies.
- Local data disposable: schema v5 is a destructive cutover; do not write data migrations.
- Source audio is never modified; Hard Cuts and Levels are virtual, stored in app data.
- Tag raw values exact: `low`, `steady`, `build`, `drop`, `break`, `other`. Colors: Low blue, Steady green, Build orange, Drop pink/red, Break purple, Other gray. Cue tags are optional; Segment tag/color and name are required.
- Source Time drives waveform positions, Cues, Segments, Edits, and Edit-mode cue timestamps. Effective Time drives Live, playback, and clocks.
- Hard cuts never collapse the waveform: full Source Time stays visible; cut spans receive the gray zebra overlay across the entire waveform band (background + waveform).
- Default Join is a 1 s crossfade between every consecutive pair, including Walk-in/Main/Walk-out boundaries. Program start/end have no fade. Join modes: `crossfade`, `fadeOutIn`, `hardCut`; manual Joins are first-class.
- Auto Normalize defaults ON per Playlist; target fixed at −16 LUFS integrated / −1.5 dBTP ceiling. Level range −12…+12 dB, 0.5 dB steps, default 0.
- Live safety is unchanged: no autoplay; hold-to-edit; held Restart/Next; Duck; 8 s follow pause after manual scroll; dark high-legibility glyph-centric UI; targets ≥44 pt; color never alone.
- All Playlist/annotation changes auto-save; session undo/redo per Playlist; Live has no undo; destructive deletes confirm.
- Existing audio engine, analysis engines, recovery/journal, updater, diagnostics, Show in Finder, and export infrastructure stay; obsolete cue-sheet/Build UI and tests are removed.
- Run `swift test --filter <Suites>` per task; after adding/removing files run `xcodegen generate`; final gate is `swift test` and `xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'`.

## Review Focus

Tests that pin the spec's implied failure modes are in the named tasks.

1. Cut at a track end/start plus a 1 s crossfade uses only audible portions, never cut audio; a chunk shorter than the Join clamps safely (Task 3).
2. Cue placement when cuts shift or remove it: dual Source/Effective Edit timestamps, “In cut” rows, clipped range cues, and Live never activating cut-out cues (Tasks 1, 3, 13).
3. Tombstone lifecycle: deleting a track leaves Playlist entries and annotations; Locate or identical re-import restores Segment/Cue/Edit data; all-unavailable preflight blocks Live (Tasks 2, 4, 9, 13).
4. Source-folder add/rescan/watch/remove and drag/explicit import never create duplicates, never delete library tracks on folder removal, and never touch referenced source files (Tasks 4, 6).
5. Scrub/playhead inside a cut snaps to a playable edge and never schedules cut frames; Edit preview stops at selected-entry end; Live never autoplays (Tasks 11, 12, 13).

---

## File Structure

New/modified implementation files (paths are authoritative):

```
CONTEXT.md
Core/Domain/
  AnnotationTag.swift          // shared fixed tag palette
  PlaylistModel.swift          // Playlist, PlaylistEntry, PlaylistCue, PlaylistEdit, Join
  TrackSegment.swift           // track-level Segment
  AnnotationRules.swift        // normalization, overlap splitting, validation
  PlaylistTiming.swift         // source/effective mapping, durations, cue labels
  PlaybackProgram.swift        // Playlist -> PlaybackProgram/ResolvedItem chunks
  LiveTraversal.swift          // effective cue/next/clock/entry mapping (rewritten)
Core/Storage/
  Models.swift                 // reshaped Track/SourceFolder/PlaybackSnapshot/etc.
  LibraryStore.swift           // schema v5 tables
  LibraryRepository.swift      // tracks, segments, source folders
  PlaylistRepository.swift     // playlists, entries, cues, edits, joins, snapshots
  PlaybackJournal.swift        // logical entry + effective position journal
Core/Ingest/
  Importer.swift               // extend revive/locate/content-hash behavior
  SourceFolderScanner.swift
  SourceFolderCoordinator.swift
Core/Analysis/
  AnalysisQueue.swift          // add observable states + retry
  AnalysisMonitor.swift        // UI-facing queue model/popover state
Features/Shared/
  TagChip.swift
Features/Start/
  StartPageView.swift
Features/Library/
  LibraryView.swift, LibraryViewModel.swift
  TrackInspectorView.swift, TrackInspectorViewModel.swift
  AnalysisQueuePopover.swift, SourceFoldersPopover.swift
Features/Playlists/
  PlaylistCatalogView.swift, PlaylistCatalogViewModel.swift, PlaylistCardView.swift
Features/Playlist/
  PlaylistWorkspaceView.swift, PlaylistWorkspaceViewModel.swift
  PlaylistTracklistView.swift, PlaylistTransportStrip.swift
  AnnotationListView.swift, JoinEditorPopover.swift
  WaveformEditorView.swift, WaveformEditorViewModel.swift
  EditPreviewController.swift
Features/Live/
  LiveView.swift, LiveTransport.swift  // rewritten around PlaybackProgram
App/
  AppShell.swift, FitnessPlaylistApp.swift
Core/Backup/ExportBundle.swift // manifest follows new schema
FitnessPlaylistAppTests/       // replace obsolete cue-sheet/Build tests; add per task below
```

Removed during Task 1: `Features/Build/*`, old `Features/Live/*`, `Core/Domain/{CutGeometry,PlaylistScheduler,SongCueSheet}.swift`, `BuildRepository.swift`, and tests that only cover the superseded Build/cue-sheet model (`BuildUITests`, `BuildWorkspaceViewModelTests`, `SongCueSheetTests`, `SongCueRepositoryTests`, `SongEditorViewModelTests`, `LiveTests`, `LiveTraversalTests`, `LiveTraversalViewModelTests`, `SchedulerTests`, `AcceptanceTests`). Retain and adapt `AnalysisQueueTests`, `BPMTests`, `LoudnessTests`, `IngestTests`, `PlaybackEngineTests`, `RecoveryTests`, `StorageTests`, `TrackFileAccessTests`, `ExportTests`, `UpdaterTests`.

---

### Task 1: Fresh foundation — schema v5, new domain models, pure rules/timing

**Files:**
- Create: `Core/Domain/AnnotationTag.swift`, `TrackSegment.swift`, `PlaylistModel.swift`, `AnnotationRules.swift`, `PlaylistTiming.swift`
- Modify: `Core/Storage/Models.swift`, `Core/Storage/LibraryStore.swift`, `App/AppShell.swift`, `App/FitnessPlaylistApp.swift`, `Core/Backup/ExportBundle.swift` (compile adaptation)
- Delete: superseded Build/Live feature/domain files and obsolete tests listed in File Structure
- Test: `FitnessPlaylistAppTests/AnnotationRulesTests.swift`, `PlaylistTimingTests.swift`; rewrite `StorageTests.swift`

**Interfaces:**
- Produces:
  - `enum AnnotationTag: String, Codable, CaseIterable, Equatable { case low, steady, build, drop, break, other; var label: String }`
  - `struct TrackSegment: Identifiable, Equatable { let id: UUID; var trackID: UUID; var startSeconds: Double; var endSeconds: Double; var name: String; var tag: AnnotationTag }`
  - `enum PlaylistEntryRole: String, Codable { case walkIn, main, walkOut }`
  - `enum JoinMode: String, Codable { case crossfade, fadeOutIn, hardCut }`
  - `struct Join: Equatable { var mode: JoinMode; var outSeconds: Double; var inSeconds: Double; var beatSnap: Bool; static let crossfade1s: Join }` (defaults: crossfade, 1, 1, false)
  - `struct Playlist: Identifiable, Equatable { let id: UUID; var name: String; var autoNormalize: Bool; var createdAt: Date; var updatedAt: Date }`
  - `struct PlaylistEntry: Identifiable, Equatable { let id: UUID; var playlistID: UUID; var trackID: UUID; var role: PlaylistEntryRole; var position: Int; var titleOverride: String?; var subtitle: String; var brief: String; var join: Join }`
  - `struct PlaylistCue: Identifiable, Equatable { let id: UUID; var playlistID: UUID; var entryID: UUID; var startSeconds: Double; var endSeconds: Double?; var text: String; var tag: AnnotationTag? }`
  - `enum PlaylistEditKind: String, Codable { case hardCut, level }`
  - `struct PlaylistEdit: Identifiable, Equatable { let id: UUID; var playlistID: UUID; var entryID: UUID; var kind: PlaylistEditKind; var startSeconds: Double; var endSeconds: Double?; var gainDB: Double }` (hard cut requires end > start; level uses end=nil for whole entry)
  - `struct SourceFolder: Identifiable, Equatable { let id: UUID; var path: URL; var mode: StorageModeChoice; var addedAt: Date; var lastScanAt: Date? }`
  - `Track.Status` gains `.deleted`; `Track` gains `deletedAt: Date?`.
  - `enum AnnotationRules`: `normalizedCues(_:entryDuration:)`, `insertingCue(_:into:entryDuration:) throws`, `normalizedSegments(_:trackDuration:)`, `insertingSegment(_:into:trackDuration:) throws`, `normalizedEdits(_:entryDuration:)`, `insertingHardCut(_:into:entryDuration:) throws`, `clampedLevelGain(_ gainDB: Double) -> Double` (round to 0.5 step, clamp −12…+12).
  - `struct TimeMapping`: `sourceDuration`, `audibleRanges: [Range<Double>]`, `effectiveDuration`, `effectiveTime(forSourceTime:) -> Double?`, `sourceTime(forEffectiveTime:) -> Double?`, `isInCut(_:)`, `nearestPlayableSourceTime(to:)`.
  - `struct CueTimestampLabel`: `sourceText`, `effectiveText: String?`, `isInCut`, `editText`, `liveText`.
  - `enum PlaylistTiming`: `mapping(trackDuration:edits:)`, `effectiveDuration(trackDuration:edits:)`, `joinOverlap(join:outgoingEffectiveDuration:incomingEffectiveDuration:)`, `mainWallClockDuration(entries:effectiveDurations:)`, `cueLabel(_:mapping:)`.
  - Schema v5 tables: `track` (+`deleted_at`), `track_segment`, `playlist`, `playlist_entry`, `playlist_cue`, `playlist_edit`, `source_folder`, plus retained engine/analysis tables (`audio_analysis`, `waveform_peaks`, `beat`, `library_setting`, `playback_state`). Exact columns: entries carry `role`, `position`, `title_override`, `subtitle`, `brief`, `join_mode`, `join_out_seconds`, `join_in_seconds`, `join_beat_snap`; cues/edits FK to playlist and entry with `ON DELETE CASCADE`; entries FK track `ON DELETE RESTRICT`.

- [ ] **Step 1: Write failing domain/storage tests**

```swift
func testInsertingRangeCueSplitsExistingRangesAndPreservesPoints() throws {
    let a = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 10, endSeconds: 50, text: "a", tag: .low)
    let pnt = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 25, endSeconds: nil, text: "point", tag: nil)
    let inserted = try AnnotationRules.insertingCue(
        PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 20, endSeconds: 40, text: "b", tag: .build),
        into: [a, pnt], entryDuration: 100
    )
    XCTAssertEqual(inserted.filter { $0.endSeconds != nil }.map(\.startSeconds), [10, 20, 40])
    XCTAssertEqual(inserted.first?.id, a.id)
    XCTAssertTrue(inserted.contains { $0.id == pnt.id })
}

func testHardCutsCannotOverlap() {
    let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 10, endSeconds: 20, gainDB: 0)
    XCTAssertThrowsError(try AnnotationRules.insertingHardCut(
        PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 15, endSeconds: 25, gainDB: 0),
        into: [cut], entryDuration: 100
    ))
}

func testTimeMappingSkipsCutsAndCueLabelsShowBothTimes() {
    let cut = PlaylistEdit(id: UUID(), playlistID: p, entryID: e, kind: .hardCut, startSeconds: 30, endSeconds: 40, gainDB: 0)
    let m = PlaylistTiming.mapping(trackDuration: 100, edits: [cut])
    XCTAssertEqual(m.effectiveDuration, 90)
    XCTAssertEqual(m.effectiveTime(forSourceTime: 50), 40)
    XCTAssertNil(m.effectiveTime(forSourceTime: 35))
    XCTAssertEqual(m.sourceTime(forEffectiveTime: 40), 50)
    XCTAssertEqual(m.nearestPlayableSourceTime(to: 35), 40)
    let shifted = PlaylistCue(id: UUID(), playlistID: p, entryID: e, startSeconds: 50, endSeconds: nil, text: "go", tag: .drop)
    XCTAssertEqual(PlaylistTiming.cueLabel(shifted, mapping: m).editText, "0:50 → effective 0:40")
    XCTAssertEqual(PlaylistTiming.cueLabel(shifted, mapping: m).liveText, "0:40")
}
```

Also test: level clamped to −12…+12 in 0.5 steps; `joinOverlap(crossfade:1s)` = 1s, `fadeOutIn`/`hardCut` = 0; main wall-clock sum minus crossfade overlap, walk-in/out ignored; invalid ranges dropped/clamped; segments normalized/split. In `StorageTests`, assert schema version 5 and new table columns/FKs; no migration test for v4 data.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter 'AnnotationRulesTests|PlaylistTimingTests|StorageTests'`
Expected: build/test failure because new types/tables are absent.

- [ ] **Step 3: Implement domain, schema, and cutover compile fixes**

- Add the new domain files; use `PlaylistEntry` (remove the old `PlaylistScheduler` `PlaylistEntry` first).
- `LibraryStore`: `schemaVersion = 5`; drop obsolete v1–v4 domain tables and create the new v5 schema (local data disposable); update the minimal shell in `AppShell.swift` so the app compiles (placeholder Start page) and adjust `ExportBundle.swift` to compile against new models (full export manifest in Task 15).
- Remove obsolete Build/Live source + tests from File Structure; keep core engine/analysis/updater/recovery tests. Run `xcodegen generate`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter 'AnnotationRulesTests|PlaylistTimingTests|StorageTests'` then `swift test`
Expected: PASS; retained core suites green.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add -A
git commit -m "refactor: fresh workspace domain and schema v5 foundation"
```

---

### Task 2: Repositories — Library, Playlist snapshots, tombstones, relink

**Files:**
- Create: `Core/Storage/LibraryRepository.swift`, `Core/Storage/PlaylistRepository.swift`
- Modify: `Core/Ingest/Importer.swift`, `Core/Storage/PlaybackJournal.swift` (if compile needs)
- Test: `LibraryRepositoryTests.swift`, `PlaylistRepositoryTests.swift`, extend `IngestTests.swift`

**Interfaces:**
- Consumes: Task 1 models/schema.
- Produces:
  - `struct LibraryRepository`: `init(store:)`; `loadTracks(includeUnavailable:) throws -> [Track]`; `loadTrack(id:) throws -> Track?`; `updateTrackMetadata(id:title:artist:genre:) throws`; `markTrackDeleted(id:) throws` (soft-delete status/deletedAt; caller handles Trash); `updateTrackAfterLocate(id:url:mode:) throws`; `loadSegments(trackID:) throws -> [TrackSegment]`; `saveSegments(trackID:segments:) throws` (normalizes/splits via AnnotationRules).
  - `struct PlaylistSnapshot: Equatable { var playlist: Playlist; var entries: [PlaylistEntry]; var cues: [PlaylistCue]; var edits: [PlaylistEdit]; var segmentsByTrack: [UUID: [TrackSegment]] }`
  - `struct PlaylistRepository`: `init(store:)`; `loadPlaylists() throws -> [Playlist]`; `loadPlaylist(id:) throws -> Playlist?; createPlaylist(name:) throws -> Playlist; renamePlaylist(id:name:) throws; setAutoNormalize(playlistID:enabled:) throws; duplicatePlaylist(id:) throws -> Playlist; deletePlaylist(id:) throws`; `loadSnapshot(playlistID:) throws -> PlaylistSnapshot`; `loadAllSnapshots() throws -> [PlaylistSnapshot]`; `saveSnapshot(_:) throws` (transactional replace/upsert of playlist, entries, cues, edits, and `segmentsByTrack`; preserves IDs; auto-updates `updatedAt`).
  - `Importer.relink(trackID: UUID, to url: URL, mode: StorageModeChoice) throws -> Track` (requires exact content hash, revives deleted/missing row, preserves metadata/segments). `importFile`/`importBatch` when content hash matches a deleted/missing track revives that row instead of reporting duplicate; fresh duplicate of a present track still reports duplicate. `ImportReport.revivedTrackIDs: [UUID]`.
  - Playlist entry/track default: adding an entry defaults to end of Main with `Join.crossfade1s`; track deletion never cascades to entries.

- [ ] **Step 1: Write failing tests**

Tests to write:
- `LibraryRepositoryTests`: `testSoftDeleteHidesFromLibraryButKeepsSegmentsAndTrackRow`; `testLocateRevivesDeletedTrackAndKeepsSegments`; `testSaveSegmentsSplitsOverlappingRange`.
- `PlaylistRepositoryTests`: `testCreatePlaylistDefaultsAutoNormalizeOn`; `testSaveSnapshotRoundTripsEntryRolePresentationJoinCueEditAndSegments`; `testDeletingLibraryTrackLeavesEntryAndAnnotationsIntact`; `testDeletePlaylistCascadesEntriesCuesEditsButNotTracks`; `testSaveSnapshotPreservesEntryIdentityAfterReorder`.
- `IngestTests`: `testImportingIdenticalContentAfterDeleteRevivesTrackIDAndPreservesSegments`; `testRelinkRejectsDifferentContentHash`.
Use in-memory `LibraryStore` as existing tests do.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter 'LibraryRepositoryTests|PlaylistRepositoryTests|IngestTests'`
Expected: build failure (repositories absent) or assertion failure.

- [ ] **Step 3: Implement repositories and importer revive/relink**

Use GRDB transactions for `saveSnapshot`; delete-and-reinsert child rows inside transaction while keeping playlist/entry IDs stable; enforce FK `ON DELETE RESTRICT` for entry→track. Modify Importer content-hash lookup to revive `deleted`/`missing` rows and update `ImportReport`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter 'LibraryRepositoryTests|PlaylistRepositoryTests|IngestTests'`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Storage/LibraryRepository.swift FitnessPlaylistApp/Core/Storage/PlaylistRepository.swift FitnessPlaylistApp/Core/Ingest/Importer.swift FitnessPlaylistAppTests
git commit -m "feat: workspace repositories, tombstones, and track relink"
```

---

### Task 3: PlaybackProgram builder — chunks, Joins, Auto Normalize, Level, cue projection

**Files:**
- Create: `Core/Domain/PlaybackProgram.swift`
- Test: `PlaybackProgramTests.swift`

**Interfaces:**
- Consumes: Task 1 `PlaylistTiming`, models; existing `ResolvedItem`/`PlaybackEngine` in `Core/Audio/PlaybackEngine.swift`; existing `AudioAnalysis`.
- Produces:
  - `struct PlaybackProgram: Equatable { var items: [ResolvedItem]; var entries: [ProgramEntry]; var mainDuration: Double; var programDuration: Double }`
  - `struct ProgramEntry: Identifiable, Equatable { let id: UUID; let entry: PlaylistEntry; let track: Track; let effectiveDuration: Double; let sourceMapping: TimeMapping; let cues: [ProgramCue]; let segments: [TrackSegment]; let programItemIndices: [Int]; let join: Join; let autoGainDB: Double; let levelOffsets: [Range<Double>: Double] }`
  - `struct ProgramCue: Identifiable, Equatable { let id: UUID; let sourceStart: Double; let sourceEnd: Double?; let audibleRanges: [Range<Double>]; let text: String; let tag: AnnotationTag?; var isInCut: Bool }`
  - `enum PlaybackProgramBuilder { static func build(playlist:entries:tracks:segments:cues:edits:analyses:skipUnavailable:) -> PlaybackProgram }`
  - Rules: one `ResolvedItem` per audible span between Hard Cuts, all sharing `sourceItemID = entry.id`; only first chunk carries Join fade-in and only last carries Join fade-out/crossfade; crossfade overlap = `PlaylistTiming.joinOverlap` clamped to last/first chunk duration; Level ranges split chunks at range boundaries and offset gain; auto normalize applies analysis `appliedGainDB` to every chunk when playlist.autoNormalize is on; Level adds offset; unavailable entries skipped (or represented only in `Main` timing as not playable); chunks keep track source frame ranges, gain, fades, transition; Walk-in/Walk-out excluded from `mainDuration`.

- [ ] **Step 1: Write failing tests**

Tests:
- `testDefaultJoinIsOneSecondCrossfadeBetweenEveryConsecutivePair` (3 entries → 2 s removed from `programDuration`; walk-in/main/walk-out included).
- `testCrossfadeUsesAudibleTailAndHeadWhenEntryHasEdgeCuts`: song1 20 s with cut 17–20 (audible 0–17), song2 20 s with cut 0–3 (audible 3–20), 1 s crossfade → outgoing chunk ends at 17 s source, incoming begins at 3 s source; crossfade never reads cut frames.
- `testFadeOutInDoesNotReduceDuration`, `testHardCutJoinHasZeroOverlap`.
- `testHardCutInsideTrackProducesChunksSharingSourceItemID`; no overlapping cut allowed; effective durations/durations.
- `testAutoNormalizeBaselinePlusLevelOffset`, `testAutoNormalizeOffMakesLevelAbsolute`, `testLevelRangeSplitsChunk`; positive gain/peak ceiling follows existing `GainPolicy`.
- `testProgramCueExcludesFullyCutCueAndClipsSpanningRange`, `testWalkRolesExcludedFromMainDuration`, `testSkipUnavailableOmitsTombstoneAndJoinsNeighbors`.
- `testAnalyzingTrackProducesPlayableProgramWithUnityGain` (missing analysis still playable), `testProgramStartAndEndHaveNoFade`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter PlaybackProgramTests`
Expected: build failure.

- [ ] **Step 3: Implement PlaybackProgram**

Implement pure builder; reuse `ResolvedItem` engine contract. Map each chunk's `inFrame`/`outFrame` from source seconds × track sample rate clamped to `durationFrames`; source frames only. Compute gains from analysis + edits; `ProgramEntry.programItemIndices` maps engine chunk indices to logical entry.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter PlaybackProgramTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Domain/PlaybackProgram.swift FitnessPlaylistAppTests/PlaybackProgramTests.swift
git commit -m "feat: build playback programs with cuts, joins, and normalization"
```

---

### Task 4: Source folders and visible analysis queue

**Files:**
- Create: `Core/Ingest/SourceFolderScanner.swift`, `SourceFolderCoordinator.swift`, `Core/Analysis/AnalysisMonitor.swift`
- Modify: `Core/Analysis/AnalysisQueue.swift` (add state snapshots, retry, stage updates)
- Test: `SourceFolderTests.swift`, extend `AnalysisQueueTests.swift`, `IngestTests.swift`

**Interfaces:**
- Consumes: Task 2 `LibraryRepository`, `Importer`; existing `AnalysisQueue`.
- Produces:
  - `struct SourceFolderScanner { static func audioFileURLs(recursivelyUnder root: URL) -> [URL] }` (regular files, supported audio extension check; deterministic sort).
  - `final class SourceFolderCoordinator` (main-actor or `@MainActor`): `addFolder(url:mode:) async throws`, `removeFolder(id:)`, `scanNow(id:) async`, `start()`, `stop()`; watches folders for new files; calls importer/service to import only new content hashes, then enqueues analysis; removing folder only removes config. `onImportSummary` callback.
  - `struct AnalysisJob: Identifiable, Equatable { let trackID: UUID; var stage: AnalysisStage; var state: AnalysisJobState; var queuePosition: Int? }`; `enum AnalysisStage { waveform, bpm, loudness, saving }`; `enum AnalysisJobState { queued, running, failed(String), completed }`; `struct AnalysisQueueSnapshot { active, queued, failed, completedCount }`.
  - `AnalysisQueue` additions: `onStateChange: ((AnalysisQueueSnapshot) -> Void)?`, `func snapshot() -> AnalysisQueueSnapshot`, `func retry(trackID: UUID)`, stage reports at detected boundaries (waveform accumulation, BPM/loudness consumption, finish/save). `enqueueStale` ignores `deleted` tracks and `missing`.
  - `@MainActor final class AnalysisMonitor: ObservableObject` publishes `snapshot`, `@Published private(set) var jobs`, forwards `onStateChange` on main, exposes `retry(trackID:)`.

- [ ] **Step 1: Write failing tests**

Tests:
- `SourceFolderTests`: recursive scan finds nested mp3/m4a/wav, ignores txt/hidden; adding folder imports existing files; rescan after adding file imports only new file; removing folder doesn't remove tracks; reference folder mode leaves source files intact; copy mode copies inside library.
- `AnalysisQueueTests`: `testSnapshotTracksQueuedRunningFailedCompleted`, `testRetryFailedTrackRequeuesWithBPM`, `testStageTransitionsAreMonotonic`, `testEnqueueStaleIgnoresDeletedTracks`.
- `IngestTests`: drag/explicit import includes non-audio rejection line; duplicate content skipped.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter 'SourceFolderTests|AnalysisQueueTests|IngestTests'`
Expected: build failure for new types / failing assertions.

- [ ] **Step 3: Implement scanner/coordinator/monitor and queue state reporting**

Use a timer/`DispatchSource` directory watcher or FSEvents wrapper for folder changes; scan diff by content hash via repository. Do not block main thread on scans; never auto-import while Live active if existing live pause contract applies. Wire retry to enqueue with `playlistAdd`/high priority; clear failed on success.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter 'SourceFolderTests|AnalysisQueueTests|IngestTests'`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Core/Ingest/SourceFolderScanner.swift FitnessPlaylistApp/Core/Ingest/SourceFolderCoordinator.swift FitnessPlaylistApp/Core/Analysis/AnalysisQueue.swift FitnessPlaylistApp/Core/Analysis/AnalysisMonitor.swift FitnessPlaylistAppTests
git commit -m "feat: source folder scanning and visible analysis queue"
```

---

### Task 5: Shared Tag UI and reusable WaveformEditor component

**Files:**
- Create: `Features/Shared/TagChip.swift`, `Features/Playlist/WaveformEditorView.swift`, `Features/Playlist/WaveformEditorViewModel.swift`, `Core/Domain/WaveformGeometry.swift` (pure layout/hit-test/mapping helpers)
- Test: `WaveformEditorViewModelTests.swift`, `WaveformGeometryTests.swift`

**Interfaces:**
- Consumes: `TrackSegment`, `PlaylistCue`, `PlaylistEdit`, `TimeMapping`, `Track`, `WaveformPeaks`.
- Produces:
  - `struct WaveformGeometry`: `sourceTime(atNormalizedX:)`, `normalizedX(forSourceTime:)`, `selection(from:to:)`, `hitTest(point:segments:cues:edits:)`.
  - `@MainActor final class WaveformEditorViewModel: ObservableObject`: inputs `track`, `peaks`, `segments`, `cues`, `edits`; `@Published var playheadSourceSeconds`, `@Published var selection: TimeRange?`, `@Published var interactionMode: .playlist | .segmentOnly`, `@Published var selectionPopover: SelectionRequest?`; methods `pointerDown/move/up` or SwiftUI drag callbacks, `clearSelection`, `selectSegment(at:)`, `sourceTimeForScrub`, `effectiveProgress`. Pure decisions live in VM; NSView draws only.
  - `struct WaveformEditorView: NSViewRepresentable`: full-source waveform; colored Segment bands; Cue point/range markers (dimmed when in cut); Edit zebra overlay across whole waveform band (background + bars) for cut spans; Level subtle badge/region; selection highlight; playhead line; supports click/drag; accessibility labels.
- No pixel tests; pure geometry/VM tests. UI adheres to dark/light legibility and anchor popover.

- [ ] **Step 1: Write failing tests**

Tests: `testClickMovesPlayheadAndSmallDragDoesNotSelect` (threshold >2 s or equivalent), `testDragSetsSelectedSourceRangeAnchoredToGeometry`, `testHitTestPrefersCuePointThenRangeThenSegment`, `testCutSpanZebraAndMarkersClassifiedDimmed`, `testSegmentOnlyModeDoesNotEmitPlaylistPopover`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter 'WaveformGeometryTests|WaveformEditorViewModelTests'`
Expected: build failure.

- [ ] **Step 3: Implement geometry, VM, and NSViewRepresentable**

Load peaks via existing `WaveformPeaks` reader (or pass cached peaks from VM); draw using CoreGraphics/AppKit in `draw(_:)`; overlay SwiftUI popover anchored via preference/anchor or present from parent using selection rect. Colors from `AnnotationTag` mapping.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter 'WaveformGeometryTests|WaveformEditorViewModelTests'`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Shared/TagChip.swift FitnessPlaylistApp/Features/Playlist/WaveformEditorView.swift FitnessPlaylistApp/Features/Playlist/WaveformEditorViewModel.swift FitnessPlaylistApp/Core/Domain/WaveformGeometry.swift FitnessPlaylistAppTests
git commit -m "feat: shared tag chips and waveform editor foundation"
```

---

### Task 6: Start Page and Track Library UI

**Files:**
- Create: `Features/Start/StartPageView.swift`, `Features/Library/LibraryView.swift`, `LibraryViewModel.swift`, `AnalysisQueuePopover.swift`, `SourceFoldersPopover.swift`
- Modify: `App/AppShell.swift` (navigation shell minimal until Task 15)
- Test: `LibraryViewModelTests.swift`

**Interfaces:**
- Consumes: Tasks 2/4 repos/import/analysis; `WaveformEditor` not needed here.
- Produces:
  - `enum StartTab { case library, playlists }`; `StartPageView` tabs with Library default, Playlists tab placeholder until Task 8.
  - `@MainActor final class LibraryViewModel: ObservableObject`: `@Published var rows: [LibraryRow]`, `searchText`, `sort: LibrarySort`, `bpmFilter: BPMFilter?`, `selection: Set<UUID>`; `refresh()`, `importFiles(urls:mode:)`, `importFromDrop(urls:)`, `deleteSelection()` (confirmation; soft delete/Track Library removal service), `updateBPM(trackID:bpm:)`, `segments(for:)`, `addToPlaylist(trackIDs:playlistID:)`, `locate(trackID:)`, `reveal(trackID:)`; computed `visibleRows`. `LibraryRow` has track, analysis, analysisJob state, segments count.
  - `LibraryView`: sortable/searchable table; columns Title, Artist, Duration, BPM, Genre, Analysis; toolbar Source Folders popover, Analysis queue popover, BPM-band filter; multi-select; context menu actions from spec; drag source for Library tracks; accepts file drops via `.onDrop`; BPM inline correction; missing/deleted caution.
  - `AnalysisQueuePopover`, `SourceFoldersPopover`: spec UI contents.
- File deletion/Trash helper: app-managed copy trashed, reference untouched; library refresh + playlist tombstones.

- [ ] **Step 1: Write failing tests**

Tests: `testSearchSortAndBPMBandFilter`, `testInlineBPMCorrectionPersistsAndRefreshesRow`, `testMultiSelectAddToPlaylistAppendsToMain`, `testDeleteMovesOnlyManagedCopyToTrashAndKeepsPlaylistTombstone` (inject file trash handler), `testDropImportEnqueuesAnalysis`, `testSourceFolderPopoverAddRemoveState`, `testAnalysisQueuePopoverCountsAndRetry`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter LibraryViewModelTests`
Expected: build failure.

- [ ] **Step 3: Implement Library VM/views and Start page**

Wire `AppShell` to construct `LibraryViewModel` and show `StartPageView` placeholder with real Library tab. Use `NSWorkspace.shared.activateFileViewerSelecting` for Show in Finder; use `FileManager.trashItem` for managed audio; preserve exact spec context menu actions (`Add to Playlist ▸`, `Edit Info/BPM`, `Edit Segments…`, `Segments ▸`, `Show in Finder`, `Locate…`, `Delete`).

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter LibraryViewModelTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Start FitnessPlaylistApp/Features/Library FitnessPlaylistApp/App/AppShell.swift FitnessPlaylistAppTests/LibraryViewModelTests.swift
git commit -m "feat: start page and track library UI"
```

---

### Task 7: Track Inspector — metadata, BPM, and shared Segments

**Files:**
- Create: `Features/Library/TrackInspectorView.swift`, `TrackInspectorViewModel.swift`
- Modify: `LibraryView.swift` (open inspector; context action), `AppShell.swift` wiring
- Test: `TrackInspectorViewModelTests.swift`

**Interfaces:**
- Consumes: `LibraryRepository`, `WaveformEditorViewModel` segment mode, `WaveformPeaks`, `BeatGrid`, `LoudnessAnalyzer`.
- Produces:
  - `@MainActor final class TrackInspectorViewModel: ObservableObject`: loads track, analysis, segments, peaks; `saveMetadata(title:artist:genre:)`, `setManualBPM(_:)`, `addSegment(name:tag:range:)`, `renameSegment`, `recolorSegment`, `deleteSegment`, `reload()`; emits `onTracksChanged` and `onSegmentsChanged(trackID:segments:)` for shared refresh.
  - `TrackInspectorView`: metadata fields, BPM readout/confidence/manual correction, analysis values, waveform with Segment bands and selection popover, segment list/context submenu actions.

- [ ] **Step 1: Write failing tests**

Tests: `testMetadataEditPersistsAndDoesNotTouchSourceFile`, `testManualBPMCorrectionPersistsAcrossReload`, `testSegmentAddNormalizesSplitsOverlapAndPersists`, `testSegmentRenameRecolorDeleteUpdatesSharedTrack`, `testInspectorShowsSharedSegmentHintWhenOpenedFromPlaylist`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter TrackInspectorViewModelTests`
Expected: build failure.

- [ ] **Step 3: Implement inspector VM and view**

Reuse `ManualBPMEditStore`/`BeatGrid` update path against new repository; all Segment writes go through `LibraryRepository.saveSegments`. Context `Edit Segments…` opens inspector focused on waveform segment mode.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter TrackInspectorViewModelTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Library/TrackInspector* FitnessPlaylistApp/Features/Library/LibraryView.swift FitnessPlaylistApp/App/AppShell.swift FitnessPlaylistAppTests/TrackInspectorViewModelTests.swift
git commit -m "feat: track inspector with shared segments and BPM correction"
```

---

### Task 8: Playlist catalog and adding tracks

**Files:**
- Create: `Features/Playlists/PlaylistCatalogView.swift`, `PlaylistCatalogViewModel.swift`, `PlaylistCardView.swift`
- Modify: `Features/Start/StartPageView.swift` (Playlists tab), `LibraryView` callbacks/wiring
- Test: `PlaylistCatalogViewModelTests.swift`

**Interfaces:**
- Consumes: `PlaylistRepository.loadAllSnapshots`, `PlaylistTiming`, `LibraryRepository`, `PlaybackProgramBuilder`/timing to compute card durations.
- Produces:
  - `struct PlaylistCatalogCard: Identifiable, Equatable { let playlist: Playlist; let coverTrackIDs: [UUID]; let duration: Double; let entryCount: Int; let hasUnavailable: Bool }`
  - `@MainActor final class PlaylistCatalogViewModel: ObservableObject`: `cards`, `createPlaylist() -> UUID` (new empty saved, opens Edit), `rename`, `duplicate`, `delete` (confirm), `setAutoNormalize`, `addTracks(trackIDs:to:)` (appends main in order), `handleDrop(tracks:playlistID:)`; callbacks `onOpenPlaylist`.
  - `PlaylistCatalogView`: cover-card grid showing mosaic (first up to four Main tracks), title, wall-clock duration, track count, caution; context menu Open/Rename/Duplicate/Delete/Auto Normalize; accepts track drops.

- [ ] **Step 1: Write failing tests**

Tests: `testNewPlaylistEmptyOpensEditAndDefaultsAutoNormalizeOn`, `testCardDurationUsesEffectiveMainMinusCrossfadeAndExcludesWalk`, `testCardCautionWhenTombstone`, `testAddTracksAppendsMainInOrder`, `testRenameDuplicateDeletePersist`, `testDeletePlaylistDoesNotDeleteTracks`, `testCoverUsesFirstFourMainTracks`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter PlaylistCatalogViewModelTests`
Expected: build failure.

- [ ] **Step 3: Implement catalog model/views and wire StartPage Playlists tab**

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter PlaylistCatalogViewModelTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Playlists FitnessPlaylistApp/Features/Start/StartPageView.swift FitnessPlaylistAppTests/PlaylistCatalogViewModelTests.swift
git commit -m "feat: playlist catalog with covers, durations, and context actions"
```

---

### Task 9: Playlist Workspace state, preflight, auto-save, and session undo/redo

**Files:**
- Create: `Features/Playlist/PlaylistWorkspaceViewModel.swift`, `Core/Domain/PlaylistHistory.swift` (pure snapshot history)
- Test: `PlaylistWorkspaceViewModelTests.swift`

**Interfaces:**
- Consumes: `PlaylistRepository`, `LibraryRepository`, `PlaybackProgramBuilder`, `PlaylistTiming`, `AnnotationRules`, `SourceFolder`/Library track data.
- Produces:
  - `struct PlaylistPreflight: Equatable { let unavailableEntryIDs: [UUID]; let playableEntryCount: Int; var canContinueSkippingUnavailable: Bool; var blocksLive: Bool }`
  - `@MainActor final class PlaylistWorkspaceViewModel: ObservableObject`: `@Published private(set) var snapshot: PlaylistSnapshot`; `selectedEntryID`; `mode: WorkspaceMode` (`.edit`/`.live`); `canUndo`, `canRedo`; loads snapshot; commands `selectEntry`, `addTracks(_:)[role]`, `removeEntries(ids:)` (explicit remove incl. tombstone), `moveEntry(id:toRole:index:)`, `setPresentation(entryID:title:subtitle:brief:)`, `setJoin(entryID:join:)`, `setAutoNormalize(_:)`, `insertCue`/`updateCue`/`deleteCue`, `insertSegment`/`updateSegment`/`deleteSegment` (shared track), `insertHardCut`/`insertLevel`/`updateEdit`/`restoreEdit`/`deleteEdit`, `undo()`, `redo()`, `save()` (auto invoked after each command); computed `cues(for:)`, `edits(for:)`, `segments(for:)`, `effectiveDuration(for:)`, `mainDuration`, `cueLabels(for:)`, `preflight()`, `playbackProgram(skipUnavailable:)`, `catalogSummary`, `track(for:)`.
  - `PlaylistHistory<State>` push/undo/redo session stacks; after every mutation push previous snapshot, clear redo; exclude selection/mode from history.
  - Rule: no async draft coordinator or explicit Save; fields commit on change and persist; undo/redo writes via `saveSnapshot`; Segment edits initiated in workspace save track_set and are captured in history.

- [ ] **Step 1: Write failing tests**

Tests: `testLoadAndSelectEntry`, `testAutoSaveEveryMutationAndReloadRoundTrip`, `testUndoRedoRestoresEntriesCuesEditsJoinsPresentationAndSegments`, `testRedoClearedAfterNewEdit`, `testMoveEntryAcrossRolesReordersAndPreservesIdentity`, `testRemoveEntryDoesNotDeleteTrack`, `testAddTracksAppendsToMainDefaultJoin`, `testTombstoneRemainsWithCuesEditsUntilExplicitRemove`, `testPreflightBlocksAllUnavailableAndAllowsExplicitContinue`, `testCueTimestampLabelsShowInCutAndEffectiveShift`, `testEffectiveMainDurationExcludesWalkAndCrossfadeOverlap`, `testSegmentEditUpdatesAllPlaylistsUsingTrack`, `testSessionUndoDoesNotPersistAcrossNewViewModel`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter PlaylistWorkspaceViewModelTests`
Expected: build failure.

- [ ] **Step 3: Implement workspace state/history/preflight**

All operations mutate `snapshot` through `AnnotationRules`/`PlaylistTiming`, call `repository.saveSnapshot` synchronously on main (DB fast) and publish; history snapshots include `segmentsByTrack`. Preflight treats `track.status != .present` as unavailable; playable count counts present entries; `canContinueSkippingUnavailable = playableEntryCount > 0 && unavailableEntryIDs.isEmpty == false`; `blocksLive = playableEntryCount == 0`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter PlaylistWorkspaceViewModelTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift FitnessPlaylistApp/Core/Domain/PlaylistHistory.swift FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift
git commit -m "feat: playlist workspace state with auto-save and undo redo"
```

---

### Task 10: Workspace layout, left tracklist, joins, and cue/edit lists

**Files:**
- Create: `Features/Playlist/PlaylistWorkspaceView.swift`, `PlaylistTracklistView.swift`, `PlaylistTransportStrip.swift`, `AnnotationListView.swift`, `JoinEditorPopover.swift`
- Test: extend `PlaylistWorkspaceViewModelTests.swift` (view-model-facing join/presentation/list behavior)

**Interfaces:**
- Consumes: Task 9 VM, `TagChip`, `Join`, `PlaylistTiming.cueLabel`.
- Produces:
  - `PlaylistWorkspaceView`: demo layout: top `PlaylistTransportStrip`, left `PlaylistTracklistView`, main right header (title/subtext/brief) + `AnnotationListView` + waveform slot (Task 11). Toolbar/back/Edit-Live segmented control glyph-centric.
  - `PlaylistTracklistView`: sections Walk-in / Main / Walk-out; track rows with title, effective post-cut duration, tombstone caution, selection; drag reorder/role drop; join chip between consecutive rows; row context menu (Move to role, Remove from Playlist, Show in Finder, Locate, Track Info); add-tracks picker; auto normalize status line.
  - `AnnotationListView`: Cues and Edits rows; Cue row shows text, tag chip, Source primary + Effective secondary when shifted/in cut (exact `cueLabel.editText`), delete; Edit row shows cut source range/“In cut” and Restore/Delete, Level value/region; no Segment list.
  - `JoinEditorPopover`: Crossfade duration (default 1), Fade out / Fade in separate durations, Hard cut (0), Beat snap toggle; persists via VM.
  - `PlaylistTransportStrip`: Play/Pause glyph, waveform/scrubber slot, Previous/Next, class remaining, Edit/Live mode switch with tooltips.
- Tests: VM `testJoinPopoverModesPersistAndValidate`, `testPresentationFieldsDefaultTitleToTrackTitleAndPersist`, `testAnnotationRowsUseSourceAndEffectiveLabels`, `testTombstoneRowShowsCautionAndExcludesFromPlayback`, `testClassRemainingUsesMainEffectiveMinusCrossfade`, `testWalkInWalkoutClockSemantics`.

- [ ] **Step 1: Write failing tests** (VM additions in `PlaylistWorkspaceViewModelTests`)

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter PlaylistWorkspaceViewModelTests`
Expected: failures for new join/presentation/list helpers.

- [ ] **Step 3: Implement SwiftUI views and VM support**

Use glyph buttons (`Image(systemName:)` with `.help` and accessibility labels) for common actions; words for "In cut", "Unavailable", "Auto Normalize", "Back to Playlists". Use `TagChip` colors/text; ensure live/edit readable.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter PlaylistWorkspaceViewModelTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift FitnessPlaylistApp/Features/Playlist/AnnotationListView.swift FitnessPlaylistApp/Features/Playlist/JoinEditorPopover.swift FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift
git commit -m "feat: playlist workspace layout with tracklist joins and annotation lists"
```

---

### Task 11: Waveform annotation workflow in the Playlist Workspace

**Files:**
- Modify: `WaveformEditorViewModel.swift`, `PlaylistWorkspaceView.swift` (embed waveform + anchored popover)
- Test: `WaveformAnnotationWorkflowTests.swift`

**Interfaces:**
- Consumes: Task 5 waveform component, Task 9 workspace VM.
- Produces:
  - Workspace waveform binding: `segments` from track (shared), `cues`/`edits` from selected entry, playhead from preview/Live; drag range → `SelectionRequest` popover with Cue / Segment / Edit; Edit opens Cut vs Level; point cue via Add cue at playhead; existing item selection via list/waveform; Segment band selection opens shared segment editor (name/tag).
  - `PlaylistWorkspaceViewModel` methods used: `createCue(from:)`, `createSegment(from:name:tag:)`, `createHardCut(from:)`, `createLevel(from:gainDB:)`, `applySelection` validates overlaps/cut intersection; `canCreateEdit(range:)` rejects overlap with existing cuts; in-cut cues shown dimmed and listed as In cut; scrub/playhead helper snaps into/through cuts to nearest playable edge and never seeks into cut for preview.

- [ ] **Step 1: Write failing tests**

Tests: `testDragSelectionPopoverOffersCueSegmentEdit`, `testCreateRangeCueSplitsOverlaps`, `testCreatePointCueAtPlayhead`, `testCreateSegmentUpdatesTrackSharedSetAndHint`, `testCreateCutRejectsOverlapAndMarksZebraSpan`, `testCreateLevelRangeAndWholeTrack`, `testCueInsideCutIsPreservedDimmedAndMarkedInCut`, `testScrubIntoCutSnapsToPlayableEdge`, `testEditExistingCueCutLevelFromListOrWaveform`, `testDeleteCutRestoresHiddenCues`, `testWaveformAnnotationActionsDisabledUntilWaveformAvailable`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter WaveformAnnotationWorkflowTests`
Expected: build/test failure.

- [ ] **Step 3: Implement workspace waveform integration and popover**

Use selection range in Source seconds; anchored popover positioned from `WaveformEditorView` selection rect; commit text/tag/name immediately on confirm; Level popover includes −12…+12 slider/numeric (0.5 step) + range vs whole track choice; Segment popover includes name + required tag and shared-scope warning.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter WaveformAnnotationWorkflowTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Features/Playlist/WaveformEditorViewModel.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift FitnessPlaylistAppTests/WaveformAnnotationWorkflowTests.swift
git commit -m "feat: waveform-driven cue segment and edit workflow"
```

---

### Task 12: Edit preview playback controller

**Files:**
- Create: `Features/Playlist/EditPreviewController.swift`
- Modify: `PlaylistTransportStrip.swift`, `PlaylistWorkspaceViewModel.swift` (selection/play integration)
- Test: `EditPreviewControllerTests.swift`

**Interfaces:**
- Consumes: `PlaybackProgramBuilder.build` single-entry program; `PlaybackControlling`/`PlaybackEngine`; `PlaylistTiming`.
- Produces:
  - `@MainActor final class EditPreviewController: ObservableObject`: `@Published private(set) var isPlaying`, `effectivePosition`, `sourcePosition`, `duration`; `load(entry: ProgramEntry, atEffectiveTime:)`, `togglePlay()`, `pause()`, `seek(effectiveTime:)`, `tickPosition()`; Play starts from current playhead, stops at selected-entry end (never advances to next entry); Seek/scrub uses `TimeMapping` and snaps out of cuts; gains include Auto Normalize + Level; when selection changes, reload selected entry at 0:00 paused.
  - `PlaylistTransportStrip` binds Play/Pause, scrub position, class remaining (entry effective/main wall clock); Previous/Next selects adjacent entry without playing.

- [ ] **Step 1: Write failing tests**

Tests with fake `PlaybackControlling` and/or engine test: `testPlayPreviewsSelectedEntryFromPlayheadAndStopsAtEnd`, `testDoesNotAutoAdvanceToNextEntry`, `testSeekEffectiveMapsToSourceAndSnapsOutOfCut`, `testSelectedEntryChangeLoadsPausedAtZero`, `testPreviewProgramUsesAutoNormalizeAndLevelGains`, `testPositionAdvancesThroughCutChunksWithoutPlayingCutFrames`, `testPreviousNextSelectionDoesNotStartPlayback`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter EditPreviewControllerTests`
Expected: build failure.

- [ ] **Step 3: Implement Edit preview adapter**

Load only selected entry's chunks (`ProgramEntry` built with single entry, no join); map engine `currentItemIndex`/`currentPositionSeconds` through chunk ranges to effective/source positions; on natural end pause/reset to end; never call play automatically.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter EditPreviewControllerTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Playlist/EditPreviewController.swift FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift FitnessPlaylistAppTests/EditPreviewControllerTests.swift
git commit -m "feat: edit preview playback with cut-aware scrubbing"
```

---

### Task 13: Live traversal and transport core

**Files:**
- Create (fresh replacements for legacy files removed in Task 1): `Core/Domain/LiveTraversal.swift`, `Features/Live/LiveTransport.swift`; modify `Core/Storage/PlaybackJournal.swift`, `Core/Audio/RecoveryController.swift` as needed
- Test: `LiveTraversalTests.swift`, `LiveTests.swift`, extend `RecoveryTests.swift`

**Interfaces:**
- Consumes: Task 3 `PlaybackProgram`/`ProgramEntry`/`ProgramCue`; `PlaybackEngine`; existing output/sleep/wireless/volume helpers (`LiveOutputProviding`, etc.); `PlaylistPreflight`.
- Produces:
  - `struct LiveTraversal`: builds from `PlaybackProgram` (with tombstones optionally skipped), maps chunk/current effective time to entry, active cue (effective ranges; in-cut cues excluded; point active until next cue starts), next cue, next song, class remaining (Main effective minus Join overlap; Walk-in shows upcoming Main; Walk-out shows walk-out/zero Main); `entries` include title/subtitle/brief/cues/segments/tombstones-for-left-list.
  - `@MainActor final class LiveViewModel: ObservableObject`: same safety API contract (`beginLive`, `presentRestoredHold`, `deactivate`, `togglePlayPause`, `resume`, `next`, `restartCurrent`, `duckHeld`, `setVolume`, `noteManualScroll`, `beginUnlockHold`/`continueUnlockHold`/`cancelUnlockHold`, `can*`, `heldReason`, `isComplete`, `output`, `isWireless`); plus `@Published currentProgramEntryID`, `currentSourceSeconds`, `classRemaining`, `activeCueID`, `nextCue`, `autoFollowActive`, `cautionUnavailableCount`, `currentPosition`. First `beginLive()` paused at sequence start; preserves position across Edit↔Live; no autoplay; journal stores logical entry ID + effective position + chunk/source mapping; relaunch restores paused with banner; held output change pauses/holds.
  - `LiveProgramInfo` replaces old info built from traversal.

- [ ] **Step 1: Write failing tests**

Tests:
- `LiveTraversalTests`: `testMapsChunkIndexToLogicalEntryAndEffectiveCue`; `testActivePointCueStaysUntilNextCue`; `testRangeCueClippedByCutAndInCutCueExcluded`; `testNextCueAndNextSongUsingEffectiveTime`; `testWalkInClockShowsUpcomingMainAndWalkOutShowsZero`; `testMainClassRemainingExcludesWalkAndCrossfadeOverlap`; `testTombstoneSkippedWhenContinuingAndRemainsInLeftList`.
- `LiveTests`: `testNoAutoplayOnBeginLive`, `testFirstGoLivePausedAtFirstSequenceEntry`, `testPreservesPositionAcrossEditLiveToggle`, `testNextAndRestartJumpToLogicalEntryFirstChunk`, `testFollowPausesForEightSecondsAfterManualScroll`, `testUnlockHoldDurationAndHeldRestartNext`, `testOutputChangeHoldsAndResumeExplicit`, `testCompleteAtProgramEnd`.
- `RecoveryTests`: `testJournalRestoresLogicalEntryEffectivePositionPaused`, `testRelaunchNeverAutoPlays`, `testJournalAfterCutShiftMapsToSourceCorrectly`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter 'LiveTraversalTests|LiveTests|RecoveryTests'`
Expected: tests fail/build breaks due rewritten API.

- [ ] **Step 3: Implement Live core**

Adapt existing safety state machine to program entries/chunks; keep 8 s follow constant, hold durations, no autoplay; wire `PlaybackProgramBuilder` with `skipUnavailable` only after explicit preflight continue; integrate journal/recovery. Do not alter `PlaybackEngineTests` semantics; make minimal engine changes only if required and cover them.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter 'LiveTraversalTests|LiveTests|RecoveryTests'`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Core/Domain/LiveTraversal.swift FitnessPlaylistApp/Features/Live/LiveTransport.swift FitnessPlaylistApp/Core/Storage/PlaybackJournal.swift FitnessPlaylistApp/Core/Audio/RecoveryController.swift FitnessPlaylistAppTests
git commit -m "feat: live traversal for effective-time playlist programs"
```

---

### Task 14: Live UI rewrite — demo layout, glyph-centric kiosk, preflight

**Files:**
- Rewrite: `Features/Live/LiveView.swift`
- Modify: `PlaylistWorkspaceView.swift` (Edit↔Live mode switch/preflight sheet), `PlaylistTransportStrip.swift`
- Test: view-model preflight/clock tests added to `PlaylistWorkspaceViewModelTests`/`LiveTests`; manual checklist entries

**Interfaces:**
- Consumes: `LiveViewModel`, `PlaybackProgram`, `WaveformEditorView` (read-only + zebra), `TagChip`, preflight from Task 9.
- Produces:
  - `LiveView`: same layout as demo — top strip (glyphs/tooltips, class left, output badge/wireless warning), full-source waveform with zebra cuts/segments/cues, left tracklist with current highlight and tombstone caution rows, main scrolling cue sheet with current entry expanded hero (active cue text + remaining), next cue/song, all entries dimmed; auto-follow with `UserScrollMonitor` and 8 s pause; persistent caution banner when tombstones skipped; preflight dialog listing unavailable entries with Back to Edit / Continue Without Unavailable Tracks; dark high-legibility fonts/targets; hold-to-edit glyph.
  - Edit/Live mode switch preserves selection/position; entering Live runs preflight; hold-to-edit returns Edit at preserved state.

- [ ] **Step 1: Add failing VM/preflight tests if not already covered**

Ensure tests cover: `testWorkspacePreflightDialogAllUnavailableBlocks`, `testContinueWithoutUnavailableBuildsProgramSkippingTombstones`, `testLiveViewStateShowsCautionForSkippedTombstones`, `testEditLiveRoundTripPreservesPosition`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter 'PlaylistWorkspaceViewModelTests|LiveTests'`
Expected: failures for new preflight/state fields.

- [ ] **Step 3: Implement LiveView and mode switching**

Keep all controls glyph-centric with tooltips/accessibility labels; use words for "Unavailable", caution banner, hold-to-edit; no color-only state. Replace old Live screen layout entirely.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter 'PlaylistWorkspaceViewModelTests|LiveTests'`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
xcodegen generate
git add FitnessPlaylistApp/Features/Live/LiveView.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift FitnessPlaylistAppTests
git commit -m "feat: glyph-centric live UI with demo layout and tombstone preflight"
```

---

### Task 15: AppShell integration, catalog navigation, export, cleanup, and full verification

**Files:**
- Modify: `App/AppShell.swift`, `App/FitnessPlaylistApp.swift`, `Core/Backup/ExportBundle.swift`, `Features/Playlists/PlaylistCatalogViewModel.swift` (open callback), `README.md`, `docs/acceptance-checklist.md`
- Delete: any remaining superseded files/tests not removed in Task 1
- Test: extend `ExportTests.swift`; add `AppShellIntegrationTests.swift`; update existing core tests to new schema where needed

**Interfaces:**
- Consumes: all tasks.
- Produces:
  - `AppShell` owns store, `LibraryRepository`, `PlaylistRepository`, importer, source folder coordinator, analysis queue+monitor, library VM, catalog VM, current workspace VM/Edit preview, live VM, engine/recovery/journal, updater/diagnostics/export. Navigation: Start Page tabs → open playlist → workspace Edit/Live mode switch → Back to Playlists; import menu items still work and are disabled during Live; drag/drop routing to Library.
  - Export manifest: schema v5 inventory (`trackSegmentCount`, `playlistCueCount`, `playlistEditCount`, `join` data / `sourceFolderCount` etc.), bundle round-trip preserves playlists, entries, roles, cues, edits, segments, joins, auto normalize; update tests accordingly.
  - Delete legacy Build/Live files/tests completely; adjust `README` feature/test wording; update `docs/acceptance-checklist.md` with manual checks (cuts zebra, cue timestamps, joins, auto normalize, tombstones, Live safety, waveform scrub, source folders, analysis popover, drag import).
  - `xcodegen generate`; full `swift test` and `xcodebuild test ...` green.

- [ ] **Step 1: Write failing integration/export tests**

Tests: `testAppShellStartsOnLibraryTab`, `testOpenPlaylistDefaultsEditAndBackReturnsToCatalog`, `testImportMenuDisabledWhileLiveActive`, `testCatalogCreateThenOpenEdit`, `testExportBundleRoundTripsNewWorkspaceTables`, `testExportManifestSchemaVersion5CountsNewEntities`, `testTombstoneSurvivesExportImport`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter 'AppShellIntegrationTests|ExportTests'`
Expected: build/test failure.

- [ ] **Step 3: Implement wiring, export manifest, cleanup, docs**

Wire everything; keep recovery/updater/diagnostics; ensure all obsolete files removed so xcodegen project has no dead entries; update docs honestly without claiming manual visual verification.

- [ ] **Step 4: Run full verification**

Run:
```bash
xcodegen generate
swift test
xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'
```
Expected: all suites pass; report counts.

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "feat: integrate library, playlist workspace, and live redesign"
```
