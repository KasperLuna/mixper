# Track Deletion, Retention and Restore Lifecycle — DRAFT

Status: proposed, awaiting review. No implementation decisions outside this
document are final.

## Problem

The current behavior is haphazard because deletion mixes two unrelated ideas:

1. **Removing a Track from the Library** (logical, reversible; Playlist entries
   become Tombstones).
2. **Destroying/moving the audio file** (physical, currently done for managed
   copies by moving them to macOS Trash).

Then Source Folder scanning introduced a third rule: deleted content hashes are
suppressed so a deleted Track does not reappear from a watched folder. That
left no first-class way to say “restore this Track.” Manual re-import is not a
substitute, especially for Reference-in-place Tracks: a normal File Import uses
copy mode, which changes the storage mode instead of restoring the reference,
and dragging/dropping a file is not an obvious or consistent restore gesture.

There must be one explicit lifecycle with explicit transitions, and no edge
case may leave a file invisible to the app, unreachable through the UI, or
dependent on Finder Trash archaeology.

## Goals

- **Deletion is logical and reversible.** Deleting a Track removes it from the
  active Track Library and makes Playlist entries Tombstones, but keeps the
  Track row, all metadata, Segments, Cues, Edits, Library Folder assignment,
  analysis, Beat grid, and waveform cache.
- **Deletion never destroys or moves audio files.** Managed copies stay in the
  managed Library `Audio` directory; Reference-in-place files are untouched.
- **Deleted Tracks are visible and restorable.** A Deleted view lists every
  deleted Track and offers Restore, with a clear Locate fallback when the audio
  is missing or moved.
- **Restoration preserves identity.** Restoring never creates a duplicate Track;
  the same Track ID, metadata, Segments, Cues, Edits, folder, play count and
  analysis come back, and existing Playlist Tombstones become active again.
- **Automatic processes never resurrect deleted Tracks.** Folder watches,
  periodic scans, manual Scan Now, app relaunch, and re-adding a Source Folder
  skip deleted content. Only an explicit user action restores it.
- **Reference-in-place restoration never changes storage mode.** Restoring a
  Reference Track reconnects to the original/re-located source file by content
  hash; it does not copy the file into the Library unless the user explicitly
  chooses a copy.
- **No unrecoverable file state.** Every file stays reachable: a managed copy is
  retained; a reference file is never touched; a moved file can be found by
  hash search or Locate; a changed file can still be imported as a new Track;
  and a failed restore leaves the Track deleted with an actionable next step.

## Non-goals

- Automatic cloud/network recovery or downloading a missing file.
- Treating two different files with different content as the same Track.
- Hard-deleting Track rows that Playlist Tombstones reference.
- Permanent deletion is explicitly out of scope for the first implementation;
  see Future extension. Nothing in this design requires an irreversible action.

## State model

A Track has persisted `status`: `present`, `missing`, or `deleted`.

| Status | Meaning | Audio expectation | Playlist behavior |
|---|---|---|---|
| `present` | Active Library Track | Resolvable and matching `contentSHA256` | Active Entry |
| `missing` | Not deleted, but audio unavailable (file moved/deleted externally/reconcile failed) | Needs Locate or relink/scan | Tombstone |
| `deleted` | Explicitly removed from active Library; reversible | Retained (copy) or untouched (reference); may externally disappear later | Tombstone |

`deletedAt` records when the user deleted it. `missingSince` is only for
`missing`. `deleted` and `missing` are mutually exclusive.

### Transitions

Allowed automatic transitions:

- `present -> missing`: reconciliation cannot resolve the file at its stored
  location (external change, volume offline, etc.).
- `missing -> present`: reconciliation/relink/folder scan finds matching content
  at the expected/relocated path for a Track that was never explicitly deleted.
- `present` content unchanged during folder scan: skip duplicate.

Forbidden automatic transitions:

- `deleted -> present` by Source Folder scan, Scan Now, app launch, adding or
  re-adding a Source Folder, or background download-housekeeping scans.
- `deleted -> deleted` with file movement/trash side effects.

Allowed explicit transitions:

- `present`/`missing` -> `deleted`: user deletes Track(s), or user confirms
  removing a Source Folder (which soft-deletes its Tracks).
