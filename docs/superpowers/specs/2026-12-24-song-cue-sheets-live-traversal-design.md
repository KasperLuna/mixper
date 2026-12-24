# Song cue sheets, three-pane Build, and whole-class Live traversal

> **Superseded** by `docs/superpowers/specs/2026-12-25-track-library-playlist-workspace-design.md` (shared understanding confirmed 2026-12-25). This document is retained as history only.

Date: 2026-12-24
Status: Superseded
Related: `docs/superpowers/specs/2026-12-13-fitness-playlist-design.md`,
`docs/superpowers/plans/2026-12-13-fitness-playlist-v1.md`, demo reference
`Class player demo.html` (meeting capture, not shipped).

## Intent

The v1 screens work but do not match how the class is actually prepared and
run. The instructor works **per song**, marking sections on a waveform, tagging
their energy, and writing the cues she will say while the song plays. During
class she follows a **single continuously scrolling class view** where the
current song and its active cue are unmistakable and what comes next is always
named.

This change turns Build into a three-pane workspace (library, ordered class
sequence, selected-song editor), adds a per-song cue sheet that persists with
the playlist occurrence, makes live playback traverse the whole resolved class
in one view, and makes every track's audio file reachable from the UI.

## Goals

- Build: three panes — **track library** (existing), **class sequence** (existing
  blocks + tracks, ordering, preflight, Go Live), **song editor** (selected
  track occurrence: title override, subtext, brief, waveform cue ranges, tags,
  notes, plus the existing Cut editor folded in).
- Cue sheet data is per playlist-item occurrence, survives reorder and undo,
  and is included in export/import bundles.
- Live: one dark, kiosk-safe screen that traverses the whole resolved class:
  every song/block/silence in order, current song expanded, active cue row
  highlighted, next cue/song named, class remaining, auto-scroll with temporary
  pause on manual scroll, plus the existing hold-to-edit lock, held banner,
  duck, volume, device warnings, and sleep/idle protections.
- Library rows, sequence rows (including block children), and the song editor
  expose **Show in Finder** for the audio file the engine actually plays.
- Existing green suite stays green; schema migrates from v3 to v4 non-destructively.

## Non-goals / anti-goals

- Cues are **guidance only**: they never change audio. Audio edits remain the
  existing `Cut` (trim, fades, crossfade) with its validation, fork-on-edit, and
  explicit Save. No per-cue slicing, fades, or hidden playback changes.
- No track-file metadata writing, no DAW-style multi-track mixing, no audio
  preview/scrubbing requirement in Build, no web view or embedded HTML.
- No auto-start of audio, and no weakening of Live read-only lock semantics or
  preflight blocking. Never hide a file-missing error behind the reveal action.
- Do not move or copy audio files as part of reveal.

## Words

- **Block** — existing timed playlist `segment` item (container with duration
  and child tracks). UI label becomes "Block"; storage/model keep `segment`.
- **Song** — a track occurrence in the playlist (a top-level track item or a
  track inside a block). Cue sheets attach to the `playlist_item.id`.
- **Cue / section** — a marked span `[start, end)` or a point (`end == nil`) on
  one song, carrying an optional energy tag and free-form note. Guidance only.
- **Cut** — existing audio edit model. Folded into the song editor's waveform
  as the Trim & Fades mode; storage unchanged.

## Chosen approach

### Layout (agreed with user)

`BuildShellView` becomes a three-column `HSplitView`:

1. **Track library** (`LibraryView`): existing search/BPM band/import surfaces.
   Add context-menu **Show in Finder** and keep **Add to playlist**.
2. **Class sequence** (`PlaylistBuilderView`, restyled): playlist name, target
   duration, programmed duration, Go Live preflight + button; reorderable
   top-level tracks and Blocks (Blocks show nested children); Review queue and
   Undo; collapsible class notes. Selecting a top-level or block-child track
   row selects that song for the editor. Context menu on every track row adds
   **Show in Finder** (missing file => item disabled with "File missing").
