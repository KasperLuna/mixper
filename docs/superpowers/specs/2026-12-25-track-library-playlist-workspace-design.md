# Track Library, Playlist Catalog, and Playlist Workspace

Date: 2026-12-25
Status: Approved (shared understanding confirmed 2026-12-25)
Supersedes: `docs/superpowers/specs/2026-12-24-song-cue-sheets-live-traversal-design.md`
Related: `CONTEXT.md`, demo reference `Class player demo.html` (meeting capture, not shipped).

## Intent

Reshape the app around how the instructor actually prepares and runs a class:

1. Start on a **Start Page** with a real **Track Library** and a **Playlists** catalog.
2. Make track import and automatic analysis visible, including a source-folder workflow and an analysis queue popover.
3. Treat **Playlists** as first-class arrangements with **Walk-in / Main / Walk-out** entries.
4. Open a playlist into the demo’s **playlist workspace** in **Edit Mode** by default.
5. Separate **Track-level Segments** from **Playlist-bound Cues and Edits**.
6. Keep the HTML demo’s waveform / left tracklist / right-main composition as the reference for both Edit and Live.

The previous “song cue sheet + three-pane Build” model is superseded. Local data is disposable, so the storage schema may be reshaped without migration.

## Product model and ownership

- **Track** owns: metadata (title, artist, genre when tagged, source duration), source waveform, analysis (BPM, beat grid, loudness), and **Segments**.
- **Playlist Entry** owns: placement and role in one Playlist, presentation fields (title override defaulting to track title, subtext, brief), **Cues**, **Edits**, and its outgoing **Join**.
- **Playlist** owns: title, ordered entries across Walk-in / Main / Walk-out, Auto Normalize setting, and wall-clock duration.
- **Segment** is track-level and shared by every Playlist using that Track. Creating/editing a Segment from a Playlist updates the Track’s segment set everywhere, with an explicit hint.
- **Cue** and **Edit** are playlist-bound. Their changes never affect another Playlist or the source audio file.
- Removing a Playlist Entry removes only that placement. Deleting a Track from the Track Library is a separate operation that leaves Playlist Entries as **Tombstones**.

## Start Page and navigation

- App opens on the Start Page with two tabs: **Track Library** (default) and **Playlists**.
- Selecting a Playlist opens the Playlist Workspace. Opening a Playlist defaults to **Edit Mode**.
- An explicit Back control returns to the Start Page.
- Edit ↔ Live is a mode switch inside the Playlist Workspace. The workspace keeps the same essential structure in both modes.

## Track Library

- Library is an iTunes-style searchable/sortable table: Title, Artist, Duration, BPM, Genre (when tagged), and Analysis state.
- Toolbar contains **Source Folders** and **Analysis** queue popovers, plus a BPM-band filter.
- Inline BPM confidence/correction is available in the Library. Low-confidence tracks are flagged there; there is no separate Review Queue tab.
- Clicking a track opens **Track Inspector**: waveform, analysis/BPM details, manual BPM correction, editable title/artist/genre, and Segment management.
- Library right-click actions: **Add to Playlist ▸**, **Edit Info/BPM**, **Edit Segments…**, **Segments ▸** (rename/recolor/delete existing segments), **Show in Finder**, **Locate…** (when unavailable), **Delete**. Library supports multi-select for add/delete.
- Library rows show source duration.

## Import, source folders, and analysis

Import paths:

1. **Configured Source Folders**: recursive scan on add and launch, watched for new audio while running. Removing a source folder stops future scans and never deletes existing Tracks.
2. **Explicit file import**.
3. **Drag audio into the window**.

Copy-on-import is the default; reference-in-place is an opt-in even for Source Folders.

Automatic analysis processes waveform, BPM/beat grid, and loudness. It must be visibly obvious:

- Per-track state appears in the Library.
- The **Analysis Queue popover** lists active, queued, failed, and completed jobs with counts, current stage, queue position, and Retry for failures.
- Use stage/progress rather than fake percentages.
- Analysis never blocks Playlist editing or Live. Tracks still analyzing can be added and played with pending placeholders; waveform-dependent actions wait for the waveform.
- Failed analysis remains visible with Retry.

## Track Inspector and Segments

- Track Inspector is the canonical home for Track metadata, BPM correction, and Track Segments.
- Segments are ranged waveform regions with a required name and a tag/color. They may be created/edited from the Track Inspector or from Playlist waveform selection with a shared-scope hint.
- Clicking a Segment band selects it; the Segment is visible anywhere the Track is used.

## Tags and colors

One shared fixed palette is used for Cues and Segments everywhere (Edit, waveform, lists, Live):