- `deleted -> present`: explicit **Restore** in the Deleted view; or explicit
  user File Import/Drop/Download of matching content (which revives the same
  Track ID; see below).
- `deleted -> present` with Locate: user supplies a file with matching content
  hash during Restore.
- `missing -> present`: explicit Locate/Relink (existing behavior).

No transition to `deleted` moves or deletes a file. No transition to `present`
creates a new Track ID when matching deleted content already exists.

## UI design

### Library sidebar

Add a **Deleted** destination in the Library sidebar (below Unfiled), with a
count badge. It is a filter like All/Unfiled/Folder, not a Library Folder.

- Selecting Deleted shows only `status == .deleted` Tracks.
- Rows show the Track metadata plus a "Deleted" caution badge.
- Deleted rows retain their Library Folder assignment for display/search but
  cannot be dragged to Playlists or folders while deleted.
- Search/sort still work in Deleted so a user can find a deleted Track.
- All active views (All, Unfiled, Folders) exclude deleted Tracks; deleted Tracks
  do not count toward active Library totals.

### Deleted row actions

Context menu and toolbar/primary action:

- **Restore** — resolves the audio automatically, or guides through Locate.
- **Restore with Locate…** — open a file panel immediately.
- **Show Audio in Finder** — if the retained file exists (managed copy or
  reference source), reveal it without changing status.
- **Remove Permanently…** — reserved for Future extension; not needed in v1.

No Playlist/folder drag on Deleted rows.

### Deleting a Track

Confirmation copy changes:

> Delete “Track”? It is removed from the Track Library and Playlist entries
> become unavailable tombstones. The audio file is kept and the Track can be
> restored from Deleted.

When deleting multiple Tracks, same message with count. A deleted managed copy
is NOT moved to Trash.

### Source Folder removal

The existing confirmation remains, with updated wording:

> Remove Source Folder? Its Tracks will be deleted from the Track Library and
> can be restored from Deleted. Audio files are kept; Source Folder configuration
> is removed.

The operation soft-deletes qualifying Tracks (same logical operation as Track
Delete), removes only the Source Folder configuration, and never moves/trashes
managed copies.

## Restore resolution algorithm

Restore is an explicit action on a deleted Track. It runs the following order
and returns one of a small set of outcomes. Every outcome leaves a valid state.

### Common rules

- Required content identity is the Track's existing `contentSHA256`. The
  candidate file is hashed; restore only accepts an exact hash match.
- Preserve all Track metadata, `id`, Segments, Cues, Edits, Library Folder,
  play count, analysis, Beat grid, and waveform rows.
- On success set `status = .present`, clear `deletedAt` and `missingSince`, keep
  `storageMode` as specified below, and emit Library/Playlist refreshes.
- Restore never changes Playlist snapshots; Tombstones simply become active.

### Candidate resolution by storage mode

1. **Managed copy**
   - Check the stored managed-copy URL (`storageMode.managedCopy`) first.
     Because delete preserves it, this normally succeeds immediately.
   - If that file is missing/unreadable, check `sourcePath` (original source, if
     it still exists and matches hash).
   - Then search configured Source Folder(s) recursively for audio files with
     matching hash (efficient off-main scan, same FileIdentity hashing).
   - If found in a Source Folder: copy it back into the managed Library using
     atomic temp-copy/rename and verify the resulting hash, then update the
     Track's managed copy location and set present. The original source file is
     untouched.
   - If none found: return `.needsLocate(fileMissingOrUnreadable)`.

2. **Reference in place**
   - Check the stored reference URL first.
   - If missing/moved, search configured Source Folder(s) recursively for a
     file with matching hash (including the original directory if it is still
     configured).
   - If found: update `sourcePath` to that file and set present, keeping
     `storageMode = .reference(foundURL)`. Do not copy into the Library and do
     not change mode to managed copy.
   - If none found: return `.needsLocate(fileMissingOrUnreadable)`.