3. **Song editor** (`SongEditorView`): empty state when no song is selected;
   otherwise header (song title, file status, Show in Finder), display fields
   (title override, subtext, brief), waveform and a two-mode segmented control
   **Cues | Trim & Fades**.

Existing Cut Editor is removed as a detached sheet and rehosted in the right
pane's Trim & Fades mode. Trim/fade/crossfade fields, beat-snap confirmations,
validation, fork-on-edit and explicit Save stay unchanged.

### Data model and persistence (chosen: normalized tables)

Migration v4 adds `song_detail` (one row per playlist item, keyed by
`playlist_item_id`) and `song_section` (many per playlist item). Both belong to
`playlist_id` and the item via foreign keys with `ON DELETE CASCADE`.

```
song_detail(
  playlist_item_id PK/FK playlist_item(id) ON DELETE CASCADE,
  playlist_id     FK playlist(id) ON DELETE CASCADE,
  title_override  TEXT NULL,       -- nil/empty => Track.title
  subtitle        TEXT NOT NULL DEFAULT '',
  brief           TEXT NOT NULL DEFAULT '',
  updated_at      INTEGER NOT NULL
)
song_section(
  id              UUID PK,
  playlist_item_id FK playlist_item(id) ON DELETE CASCADE,
  playlist_id     FK playlist(id) ON DELETE CASCADE,
  start_seconds   REAL NOT NULL CHECK(start_seconds >= 0),
  end_seconds     REAL NULL CHECK(end_seconds IS NULL OR end_seconds > start_seconds),
  tag             TEXT NOT NULL DEFAULT 'none',
  note            TEXT NOT NULL DEFAULT '',
  created_at      INTEGER NOT NULL,
  updated_at      INTEGER NOT NULL
)
```

`tag` is one of `none | low | steady | build | drop | break`. Audience labels:
Low, Steady, Build, Drop, Break (demo's palette: blue, green, orange, pink,
purple; always shown with the tag text, never color alone). `none` is a
note-only cue/marker.

Repository rules:

- Reads: load song details + sections for a playlist in one query, keyed by
  playlist item id; sections ordered by `start_seconds`, then `id`.
- Mutations: update detail fields; replace/insert/delete cues; splitting or
  trimming overlaps per the cue-edit rules below. Every mutation goes through
  `BuildRepository.mutate` so one `edit_event` snapshot is written and ⌘Z works.
