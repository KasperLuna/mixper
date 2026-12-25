# Live/Library Follow-up Fixes — Design

## 1. Live Back to Playlists placement

The back control must not sit next to the Play/Pause transport. Add a compact
header row at the top-left of the Live top band using the same small
`chevron.left + Back to Playlists` treatment as Edit Mode. Transport controls
remain on their own row below. The button still calls the shell's existing
close-workspace path (stops/deactivates Live, clears journal, returns to
Playlists).

## 2. Live cue focus and fallback

- Active cue remains a cue whose effective range currently contains Effective
  Time (or an exact point cue at the current position).
- When no cue is active, the hero cue displays the **last cue used** in the
  current Entry: the latest cue with `startEffectiveSeconds <= effectivePosition`,
  even when its range/point time has passed.
- If no cue has started yet (or the Entry has no cues), the hero cue is empty
  and hidden. Never fall back to Track title/brief in the cue hero; the Track
  title/subtitle remain separately above the hero.
- Tag shown in the hero follows the focused (active-or-last-used) cue.
- Cue list rows still mark only the currently active cue (not past focus).

## 3. Pointer cursor feedback for waveform manipulation

- Waveform canvas gets an `NSTrackingArea` and updates `NSCursor` on hover and
  drag.
- Hover over the selected annotation body/point: open hand.
- Hover over selected range start/end edge: horizontal resize.
- While dragging a body/point: closed hand; while dragging an edge: horizontal
  resize; mouse exit reverts to arrow.
- Cursor mode is exposed by `WaveformEditorViewModel` using the same edge
  tolerance logic as `beginSelectionManipulation`, so cursor and hit behavior
  cannot diverge.

## 4. Consistent Track Library drag and selection highlighting

SwiftUI `.onDrag` inside macOS `Table` has been inconsistent and can interfere
with row selection. Replace the SwiftUI drag image with a dedicated AppKit drag-surface overlay
covering the entire Title cell (`LibraryTrackDragSurfaceView`,
NSViewRepresentable), with the visible grip drawn at the trailing edge:

- Click-and-drag anywhere in the Title cell grabs the Track(s); the Table no
  longer wins the gesture as a highlight/drag conflict.
- On mouse-down it applies native-like selection: plain click selects the row
  (preserving an existing multi-selection for a drag), Command toggles, Shift
  extends from the selection anchor. The visible grip remains as an affordance.
- After a 3 pt drag threshold it starts an `NSDraggingSession` with a
  pasteboard item publishing the JSON payload under both the custom
  `com.kasperluna.fitnessplaylist.library-track-ids` type and
  `public.utf8-plain-text`.
- Payload contains all selected visible Tracks when the dragged row is part of
  the selection, otherwise just that row. Snapshot IDs at drag start.
- Existing folder/Unfiled/Playlist plain-text `.onDrop` targets receive the
  AppKit drag session payload. Non-payload text fails JSON decoding and is
  ignored.
- Double-click opens Track Inspector; right-click forwards to the enclosing
  Table context menu.

## 5. Removing a Source Folder removes its Tracks like deletion

Removing a configured Source Folder is more than stopping future scans:

- Identify Tracks whose original `sourcePath` lies inside the removed folder
  and not inside another remaining Source Folder.
- Ignore already-deleted Tracks.
- For each candidate: if it is an app-managed copy whose file exists, move the
  managed copy to Trash through the injected trash handler; then mark the Track
  deleted (`status = .deleted`, `deleted_at` set). Referenced source files are
  never touched.
- Remove the Source Folder configuration.
- Leave Playlist entries in place: because their Track is deleted, they become
  existing Tombstones with title, Cues, and Edits preserved, exactly like
  explicit Track deletion.
- Refresh Library and notify `onPlaylistsChanged`, clearing selection entries.
- UI asks for confirmation before removal, explaining that Tracks will be
  removed, managed copies trashed, source files preserved, and Playlist entries
  become unavailable tombstones. Confirmation fetches the current folder and
  calls the VM removal.
- `SourceFolderCoordinator.removeFolder(id:trashHandler:)` owns this operation
  (default FileManager trash for direct callers; LibraryViewModel passes its
  injected trash handler). Scanning caches for that folder are cleared.

## Tests

- Live state: last past cue selected as hero, empty hero before first cue,
  active cue unchanged, no title fallback.
- Waveform editor hover cursor modes: body/point vs edges vs outside/read-only.
- Drag payload still encodes IDs for both plain text and custom type; source
  path membership tests.
- Source folder removal: referenced file preserved, managed copy sent to
  injected trash handler, track status deleted, Playlist catalog entry remains
  and flags unavailable, source folder removed, callback fired.
- Existing test updates and full `swift test` + `xcodebuild build`.
