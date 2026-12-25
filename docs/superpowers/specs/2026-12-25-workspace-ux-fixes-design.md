# Playlist Workspace UX Fixes

Date: 2026-12-25
Status: Approved (shared understanding confirmed 2026-12-25)
Related: `CONTEXT.md`, `docs/superpowers/specs/2026-12-25-track-library-playlist-workspace-design.md`

## Intent

Fix the first-pass UX problems in the Playlists catalog and the Edit/Live playlist workspace: creation in place, broken proportions, a shared top waveform, resizable persisted panels, track reordering, Live row traversal, Edit hotkeys, and clipped/transparent waveform popovers.

## Goals

- New Playlist is created in place in the Playlists tab, with the name asked for immediately, and does not navigate to the workspace.
- Edit and Live share one top-band layout and one shared waveform component for the selected/current Track.
- Panels resize dynamically and remember their sizes across launches.
- Tracks can be reordered by drag in the Edit tracklist.
- Live can jump to any playable Track from the left tracklist using a deliberate hold gesture.
- Edit hotkeys traverse tracks and seek within a track.
- Waveform popovers never bleed through or clip their content.

## Non-goals

- No change to Live's lock model, preflight, hold-to-edit, Duck, auto-follow, output-device handling, or class-time math.
- No new waveform features, annotation types, or Edit semantics.
- No timeline scrubber strip above the waveform: the vertical playhead line on the waveform is the position indicator.
- No multi-selection or multi-drag in the Edit tracklist.
- No change to Track Library layout or Track Inspector.

## Anti-goals

- Layouts that stretch a control to fill available vertical space via an unbounded `GeometryReader`.
- Controls drawn on top of the waveform or waveform spanning behind the control column.
- Navigation or naming dialogs that interrupt creating a Playlist.
- Live actions that fire on a single accidental click.
- Hidden global hotkeys that steal keys while typing in a text field.

## Constraints

- Existing SwiftUI + AppKit macOS app, Swift 5 language mode, macOS 14 minimum.
- Existing Playback engine, presentation, undo/redo, auto-save, and Live safety contracts stay as they are.
- Tests: `swift test` or `xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'`.
- Local data is disposable; no schema migration needed.

## Approaches for resizable panels

**A — Custom SwiftUI chrome + UserDefaults (chosen).** Top-band height and sidebar width are stored values; thin drag handles sit on the top band's bottom edge and the sidebar's right edge. Shared waveform becomes one component used by Edit and Live. Small diff on existing views, exact defaults/minimums, shared persistence, testable.

**B — Native `NSSplitViewController` via `NSViewRepresentable` + `autosaveName`.** Native dividers, but heavy wrapper around SwiftUI content, harder shared top band across modes and dark/light styling, more brittle tests.

**C — SwiftUI `HSplitView` / `VSplitView`.** Native-ish dividers, no binding for persisted sizes, fragile restoration on launch. Rejected.

## Decided behavior

### Playlists catalog — create and rename in place

- **New Playlist** creates the Playlist in place and stays on the Playlists tab; `onOpenPlaylist` is not called.
- The new card appears **first / top-left** in the grid (catalog orders newest-first so this is stable across reloads).
- The card title becomes an inline focused text field with the generated default name (`New Playlist`, `New Playlist 2`, …) selected.
- Return or focus loss commits the trimmed name; an empty name restores the name the field opened with (generated default for a new Playlist, current name for Rename). Escape also restores the name the field opened with.
- Enter does not open the Playlist. The card opens only by click/Open.
- Rename uses the same inline title editor (context menu Rename focuses the field instead of showing an alert).
- Delete confirmation stays an alert. New Playlist button still appears in the toolbar and empty state.

### Shared workspace top band

Both modes use the same top band, default height **120 px**, resizable, persisted, shared across Edit and Live. The band contains:

- **Edit mode**
  - Header row inside the band: `Back to Playlists` + Playlist title on the left; `Edit | Live` mode switch on the right, justified between.
  - Main row: playlist controls in their own left column (Undo, Redo, Previous Track, Play/Pause, Next Track); the shared waveform in a self-contained center box; waveform actions right of the waveform (`Add cue at playhead`; `Clear selection` when a selection exists).
  - No scrubber bar above the waveform. The vertical playhead line on the waveform is the only position indicator; clicking/dragging the waveform moves it.
  - Short independent row below: class remaining and output device badge.
