# Live/Library Follow-up Fixes — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement the five follow-up changes in `docs/superpowers/specs/2026-12-25-live-library-source-folder-followups-design.md`.

**Architecture:** Keep changes inside existing Live, Waveform, Library, and Source Folder services; UI gestures delegate to testable view models.

**Spec:** `docs/superpowers/specs/2026-12-25-live-library-source-folder-followups-design.md`

## Task 1: Live back header and cue focus fallback

**Files:** `Features/Live/LiveView.swift`, `Features/Live/LiveTransport.swift`, `Tests/LiveTests.swift`

- [ ] Move `Back to Playlists` out of transport column into small top-left header row; keep Play buttons below.
- [ ] Compute focused cue = active cue, else latest cue with startEffectiveSeconds <= effective; hero text empty if no cue; hide hero row when empty; tag follows focused cue.
- [ ] Add LiveTests for active, past cue, before first cue, no cues/no title fallback.

## Task 2: Waveform cursor modes

**Files:** `Features/Playlist/WaveformEditorViewModel.swift`, `Features/Playlist/WaveformEditorView.swift`, `Tests/WaveformEditorViewModelTests.swift`

- [ ] Expose `SelectionManipulationMode` and `hoverSelectionManipulation(atNormalizedX:edgeToleranceNormalizedX:)`, plus `activeSelectionManipulationMode`.
- [ ] Add tracking area/mouseMoved/mouseEntered/mouseExited and drag cursor updates: openHand body, resizeLeftRight edge, closedHand moving, resizeLeftRight resizing, arrow away/unavailable.
- [ ] Test hover modes for point/body/edges/outside/read-only.

## Task 3: Reliable AppKit drag handle/selection

**Files:** `Features/Library/LibraryView.swift`, `Features/Library/LibraryViewModel.swift`, `Tests/LibraryCurationViewModelTests.swift`

- [ ] Add `selectTrackForDrag(id:)` preserving multi-selection if already selected.
- [ ] Add `NSViewRepresentable`/NSView drag grip using NSDraggingSession + NSPasteboardItem with custom and public.utf8-plain-text payload; mouse-down selects row; threshold starts drag snapshots IDs at start.
- [ ] Replace SwiftUI Image `.onDrag` with handle; test selection method and payload roundtrip.

## Task 4: Source Folder removal tombstones Tracks

**Files:** `Core/Ingest/SourceFolderCoordinator.swift`, `Features/Library/LibraryViewModel.swift`, `Features/Library/SourceFoldersPopover.swift`, Tests `SourceFolderTests.swift`, `LibraryViewModelTests.swift`, `PlaylistSearchTests`/catalog tests as needed.

- [ ] Coordinator `removeFolder(id:trashHandler:)` finds tracks under folder excluding remaining nested source folders, trashes managed copies, marks deleted, removes config/caches.
- [ ] VM passes injected trash handler, refreshes, invokes `onPlaylistsChanged`.
- [ ] Source Folders popover minus asks confirmation with destructive message; confirm calls removal.
- [ ] Update tests: reference file untouched, managed copy trashed, status deleted, Playlist catalog unavailable + entry preserved, callback invoked; run full test/build.