3. **Locate fallback**
   - Open a file picker filtered to supported audio. If the user chooses a file:
     - Hash must equal `contentSHA256`; otherwise return `.contentMismatch` and
       leave the Track deleted (no partial state).
     - For managed-copy Tracks, explicitly offer the managed mode: copy into the
       Library, verify, update location, set present.
     - For Reference Tracks, keep reference mode by default: point
       `sourcePath` at the chosen file, set present. Do not silently switch a
       Reference to a managed copy. If the user wants to copy it, that is a
       separate explicit storage-mode action, not part of Restore.
   - Cancel leaves status `deleted` and nothing changed.
   - If the chosen file has different content, show `.contentMismatch` with an
     option to **Import as New Track** (leaves the old Track deleted, creates a
     new Track ID with the new file/content). This guarantees the user's file
     is not blocked from import just because an old deleted row has another
     hash.

### Outcomes

`TrackRestoreResult`-equivalent, exact naming implementation-defined:

- `.restored(track)`
- `.needsLocate(reason)` (missing/unreadable)
- `.contentMismatch` (Locate chosen file differs)
- `.failed(reason)` (I/O/copy/DB failure; status remains deleted)

All failures are non-destructive: previous retained files stay untouched.

## Source Folder scanning policy

Update scan prefilter/import policy to make forbidden transitions explicit:

- Present content hash: skip (existing duplicate suppression).
- Deleted content hash: skip and remember processed stamp/cache so scans do not
  repeatedly hash it. Never import/revive it during source-folder scanning.
- Missing content hash: may still revisit and auto-revive if matching file is
  found, because missing is not an explicit deletion.
- Race safety: even if a Track changes to `deleted` between prefilter and
  import, Source Folder import path must not revive deleted Tracks. The
  importer/scan call must carry an explicit policy (e.g. `reviveDeleted: false`
  for scans, `true` only for explicit user import paths), so the decision is
  enforced at the import boundary, not only in prefilter.
- Re-adding/removing Source Folders does not restore deleted Tracks.
- If deleted content's source file changes to a new hash, the new file is
  different content and may import as a new Track; the deleted Track remains
  deleted and restorable only with the old content.

## Explicit import, drag/drop and downloads

These are explicit user actions, unlike background folder watching:

- **File → Import Audio Files / Import as References**, dragging files onto
  Library, and dropping onto a Library Folder: if content hash matches an
  existing deleted Track, revive that same Track ID (preserve metadata/Segments/
  Cues/Edits/folder) using the explicitly selected mode (Copy or Reference).
  Show the existing duplicate/notice affordance so the result is not silent.
- **Download Audio**: a downloaded file is the result of an explicit user
  request. After download completes and its hash is known, route it through the
  explicit import/revive path for the destination Source Folder's mode rather
  than letting background suppression hide it:
  - match present -> normal duplicate handling / no duplicate;
  - match deleted -> revive same Track ID using Source Folder mode;
  - new -> import normally.
  Then scans continue to skip existing present content. This avoids a
  downloaded file becoming invisible because it matches a deleted Track.
- Explicit manual import can switch storage mode only because the user chose
  Copy vs Reference in the import gesture. Automatic Restore never switches
  Reference to Copy.

## Source Folder removal

- Remove config + clear scan caches; do not move/trash audio files.
- Soft-delete Tracks whose original `sourcePath` is inside the removed folder
  and not inside another remaining Source Folder, as today, but without file
  moves.
- Reference files remain where they were; managed copies remain in Library Audio.
- Playlist entries remain Tombstones.
- Restoring after folder removal works from the stored file path even though the
  folder is no longer configured. If the file also moved, Restore falls back to
  Locate (no configured folder to search).

## Edge-case matrix