- **Critical:** `writeItems` currently deletes every `playlist_item` for the
  playlist and reinserts; with cascade FKs that would silently erase cue sheets
  on every reorder/add. Change `writeItems` to reconcile rows (temporary
  position offsets, update existing IDs in place, insert new IDs, delete stale
  IDs only). Deleting a removed item (or removed Block's children) cascades its
  detail/cues, as intended. Undo/restore carries song details + sections in
  `PlaylistStateSnapshot` and restores them after items.
- Values are clamped to the track duration at write time; invalid stored values
  are normalized on read (clamp, drop empty/invalid sections with a diagnostic).

### Cue editing rules (song editor, Cues mode)

- Waveform: reuse persisted `WaveformPeaks` and the existing AppKit peak
  renderer. If no peaks exist yet show a named placeholder, not a fake waveform.
- Draw: waveform overview, cut region shading (outside trim dimmed), cue ranges
  as outlined/tinted bands with label, point cues as markers, selected range,
  and a playhead line. Click moves the playhead (visual only).
- Drag across waveform selects a **pending** range (drawn on waveform, not yet
  persisted); on release show tag choices 1–5 + Note only (keyboard 1–5 like
  demo). Choosing a tag or Note only (tag `none`) persists exactly one section
  in one undoable edit; Escape or clicking away without choosing cancels the
  pending range and leaves no row. Tiny drags (< selection threshold) act as a
  click/playhead move. Selecting a must be < b.
- "Add cue at playhead" immediately creates a point cue (tag `none`, empty
  note) at the playhead as one undoable edit and focuses its note.
- Section list below: each row has editable start/end seconds (point: end blank
  / "cue"), tag picker, note textarea, delete. Changes normalize:
  - clamp to `[0, trackDurationSeconds]`, keep `end > start` for ranges;
  - ranges never overlap: a new/edited range splits any overlapping range into
    the remaining left/right fragments (demo's `fit` behavior), point cues are
    allowed inside ranges and never split anything.
- Song display fields (title override, subtext, brief) and note edits commit on
  focus loss/Return; structural cue changes (create/delete/tag/range commit)
  commit immediately. All produce undoable edits; no save button for cues.
- Need to preserve existing `PlaylistItem` and cut semantics untouched.

### Trim & Fades mode

Same waveform plus trim handles and dimmed outside region; below it the
existing trim/fade/crossfade fields, beat-snap suggestions, validation errors,
and **Save cut** (fork-on-edit). Switching between Cues and Trim & Fades on the
same song keeps the draft fields. Selecting a different song while the cut
draft is dirty asks "Discard unsaved trim/fade edits?" (Discard cancels the
selection change; OK discards the draft and moves). No draft is retained per
item after leaving the song, matching today's sheet-close behavior. No change
to Cut storage/playback.

### Live traversal

Build a presentation plan at Go Live (or launch-restore) from the resolved
program plus playlist details/cues:

- One ordered entry per `ResolvedItem` (same order the engine plays, so
  crossfade overlap, Block children, and segment silence remain whole-system
  traversal). Entry carries: resolved index, source item id, track id/title
  (override or metadata), subtitle/brief, duration, segment/Block name when
  applicable, `isSilence`, and the song's cues.
- Cue times are source-track seconds. Current source time =
  `resolved.inFrame / track.sampleRate + local position`. Cues are ordered by
  `(start_seconds, id)`. Active cue = the last cue with `start <= t`; it is
  highlighted only if it is a point cue or `t < end` (so a point inside a range
  takes over at its start, and an expired range leaves no active row — the
  demo's rule). Next cue = first cue with `start > t` whose `start` is within
  the audible cut range `[inFrame/rate, outFrame/rate)`; cues wholly outside
  the chosen cut are listed but can never become active and are skipped for
  next-cue. Next song = next non-silence entry; if none, class ends.
- LiveViewModel keeps its existing RecoveryController/PlaybackEngine state
  machine and published safety fields; it additionally publishes traversal
  state on each existing tick: entry list, current entry, current cue id, next
  cue, next song, elapsed/classRemaining, current song remaining, active Block
  remaining. Time math uses existing `LiveTime`.
- LiveView composition (dark kiosk, keep >=24 pt text/44 pt targets):
  - Top bar: Play/Pause, held Duck, hold Restart, Next, class "left" clock,
    Hold-to-edit unlock control. Keep output device badge and held/resume or
    complete banner.
  - Main: vertically scrolling class list (all entries in order). Current
    entry is expanded: eyebrow with Block name when in a Block, `NOW PLAYING`
    label, large title, subtext/brief, big remaining-in-song clock, next
    cue/song line ("Next: Build in 0:20 — Chorus"), then its cue rows with
    active row highlighted. Other entries are compact but complete: title,
    subtitle, brief, dimmed cue rows.
  - Silence entries render as a compact Block "Silence — N s" row so traversal
    never looks stuck.
  - Auto-scroll current entry to top/visible when the current entry changes;
    manual scroll pauses follow for 8 s then resumes (demo behavior). Use
    ScrollViewReader/scroll position; no timer-driven scroll fighting the user.
  - Bottom: volume slider and device warnings; keep existing keyboard/hold
    behavior and hold-to-edit unlock.
- No audio changes for cues; plan is pure derived state.

### Show in Finder

- Resolve the actual audio URL from `Track.storageMode` (`managedCopy` URL in
  `~/Library/Application Support/FitnessPlaylist/Audio/...`, or the reference
  URL in place). Reveal with `NSWorkspace.shared.activateFileViewerSelecting`.
- Context menu item **Show in Finder** on library rows, sequence track rows
  (including Block children), and song editor header. Disabled with "File
  missing" when the file is absent; never reveal a stale/guessed path.
- Also surface a short "managed copy / reference" label in the song editor
  header so "where did my file go" is answerable without a context menu.

### Export / import, diagnostics

- Bundles contain the SQLite database verbatim, so v4 tables round-trip through
  `ExportBundle.export` / `importBundle` automatically; add round-trip tests.
- Extend `ExportManifest` inventory with defaulted `songDetailCount` and
  `songSectionCount` so old manifests still decode; legacy bundle import still
  works (defaults zero).
- Diagnostics/redaction unchanged (counts only, no paths).

### Undo and playlist mutations

- Song detail/cue edits, cue normalization splits, and deletions are
  `edit_event`-snapshotted with playlist items and cuts. Undo restores the
  exact prior sheet. Snapshot JSON gains `[SongDetailRecord]` and
  `[SongSectionRecord]`. No redo is added in this change; the existing backward
  undo marker behavior stays as-is.
- Reorder/add/remove Block operations preserve cue sheets of surviving item
  IDs (tested). Removing an item deletes its sheet; undo brings it back.
- Existing cut undo semantics stay intact; cut fork creation stays referenced-
  cut-only in snapshots.

## Alternatives considered

- **A — normalized `song_detail` + `song_section` tables (chosen).** Explicit
  constraints and clean repository/undo, at the cost of migration, reconcile
  `writeItems`, and snapshot plumbing.
- **B — one JSON cue-sheet column on `playlist_item`.** Less schema code, but
  validation lives only in Swift, undo becomes an opaque blob, and querying
  counts/manifest is harder.
- **C — key annotations by track content hash.** Reusable across playlists, but
  briefs and cues are class-occurrence specific ("Warm-up, keep it light") and
  duplicate occurrences would interfere. Rejected.
- Layout: existing two-pane/detached Cut sheet vs three-pane song editor
  (chosen) vs separate per-song window (rejected: loses playlist context).
- Live: existing fixed current/next stage vs scrolling whole-class traversal
  (chosen) vs separate playlist/now-playing tabs (rejected: worse at class
  distance and loses next-song context).

## Success criteria / tests

- Migration v4 opens v3 DBs without data loss; `StorageTests` schema version
  expectation updated; integrity checks pass.
- Repository tests: detail/cue CRUD; normalization (clamp, split, point-in-range,
  boundary end==start rejected); add/move/resize/reorder preserves surviving
  sheets; remove cascades + undo restores; undo across detail and cue
  edits; invalid stored cue normalized on read.
- Build VM tests: selection, detail edit commit, cue add via range/tag/note,
  playhead, add point cue, numeric edit normalization, delete, tag, mode switch,
  Show-in-Finder URL for managed copy and reference, missing disabled.
- Live traversal tests: plan includes all resolved entries (top-level, Block
  children, silence, overlapping items); cue mapping from source time with cut
  offset; active/next cue for range/point cues; next song/class complete;
  follow pause/resume; existing LiveViewModel lock/held/complete tests remain
  green.
- Export round-trip with details/cues; old manifest decode defaults; full suite
  green under `swift test` and `xcodebuild test`.
- Manual Mac visual check: dark Live legibility at class distance, 24 pt/44 pt
  targets, cue colors paired with labels, scroll readability, Show in Finder for
  managed and reference tracks, Escape/click path no accidental edit in Live.

## Left to the builder

- Exact SwiftUI/AppKit view decomposition and file names inside the existing
  `Features/Build` / `Features/Live` folders; regenerating the Xcode project
  with XcodeGen after adding files; project.yml source paths already include
  folders.
- Exact waveform interaction hit thresholds (>= 2 s selection, click slop) and
  visual spacing/polish consistent with macOS desktop density and the demo.
- Whether cue metadata appears in `ExportManifest` extra fields beyond the two
  counts (not required).