| Tag | Color |
| --- | --- |
| Low | blue |
| Steady | green |
| Build | orange |
| Drop | pink/red |
| Break | purple |
| Other | gray |

- Cues: text plus optional tag/color; untagged is neutral/note-only.
- Segments: required name plus tag/color.
- No arbitrary color picker. Colors distinguish types at all points; color is never the only information (tags/names/words accompany it).

## Deleting Tracks, Tombstones, and relinking

- Deleting a Track from the Track Library removes it from the Library, moves an app-managed audio copy to Trash, and never touches a referenced source file. Confirmation lists affected Playlists.
- Track metadata and Segments are retained while unavailable, keyed by content hash.
- Playlist Entries for an unavailable Track remain as obvious **Tombstones** with title snapshot, position, Cues, and Edits retained. They are visible in Edit and Live and marked with caution styling.
- Tombstones can be removed from the Playlist explicitly.
- **Locate…** relinks manually; re-importing identical content (exact content hash) auto-relinks and restores the Track, Segments, Cues, and Edits.
- Missing referenced source files use the same unavailable/Tombstone treatment and Locate flow.
- Playlists containing unavailable entries show caution indicators in the catalog and workspace.
- Locate/re-import is an explicitly scoped implementation task.

## Playlists catalog

- **Playlists** tab shows a cover-card grid: generated mosaic of first up to four Main Tracks, title, wall-clock duration, track count, and caution indicator when unavailable entries exist.
- New Playlist creates an empty Playlist and opens it directly in Edit Mode.
- Playlist context menu: Open, Rename, Duplicate, Delete, Auto Normalize toggle. Deleting a Playlist never deletes Library Tracks.
- Adding Tracks to a Playlist:
  - Library right-click **Add to Playlist ▸**
  - Drag selected Library tracks onto a Playlist card or into the Playlist left tracklist
  - **Add Tracks** button/picker in the Playlist Workspace
- New entries append to the end of **Main**. The left tracklist has labeled **Walk-in / Main / Walk-out** sections with drop zones; row context menu moves entries between roles.
- Playlist editing is single-selection with drag reordering; Library supports multi-select add/delete.

## Playlist Workspace and Edit Mode

Layout follows the HTML demo:

- **Top playback strip**: Play/Pause, waveform with scrubber/playhead, Previous/Next track, class time remaining, Edit/Live mode switch; glyph-centric controls with tooltips.
- **Left bar**: Playlist tracklist grouped into Walk-in / Main / Walk-out sections, drag reorder, join controls between rows, selection highlight, and each row’s **effective post-cut duration**. Tombstones remain visible and clearly unavailable.
- **Main right area**: selected entry’s editable title, subtext, brief, and lists of applied **Cues and Edits**. Segments are managed on waveform bands and in Track Inspector, not listed here.

Edit-mode playback:

- Previous/Next changes the selected entry without playing.
- Play previews from the playhead to the end of the selected entry, then stops.
- Waveform scrubbing/clicking sets the playhead; no playback of cut audio.

## Waveform and time model

- The waveform spans the full **Source Time** of the Track. Hard cuts do **not** collapse or remove audio from the display.
- Cut source ranges remain in place under an unambiguous **gray zebra pattern** covering the whole waveform band — background and waveform alike.
- Playback skips cut source ranges. The playhead reaches a cut’s start and jumps to its end. Dragging/clicking the scrubber into a zebra region snaps to the nearest playable edge.
- The same full-source + zebra waveform is used in Edit and Live.
- Segments render as colored bands. Cues render as colored point markers or range brackets. Level edits show a subtle badge/region distinct from cut zebra.
- In Edit, Cue markers inside a cut remain visible but dimmed; their list rows show “In cut.” Live omits them from active/next logic.

### Applying annotations

- Drag across waveform → highlighted range → popover offers **Cue**, **Segment**, or **Edit**. Edit asks **Cut** or **Level**.
- Click without dragging moves the playhead. **Add cue at playhead** creates a point Cue.
- Existing Cues/Edits are selected from the main list or their waveform mark; Segments are selected on their waveform band or in Track Inspector.

### Overlap rules

- Range Cues cannot overlap other range Cues; insertion trims/splits existing ranges (left piece keeps identity, right piece gets a new ID).
- Segments cannot overlap other Segments.
- Point Cues can sit anywhere, including inside range Cues or Segments.
- Cues and Segments may overlap each other freely.
- Hard Cuts cannot overlap already-cut spans.

### Cues and cuts