| Case | Behavior | Recoverable path |
|---|---|---|
| Delete managed-copy Track | Soft delete; managed copy stays in Library Audio | Restore finds copy immediately |
| Delete Reference Track | Soft delete; source file untouched | Restore reconnects same path |
| Reference file moved within configured Source Folder | Restore scans folders by hash, updates reference URL | Automatic Restore |
| Reference file moved outside configured folders | `.needsLocate`; Track remains deleted | Locate matching file |
| Reference file renamed on disk at same directory | Source folder search finds hash | Automatic Restore |
| Audio file externally deleted | `.needsLocate`; Track remains deleted; metadata/tombstones preserved | Locate / re-import same content |
| File content edited/replaced on disk (new hash) | Old Track cannot restore; old row stays deleted; new content can import as a new Track | Import as new Track; old Track remains until original content supplied |
| Managed copy unexpectedly missing | Search original source path then Source Folders; recopy and verify | Automatic or Locate copy |
| Locate chooses wrong/different file | `.contentMismatch`, no status change | Retry Locate or Import as New Track |
| Delete during Source Folder scan | Scan policy refuses `deleted -> present` at import boundary | Restore explicitly later |
| Source Folder re-added after deletion | Scan suppresses deleted hashes | Restore explicitly |
| Download matches deleted content | Explicit download path revives same Track ID (does not hide file) | Automatic revive from download, or Restore if file retained |
| Delete then remove Source Folder | Soft delete retained; folder config removed; audio stays | Restore by path/Locate |
| Crash mid-delete | Delete is single status update; no file move to half-complete | Reopen: status deleted; file intact |
| Crash/failure mid-restore copy | Temp copy cleaned up; DB remains deleted | Retry Restore; original source untouched |
| Restore with Playlists using Track | Same Track ID flips present; Tombstones become active; Cues/Edits preserved | Automatic after restore |
| Track in Library Folder | Folder assignment preserved; Deleted view can still show/filter | Restore retains folder |
| Analysis/BPM/waveform/segments exist | Keyed by content hash/Track ID, untouched by delete | Restore reuses without reanalysis |
| Multiple Playlists/entries reference Track | All become tombstones on delete; all reactivate on restore | No snapshot edits |
| Existing deleted Track from old version (copy previously trashed) | Managed copy missing | Restore searches source/source folders, else Locate; no new duplicate |
| Live session active | UI does not expose Library while Live is active; restore/delete unavailable during Live | Resume after exiting Live |
| Unsupported/corrupt file during Locate | Reject with reason; status remains deleted | Choose another file |

## Data / schema

No new user-visible fields are required for the first pass; existing
`status`, `deleted_at`, `missing_since`, `storage_mode`, `source_path`,
`file_rel_path` and unique `content_sha256` suffice. If `deleted_at` is null on
an old deleted row, set/display a fallback date without changing identity.
A future explicit "Remove Permanently" may add a purge timestamp, but no
irreversible purge is part of this design.

## Acceptance criteria

1. Deleting any Track never moves or deletes its audio file (managed or
   reference) and never deletes its metadata/Segments/Cues/Edits/analysis.
2. Deleted Tracks are visible in a Deleted filter with a Restore action.
3. Restoring a Reference Track keeps Reference mode and does not copy audio
   into the Library; moved references inside Source Folders are found by hash.
4. Restoring a managed-copy Track reconnects its retained copy; if missing,
   restores by copying from original source/source folders or Locate.
5. No Source Folder scan, Scan Now, app launch, or source-folder re-add revives
   a deleted Track; scans remain race-safe against concurrent deletion.
6. Explicit import/drop and completed downloads matching deleted content revive
   the same Track ID rather than creating duplicates or hiding the file.
7. Restore failures never corrupt state or files; every failure leaves the Track
   deleted with a clear next action.
8. Playlist Tombstones reactivate automatically on restore with all
   presentation/Cues/Edits intact.

## Test plan

- Track lifecycle state machine tests for every allowed/forbidden transition.
- Soft delete: managed copy file still exists; reference file untouched;
  metadata/Segments/Cues/Edits/analysis still present; Playlist snapshots
  unchanged.
- Restore: managed copy instant; managed copy missing -> source path/source
  folder recopy; reference same path; reference moved inside configured folder;
  reference outside -> `needsLocate`; Locate wrong hash -> mismatch/no change;
  Locate right hash -> reference stays reference; managed Locate recopy.
- Source Folder: deleted hash suppressed across scanNow, periodic scan,
  re-add folder; race check with delete-before-import policy; missing Track still
  auto-revives.
- Deleted view VM/filter tests: active lists exclude deleted; Deleted filter
  includes; restore/delete callbacks refresh library and playlists.
- Explicit import/drop/download revive same ID with chosen mode and preserve
  metadata.
- Crash/failure simulation for recopy cleanup; idempotent restore/delete.
- Old-state fixture: deleted Track whose managed copy no longer exists enters
  Locate path without losing row/metadata.
