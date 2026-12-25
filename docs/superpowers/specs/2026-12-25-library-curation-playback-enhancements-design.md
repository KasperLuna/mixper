# Library Curation, Downloading, and Live Scrub Design

Date: 2026-12-25
Status: Approved (shared understanding confirmed 2026-12-25)
Related: `CONTEXT.md`, `docs/superpowers/specs/2026-12-25-track-library-playlist-workspace-design.md`, `docs/superpowers/specs/2026-12-25-workspace-ux-fixes-design.md`

## Intent

Extend the local-first library and class workspace with track curation
(folders, comments, play counts, search), a user-initiated download path for
online audio, copy-forward of presentation fields when re-adding a Track to a
Playlist, a deliberate Live scrub affordance, and app-wide light/dark
appearance selection.

## Goals

- Flat Track Library Folders for single-folder categorization and filtering.
- Single free-form Track comment, edited in the Track Inspector and searchable.
- Per-Track play count, incremented automatically in Live and editable in the Track Inspector.
- Re-adding a Track that appears in other Playlists offers to copy subtitle, brief, and Cues from one prior occurrence.
- Live supports hold-to-arm scrubbing within the current entry, respecting Hard Cuts.
- App-wide System / Light / Dark appearance; Live stage stays dark.
- Playlist catalog search over playlist names and Track titles; in-Playlist search over titles, subtitle, brief, and Cue text.
- Explicit Download Audio flow (YouTube, SoundCloud URLs) targeting 320 kbps MP3 into a Source Folder, plus a MediaHuman research report.

## Non-goals

- No nested folders, multi-folder assignment, manual folder reordering, or drag-drop folder ordering.
- No playlist search over comments, genres, or analysis values.
- No Spotify audio download; DRM-protected sources are unsupported.
- No background/automatic downloads or network access without explicit user action.
- No change to Live lock/unlock contract, preflight, class-time math, or Hard Cut semantics.
- No bulk edit of play counts or comments; no audit history.
- No new Edits, Joins, or roles copied on re-add.

## Decided behavior

### Library Folders

- Flat folders persisted in `library_folder`; a Track has zero or one `folder_id`.
- Library sidebar lists `All Tracks`, every folder (alphabetical, case-insensitive), and `Unfiled`.
- Sidebar supports create, inline rename, and delete (with confirmation); deleting unfiles its Tracks, never deletes them.
- Assignment via Track Inspector folder picker and by dragging one or more selected Library Tracks onto a folder row; dropping onto `Unfiled` clears the folder.
- Selecting a folder filters the Library table; search and sort still apply within it.

### Track comments

- One free-form comment per Track, editable in Track Inspector metadata section.
- Library search needle matches the comment in addition to title/artist/album/genre.

### Play counts

- Stored per Track; +1 once when a Playlist Entry completes its Effective playback in Live.
- Skipped, aborted, paused-forever, and tombstone entries never increment.
- Track Inspector shows an editable numeric play count plus Reset to 0; Library shows read-only count column.
- Manual edits are allowed; negative values clamp to 0.

### Re-add copy prompt

- Triggered when adding one or more Tracks to a Playlist and at least one Track appears in a different Playlist.
- Prompt lists prior occurrences (Playlist name and entry subtitle/title context), one selectable source per added Track or a shared source when all tracks share? Each Track resolved separately; a single-modal list shows each added Track with its prior occurrences. For one Track: choose one occurrence or Skip. For multiple Tracks: each Track gets its prior occurrence picker (or Skip all), default Skip.
- Copies `subtitle`, `brief`, and that occurrence's Cues (Source Time preserved) only. Never copies Joins, Edits, role, title override, or position.
- Existing non-empty target fields are not overwritten; copied Cues are appended to the new entry. New entry gets copies only when fields are empty/no cues? Subtitle/brief copied only when target field is empty (always empty on new entry). Cues appended (new entry has none).
- If a Track is already in the target Playlist, a non-blocking notice states it still added; same-playlist occurrence is not a copy source.

### Live scrub

- A small lock toggle sits on the right side of the Live waveform. Locked by default (read-only).
- Tapping the lock unlocks the waveform; clicking or dragging then moves the playhead within the current Entry's Effective Time only (cannot change entry), snapped through the Hard Cut mapping so cut regions are skipped.
- No separate scrubber bar is shown.
- The lock auto-relocks on toggle, transport/track navigation, entry change, completion, deactivation, or program replacement.
- Playing stays playing after seek; held/paused stays paused at the new position.
- Class remaining updates from the new position; no separate clock manipulation.
- Not unlockable at `.complete` or when no current entry.

### Appearance

- App-wide `System` / `Light` / `Dark` preference stored in `UserDefaults`, default `System`.
- Applies to Start Page, Library, Playlists, and Edit Mode.
- Live stage always renders dark regardless of app preference.
- Selectable from the app menu and a start-page control.

### Search

- Playlist catalog filter matches Playlist name and any contained Track title (case-insensitive substring).
- In-Playlist workspace search filter matches Track title, entry subtitle, entry brief, and Cue text; non-matching entries hidden while editing/searching, sections preserved.

### Downloading

- Library toolbar `Download Audio…` opens a sheet: multiline URL list (YouTube/SoundCloud), destination Source Folder picker, format fixed `MP3 · 320 kbps`.
- Requires at least one Source Folder; entry is disabled with explanation otherwise.
- Jobs run sequentially; each shows URL/title, state, and error in the Analysis Queue popover's Downloads section.
- Successful download writes 320 kbps MP3 into the destination Source Folder and triggers that folder's scan/import; no separate silent download.
- Spotify URLs are rejected with a clear unsupported-for-download message (metadata/playlist matching only, not in this pass).
- Backend is an injectable `DownloadService`; default implementation invokes local `yt-dlp` and `ffmpeg` if available and reports a clear missing-tool error otherwise. No bundled binaries.
- MediaHuman capabilities research delegated to a background agent and saved under `docs/research/`.

## Constraints

- Swift 5 language mode, macOS 14 minimum, SwiftUI + GRDB.
- Schema v6 adds columns/tables incrementally from v5.
- Tests via `swift test` (and xcodebuild where available).
- No network or external processes in automated tests; use injected fakes.