- **Live mode**
  - No header row: Live has no Back control and no Edit | Live switch (it exits only through Hold to edit), so the Lock contract is unchanged.
  - Main row: playlist controls in their own left column (Play/Pause, Duck, held Restart, held Next); shared waveform in a self-contained center box; compact `Hold to edit` control right of the waveform (intrinsic height, not stretched).
  - Short independent row below: class remaining and output device badge.
- **Banners** (Edit error banner, Live caution/status banners) stay fixed outside the resizable top band, below it, pushing the content beneath. The persisted top-band height measures only the band itself (header where present, controls/waveform row, meta row).
- Controls never overlay the waveform; the waveform stays inside its own bounded box.
- **Shared waveform**: one component used by both modes, showing the selected entry in Edit and the current entry in Live. Edit is interactive/editable (Cues, Segments, Edits; click/drag moves the playhead). Live is completely inert — read-only and no click/drag seeking. In Edit with no selection the box shows a `Select a Track` placeholder.
- The Edit main area drops its own waveform panel; it keeps the selected entry's presentation fields and Cues/Edits list.

### Resizable panels

Two handles only:

- **Top band bottom edge** resizes the top-band height (shared Edit/Live). Default 120 px, range 104–280 px.
- **Sidebar right edge** resizes the left tracklist width (shared Edit/Live). Default 300 px, range 200–520 px.

Persisted in UserDefaults; out-of-range persisted values are clamped on load. Handles show resize cursors and support accessibility adjustment. Everything else stays fixed.

### Live track traversal

- Press and hold a playable Track row in the left Live tracklist (~0.6 s with visible progress) to jump to that entry's start (first program chunk).
- Allowed while playing and while paused (pre-start paused, user-paused, interruption-held, and relaunch-restored hold).
- Preserves state: playing continues playing from the entry start; paused stays paused at the entry start and resumes from there.
- Inert at class complete. Plain click on a row does nothing. Unavailable/tombstone rows are inert.
- Existing held Restart and held Next glyphs remain.

### Edit hotkeys

Only in Edit mode; ignored while focus is in any text field/editor or modal/popover text input.

- `↑` / `↓`: previous / next Playlist Entry (existing selection behavior; preview loads at start).
- `←` / `→`: seek within the selected entry by ±5 s Source Time; repeats while held; snaps past Hard Cut spans using the existing playable-edge rule; clamps to the track bounds; preview continues playing if it was playing.
- `Space`: toggle Edit preview play/pause.
- No selection: `↑`/`↓` select as existing behavior; `←`/`→` no-op.

### Tracklist drag reorder

- Whole-row drag in the Edit tracklist; the row is the drag source (not an overlaid `Button` that swallows the gesture).
- Visible insertion line between rows before/after the drop position.
- Works within a role and across Walk-in / Main / Walk-out; dropping into an empty section appends to that role.
- Plain click still selects; join chips remain independent controls.
- Reorder uses the existing session undo/redo and auto-save.

### Waveform popovers

- Convert the inline waveform popover card (selection menu, Edit choice, Cue, Segment, Level, Hard Cut forms) to a native macOS `.popover` anchored to the selection midpoint or playhead.
- Opaque system chrome; outside-click/Escape dismissal; floats above the workspace so it can escape the short top band.
- Hint text wraps; no fixed height clips content.
- Audit other popovers (`JoinEditorPopover`, `AddTracksPickerView`, source folder/analysis popovers) for fixed-height/clipping issues and make content wrap and size properly.

## Fixes for root causes found

- Remove the unbounded `GeometryReader` height in the Edit transport scrubber (scrubber removed) and in `LiveUnlockButton` (fixed intrinsic height; progress fill sized within a fixed frame).
- Any waveform/GeometryReader sizing is bounded to its container.
- `.draggable` moves off the row `Button`; drag source and drop logic live on the row container with insertion-index math.

## Verification and follow-up

- Add/update unit tests for: catalog create-in-place (no `onOpenPlaylist`, new card first, inline rename commit/cancel), persisted layout defaults/clamping, Live hold-to-jump behavior while playing and paused (including tombstone inertness), Edit seek ±5 s with Hard Cut snapping and selection, drag/move index math.
- Run `swift test` (or the xcodebuild test command) and build the app.
- After implementation, spawn a separate Paseo agent to run a UX sweep. If the actual app can be launched locally, use it for visual confirmation/screenshots.

## Left to the builder

- Exact SwiftUI structure for the shared top-band component, drag handles, and key monitor.
- Exact popover anchoring implementation (`.popover` attachment vs `NSPopover`).
- Internal state/API shape for Live jump-to-entry.
- Visual details (spacing, handle styling, insertion line style) within the existing design language.
