# Playback, Editing, Library and Download Fixes — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix the 14 playback, editing, library, appearance, volume and download issues documented in `docs/superpowers/specs/2026-12-25-playback-editing-library-download-fixes-design.md`.

**Architecture:** Keep existing MVVM/AppKit boundaries. UI gestures delegate to view-model methods so behavior is unit-testable. Edit preview becomes program-aware while retaining one active workspace entry. Download and Source Folder scanning enforce identity-based deduplication/serialization.

**Tech Stack:** Swift 5, SwiftUI, AppKit, Combine, GRDB, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-25-playback-editing-library-download-fixes-design.md`

## Global Constraints

- No new third-party dependencies; schema remains v6.
- No autoplay except explicit Play.
- Preserve Hard Cut mapping, class clock, shared Segments, Undo/Redo, Live hold unlock.
- Run `xcodegen generate`, `swift test`, `xcodebuild build`.

## Review Focus

- Scrub feedback loops between Live engine position, editor playhead and callback.
- Auto-following Edit preview into the next Entry must not reload the engine.
- Annotation drag invalid overlap must not leave persisted/selection state divergent.
- Duplicate download callbacks and concurrent scans must not import/analyze twice.
- Dragging selected Library rows must preserve multi-selection payload.

---

### Task 1: Live waveform scrub forwarding

**Files:**
- Modify: `FitnessPlaylistApp/Features/Live/LiveView.swift`
- Test: `FitnessPlaylistAppTests/LiveTests.swift`

**Interfaces:**
- Produces: `LiveWaveformModel.onPlayheadScrubbed: ((Double) -> Void)?`, internal sync guard.

- [ ] Add Combine subscription in `LiveWaveformModel` to `editor.$playheadSourceSeconds`; suppress forwarding while `update(entry:sourceSeconds:)` applies engine position.
- [ ] In `LiveView`, set callback to call `viewModel.scrub(toSourceTime:)` only when unlocked and value differs; remove nested `.onChange`.
- [ ] Test: user editor change while unlocked invokes scrub; model sync does not.

### Task 2: Explicit Play selects first and Edit preview plays full program with joins

**Files:**
- Modify: `FitnessPlaylistApp/Features/Playlist/EditPreviewController.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift`
- Test: `FitnessPlaylistAppTests/EditPreviewControllerTests.swift`, `PlaylistWorkspaceViewModelTests.swift`

**Interfaces:**
- Produces: `PlaylistWorkspaceViewModel.toggleEditPreviewPlayback()`, `EditPreviewController.currentEntryID`, full-program `load(program:entryID:atEffectiveTime:)`.
- Consumes: `PlaybackProgramBuilder.build` output with transitions intact.

- [ ] Stop stripping fades/transitionOut and stop slicing to one entry; load full program items starting at selected entry's first chunk.
- [ ] Map engine chunk index/local position back to the owning `ProgramEntry`, its effective/source positions, and `currentEntryID`; finish only at the final program item end.
- [ ] VM follows `currentEntryID` while playing by updating `selectedEntryID` + waveform data without calling `loadPreviewForSelection`.
- [ ] Implement `toggleEditPreviewPlayback()`: if no selected entry, select canonical first entry then toggle play; wire all Play buttons/hotkey.
- [ ] Update tests that assumed no auto-advance; add transition/follow/no-selection tests.

### Task 3: Track Library drag/drop and selection

**Files:**
- Modify: `FitnessPlaylistApp/Features/Library/LibraryView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlists/PlaylistCardView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift`
- Test: `FitnessPlaylistAppTests/LibraryCurationViewModelTests.swift`

**Interfaces:**
- `LibraryTrackDragPayload.itemProvider` registers custom + plain-text data; `loadTrackIDs` accepts either; drop targets use `.plainText`.

- [ ] Move `.onDrag` off the whole title cell onto a dedicated drag handle; keep title area selectable by Table.
- [ ] Change folder/Unfiled/playlist drop handlers to plain-text providers decoding JSON; keep custom registration for `Transferable`.
- [ ] Add payload/provider round-trip or drop decode coverage and assignTracks tests as practical.

### Task 4: Track Inspector preview playback

**Files:**
- Modify: `FitnessPlaylistApp/Features/Library/TrackInspectorViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Library/TrackInspectorView.swift`
- Modify: `FitnessPlaylistApp/App/AppShell.swift`
- Test: `FitnessPlaylistAppTests/TrackInspectorViewModelTests.swift`

**Interfaces:**
- `TrackInspectorViewModel.isPlaying`, `togglePreviewPlayback()`, `tickPreview()`, `stopPreview()`, injectable `playbackEngine: PlaybackControlling?`.
- AppShell passes `previewEngine` and pauses workspace preview when opening Inspector.

- [ ] On reload load a full-source single-item program into injected engine paused.
- [ ] Add play/pause button over waveform; ticker updates waveform playhead from engine; user waveform seek moves engine; stop at end; Play at end restarts.
- [ ] Stop on inspector close and view disappear. Add fake-engine tests.

### Task 5: Comments column

**Files:**
- Modify: `FitnessPlaylistApp/Features/Library/LibraryView.swift`

- [ ] Add Comments TableColumn rendering comment or `—`, single line; keep existing widths usable.

### Task 6: Dark default and visible appearance value

**Files:**
- Modify: `FitnessPlaylistApp/App/AppAppearance.swift`
- Modify: `FitnessPlaylistApp/App/FitnessPlaylistApp.swift`
- Modify: `FitnessPlaylistApp/Features/Start/StartPageView.swift`
- Test: `FitnessPlaylistAppTests/AppAppearanceTests.swift`

**Interfaces:**
- `AppAppearance.default = .dark`, `AppAppearance.resolved(rawValue:) -> AppAppearance`.

- [ ] Default storage initializers to dark and resolve invalid stored values to dark.
- [ ] Show current appearance label beside Start Page picker; bind picker to resolved raw values.
- [ ] Add default/resolution tests.

### Task 7: Playback volume sliders

**Files:**
- Modify: `FitnessPlaylistApp/Features/Live/LiveTransport.swift`
- Modify: `FitnessPlaylistApp/Features/Live/LiveView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/EditPreviewController.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift`
- Test: `FitnessPlaylistAppTests/LiveTests.swift`, `EditPreviewControllerTests.swift`

**Interfaces:**
- `EditPreviewController.volumeDB`, `setVolume(_:)`; `PlaylistWorkspaceViewModel.setPreviewVolume`.

- [ ] Add Live speaker/slider/readout in top band using existing `volumeDB`/`setVolume`.
- [ ] Add preview engine volume control and Edit top-band slider with dB readout.
- [ ] Test clamping and forwarding through `VolumeControlling`.

### Task 8: Waveform annotation drag and edge manipulation

**Files:**
- Modify: `FitnessPlaylistApp/Features/Playlist/WaveformEditorViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/WaveformEditorView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/SharedWaveformPanel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Library/TrackInspectorViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Library/TrackInspectorView.swift`
- Test: `FitnessPlaylistAppTests/WaveformEditorViewModelTests.swift`, `PlaylistWorkspaceViewModelTests.swift`, `TrackInspectorViewModelTests.swift`

**Interfaces:**
- `WaveformEditorViewModel.beginSelectionManipulation(atNormalizedX:edgeToleranceNormalizedX:) -> Bool`, `updateSelectionManipulation(toNormalizedX:)`, `endSelectionManipulation() -> TimeRange?`, `isManipulatingSelection`.
- `PlaylistWorkspaceViewModel.commitWaveformSelectionManipulation(_:) -> Bool`.
- `TrackInspectorViewModel.commitSegmentManipulation(_:) -> Bool`.

- [ ] Detect interior move and edge resize (point cue horizontal move); preview selection only, do not move playhead.
- [ ] On mouse-up callback commit via selected annotation type and re-select to refresh popover; invalid edits restore and surface errors.
- [ ] Wire callbacks only where annotations are editable; select point Cues with zero-duration selection.
- [ ] Add VM tests for move/resize/clamping/commit and invalid overlap.

### Task 9: Add Tracks search

**Files:**
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Test: `FitnessPlaylistAppTests/PlaylistSearchTests.swift`

**Interfaces:**
- `PlaylistWorkspaceViewModel.addableTracks(matching query: String) -> [Track]`.

- [ ] Add search field in AddTracksPickerView, filter via VM method; preserve selections.
- [ ] Test title/artist/album/genre/comment search and canonical sort.

### Task 10: Live visual fixes

**Files:**
- Modify: `FitnessPlaylistApp/Features/Live/LiveView.swift`
- Modify: `FitnessPlaylistApp/Features/Live/LiveTransport.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift`
- Test: `FitnessPlaylistAppTests/LiveTests.swift`

- [ ] Reduce hero active Cue font to 28 pt and min height 52.
- [ ] Add `role` to `LiveCueSheetEntry`; render Walk-in/Main/Walk-out headers + separators in Tracklist and Cue Sheet, omitting empty roles.
- [ ] Pass `onBack` from PlaylistWorkspaceView into LiveView; add visible Back to Playlists button in Live top band.

### Task 11: Download and scan deduplication

**Files:**
- Modify: `FitnessPlaylistApp/Core/Downloads/DownloadQueue.swift`
- Modify: `FitnessPlaylistApp/Core/Ingest/SourceFolderCoordinator.swift`
- Test: `FitnessPlaylistAppTests/DownloadTests.swift`, `SourceFolderTests.swift`

**Interfaces:**
- Download queue dedupe key `(normalized URL absoluteString, destination standardized path)`; delivered file path set.
- SourceFolderCoordinator per-folder serialized scan chain.

- [ ] Filter duplicate/in-flight/completed enqueue requests; only process `.queued`; invoke `onFileDownloaded` once per output path.
- [ ] Serialize folder scans and make `scanNow` await prior chain; keep Live pause behavior.
- [ ] Add tests for duplicate enqueue, single callback, concurrent scan no duplicate imports.
- [ ] Run full `xcodegen generate`, `swift test`, `xcodebuild build`.