- All annotations are preserved when cutting.
- A Cue fully inside a cut shows “In cut” in Edit with a dimmed marker and is excluded/hidden in Live.
- A range Cue spanning a cut displays/plays only its audible portions.
- Segments remain source-track annotations regardless of cuts.

### Edit semantics

- **Hard Cut**: non-destructive removal of a source span from that Playlist Entry’s playback. Primary transition tool. Gray zebra in place.
- **Level**: gain from −12 dB to +12 dB in 0.5 dB steps, default 0 dB, applied to a selected range or entire entry. Lower priority; preview respects the true-peak ceiling.
- Source audio files are never modified.

### Timestamp and duration rules

Edit cue displays use **Source Time** primary:

- Unaffected point: `1:10`; range: `1:10–1:40`.
- Shifted by cuts: `1:10 → effective 1:02`; range shifted: `1:10–1:40 → effective 1:02–1:32`.
- Fully cut out: `1:20–1:30 · In cut`.

Live displays **Effective Time only**: `1:02` / `1:02–1:32`. Cue editor fields and waveform marker positions use Source Time.

Durations:

- Track Library shows source duration.
- Playlist left rows show individual **Effective Duration** after Hard Cuts, before Join overlap.
- Playlist total (workspace and catalog card) and class time remaining use scheduled wall-clock time: sum of effective Main durations minus crossfade overlap. Non-overlapping fade out/in does not shorten time.
- Walk-in and Walk-out show row effective durations but are excluded from Playlist total and class clock.
- During Walk-in, the clock reflects upcoming Main class time; during Walk-out it reflects walk-out/zero remaining Main.

## Joins and auto normalization

### Joins

- Every consecutive Join, including Walk-in→Main and Main→Walk-out, defaults to a **1 s light crossfade**.
- Program start/end default to no fade.
- A compact join chip between rows opens a first-class popover:
  - **Crossfade** with duration
  - **Fade out / Fade in** with separate outgoing/incoming durations, no overlap
  - **Hard cut (0s)**
  - Optional beat-snap toggle
- Manual Join values persist per Join.
- If a Track is cut at its end or start, the Join crossfade applies to the audible portions only.

### Auto Normalize and Level

- Every Playlist defaults to **Auto Normalize ON**, targeting the fixed existing −16 LUFS integrated / −1.5 dBTP ceiling.
- Toggle appears in Playlist settings/context menu with a visible status line in the workspace.
- Auto Normalize applies a whole-entry baseline gain from analysis.
- Manual Level is an additional dB offset on top when Auto Normalize is on; absolute gain when off.
- Show auto-gain badge/value per entry; preview respects the true-peak ceiling.

## Saving and undo

- All changes auto-save.
- Session-scoped Cmd-Z / Shift-Cmd-Z undo/redo per Playlist covers reorder, remove-from-playlist, Cues, Edits, role changes, transitions, presentation fields, and Segment edits initiated there.
- No cross-session history. Live has no undo.
- Destructive Library/Playlist deletions require confirmation.

## Live

- Layout follows the HTML demo: shared top strip, waveform with Segments/Cues/Edits, left tracklist, and main scrolling cue sheet — current entry expanded with active Cue and next Cue/song, other entries dimmed.
- **Preflight**: unavailable entries trigger a dialog listing them. All-unavailable blocks Live. Explicit **Continue without unavailable tracks** is allowed only when playable entries remain; Live skips tombstones, keeps them marked in the left list, and shows a persistent caution banner. No silent skipping.
- First Go Live starts paused at sequence start (first Walk-in if present, else first Main, 0:00). Edit↔Live preserves position and selection during the session. Relaunch restores the journaled position paused with the existing banner.
- Existing Live safety/UX contract stays: no autoplay; hold-to-edit; held Restart/Next; Duck; 8-second auto-follow pause after manual scroll; dark high-legibility glyph-centric kiosk; output-device change pauses and holds; wireless warning; class remaining excludes Walk-in/Walk-out and cut time.

## Design language and accessibility

- Glyph-centric UI: recognizable glyphs with tooltips for common actions; words where actions or status must be obvious.
- Colors consistent for tags/types everywhere; labels/names accompany color.
- Live remains dark-first with large legibility and ≥44 pt targets; never color-only.

## Data, retained infrastructure, and non-goals

- Local data is disposable: reshape schema freely; no data migration obligations.
- Keep existing audio engine, analysis engines, import metadata extraction, recovery/journal safety, updater, diagnostics, Show in Finder, and backup/export infrastructure working; update them to the new model where needed.
- Non-goals: source-file metadata writing, arbitrary color pickers, DAW-style mixing, web embedding, collapsing cut audio from the waveform, auto-playing audio, weakening Live safety locks.
