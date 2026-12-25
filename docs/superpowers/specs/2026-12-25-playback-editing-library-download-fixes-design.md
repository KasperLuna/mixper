# Playback, Editing, Library and Download Fixes — Design

## Problem statement

A usability and reliability pass produced 14 issues spanning Live playback,
Edit Mode preview, Track Library interaction, Track Inspector playback,
waveform annotation manipulation, appearance/volume controls, and audio
downloads. This document records the diagnosis and required behavior before
implementation.

## 1. Live waveform scrub does not seek playback

**Observed:** Unlocking and clicking/dragging the Live waveform updates the
visual playhead but does not reliably move audio playback like Edit Mode.

**Cause:** `LiveView` observes `waveform.editor.playheadSourceSeconds` with
SwiftUI `.onChange`. `editor` is a nested `ObservableObject` owned by
`LiveWaveformModel`; changes to it do not invalidate `LiveView`, so the
`.onChange` handler does not run when the user scrubs. Edit Mode works because
`PlaylistWorkspaceViewModel` subscribes directly to
`waveformEditor.$playheadSourceSeconds` with Combine.

**Required:** `LiveWaveformModel` owns a Combine subscription to
`editor.$playheadSourceSeconds` and forwards user-originated changes through an
`onPlayheadScrubbed` callback. Internal syncs from Live playback position into
the editor are marked and never forwarded. Live seeks the current Entry through
the existing Hard-Cut-aware `LiveViewModel.scrub(toSourceTime:)` path while
playing or held-paused.

## 2. Play with no selected track

**Observed:** Pressing Play in a Playlist with no selected entry does nothing.

**Required:** All Edit Mode Play entry points (top-band button, Space hotkey)
call `PlaylistWorkspaceViewModel.toggleEditPreviewPlayback()`. When no entry is
selected it selects the first entry in canonical order (Walk-in, Main,
Walk-out) and starts preview playback. With a selected entry it toggles preview
as before. Selection changes caused by this path still never autoplay unless
Play was explicitly pressed.

## 3. Edit Mode must play actual transitions

**Observed:** Edit preview strips fades and transitions and builds a
single-entry program, so Joins (Crossfade, Fade out/in, Hard Cut) are not heard.

**Required:** Edit preview loads the full playlist `PlaybackProgram` with all
resolved items, levels, fades, and joins intact, starting at the selected
Entry. Playback continues into following entries so outgoing transitions are
actually audible. As playback crosses into the next Entry, the workspace follows
the audible Entry (updates selection, waveform, Cues/Edits display) without
reloading/restarting the engine. Selecting an Entry manually still pauses and
loads that Entry paused at its start. Natural end of the final program item
stops and keeps preview in a completed/paused state; restarting play from there
seeks to 0.

## 4. Track Library selection and drag-to-folder

**Observed:** Track selection is unreliable and dragging a Track to a Library
Folder/Unfiled row does not assign it.

**Cause candidates:** The custom `UTType(exportedAs:)` drag type is not declared
in the app's Info.plist, and attaching `.onDrag` to the whole Title cell
intercepts clicks that should select the Table row.

**Required:**
- Keep Table row selection on the normal cell surface. Move drag initiation to
  an explicit small drag handle in the Title cell; dragging the handle of a
  selected row carries all selected visible rows, otherwise just that row.
- Publish the JSON payload under both the existing custom type (for existing
  `Transferable` drop destinations) and `public.utf8-plain-text`.
- Folder, Unfiled, Playlist card and Playlist tracklist drop targets accept
  plain-text providers and decode the same JSON payload without requiring the
  custom type to be registered with the system.
- Invalid/non-payload text drops are ignored.

## 5. Track Inspector playback

**Required:** Track Inspector gains a play/pause button over its waveform and a
playhead driven by real audio for the full source Track (no Cues/Edits). The
Inspector uses the injected preview engine so it cannot overlap Playlist
playback. Opening Inspector pauses workspace preview. Clicking/dragging the
waveform seeks the Inspector engine and updates the playhead; playback state is
preserved by a seek. Playback stops at source end; Play at end restarts at 0.
Closing Inspector or the view disappearing pauses playback. Waveform range
selection and Segment annotation remain available while paused and while
playing.

## 6. Track Library Comments column

**Required:** Add a Comments Table column showing the Track comment (single
line, truncated) or `—` when empty, between Genre/Plays or after Plays, without
breaking existing sort comparators.

## 7. Appearance default and selector visibility

**Observed:** Appearance starts at System and the Start Page selector does not
visibly display the current choice.

**Required:**
- Fresh installs default to Dark (`AppAppearance.dark.rawValue`), including
  both `@AppStorage` initializers and the app menu binding when no stored value
  exists.
- Resolve invalid stored raw values to Dark.
- Display the current appearance label explicitly in the Start Page (e.g.
  `Appearance: Dark`) beside the Picker, while keeping the menu Picker
  checkmark bound to the same stored raw value.

## 8. Playback volume slider

**Required:** Add a master playback volume slider (`-40 dB ... 0 dB`, 1 dB
steps) with speaker glyph and numeric readout:
- Live top band: bound to `LiveViewModel.volumeDB`/`setVolume`; enabled when
  `canChangeVolume`.
- Edit top band: controller gets `volumeDB`/`setVolume`; applies through
  `VolumeControlling`; enabled when preview has a loaded entry.
Both sliders use the same dB convention (0 = unity, attenuation only).

## 9. Waveform dragging and edge manipulation for selected annotations

**Observed:** Selected Segments, range Cues, Hard Cuts and range Levels cannot be
dragged or edge-resized on the waveform.

**Required (Premiere-like):**
- When an annotation is selected and its range is drawn, pointer interaction on
  its interior moves the whole range; pointer interaction within 8 points of its
  start/end edge resizes that edge. Point Cues move horizontally.
- Drag preview updates the on-waveform selection highlight continuously; the
  playhead and audio do not move.
- Mouse-up commits the new range through the owning view model:
  - Cue: updates start/end while preserving point vs range.
  - Segment: updates shared Track Segment range.
  - Hard Cut: updates cut range using existing non-overlap validation.
  - Level (range): updates Level range; whole-entry Levels have no range edge.
- Invalid placement (outside Track or overlapping Hard Cuts) is rejected through
  existing validation, restores the persisted annotation, and reports the
  existing error without corrupting data.
- Editing outside a selected annotation still performs normal playhead move or
  range selection.
- Track Inspector supports the same manipulation for a selected Segment.

## 10. Search in Add Track picker

**Required:** The Edit Mode "Add Tracks" popover gets a search field filtering
the available Track list by title, artist, album, genre, or comment
(case-insensitive). Selected Track IDs remain selected if filtering hides them,
but only visible/selection result assembly uses canonical Track ordering.
`PlaylistWorkspaceViewModel.addableTracks(matching:)` exposes the logic for
tests.

## 11. Focused Live cue text size

**Observed:** The active/hero Cue is rendered at 66 pt, far larger than the cue
list (18–25 pt).

**Required:** Reduce the active Cue hero to 28 pt bold with a 52 pt minimum
height, keeping it only slightly larger than active list Cue text.

## 12. Live role section delineation

**Required:** Live Tracklist and Cue Sheet visually group entries into
`Walk-in`, `Main`, and `Walk-out` sections with uppercase section headers and
separators, omitting empty sections. Existing inter-entry separators remain.
Section grouping preserves canonical order and scrolling/current-entry anchors.

## 13. Direct exit from Live to Playlists

**Observed:** Leaving Live requires the hold-to-confirm unlock, which returns to
Edit first.

**Required:** Add a visible "Back to Playlists" control in the Live top band.
It invokes the workspace's existing `onBack` path, which stops/deactivates
Live, tears down the workspace, clears the saved Live journal, and returns to
the Playlists tab. Hold-to-confirm still returns to Edit for editing.

## 14. Duplicate download execution and processing

**Observed:** A download can run more than once and the resulting audio can be
imported/analyzed more than once.

**Causes:**
- `DownloadQueue.enqueue` accepts duplicate URLs and duplicate already-active
  or completed URL/destination pairs.
- `SourceFolderCoordinator` has no serialization between explicit download-triggered
  scans and periodic scans; two concurrent scans can both identify a new file
  before either importer inserts it.
- A download callback can re-fire for duplicate completed jobs.

**Required:**
- Normalize URL+destination as the job key. Enqueue ignores URLs already queued,
  running, or completed for the same destination; duplicate URLs in one request
  are collapsed. Failed jobs remain retryable.
- `DownloadQueue.process` only runs jobs still in `.queued`; each output file
  path invokes `onFileDownloaded` at most once per queue.
- `SourceFolderCoordinator` serializes scans per Source Folder. A manual
  `scanNow` submitted during an active scan awaits the existing scan chain and
  then runs; automatic ticks share the same chain. Imports and analysis enqueue
  therefore happen once for the downloaded file.
- Add regression tests for duplicate URL enqueue, duplicate completed callback,
  and concurrent scan coalescing/serialization.

## Global constraints

- Local-first, no new third-party packages or network calls beyond explicit
  downloads.
- Swift 5 language mode, macOS 14 minimum, GRDB persistence schema remains v6.
- Never autoplay on restore, selection, unlock, scrubbing, or mode changes unless
  the user explicitly presses Play.
- Preserve existing Live hold/unlock, class clock, Hard Cut snapping, Shared
  Segment, Undo/Redo, and download tool validation behavior.

## Verification

- New/updated unit tests for each VM-level behavior: Live scrub Combine
  forwarding, Edit preview full-program transitions/following, no-selection
  play, Inspector playback, annotation manipulation, addable track search,
  comments row/utility as practical, appearance default, volume control,
  download dedupe, and scan serialization.
- `swift test`, `xcodegen generate`, and `xcodebuild build` must pass.
- Manual UI checks remain for drag/drop pointer interactions and visual spacing.
