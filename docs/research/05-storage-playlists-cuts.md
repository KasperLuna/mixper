# 05 — Storage, playlists, and in-playlist cuts (macOS local-first)

Scope: how audio files and app data are stored; how playlists/classes and non-destructive cuts are modeled; how analysis metadata stays consistent. Offline-only. Labels: **[F]** verified fact w/ source, **[I]** inference, **[U]** unknown — needs grill.

---

## 1. Copy-vs-reference: app-managed library vs originals in place

### Platform constraints [F]

- A sandboxed app gets a container in `~/Library/Containers` with full read/write; everything else needs entitlement or user grant. Sources: [Apple: Accessing files from the macOS App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox).
- Reaching files outside the container uses: user-selected read-only/read-write entitlement via `NSOpenPanel`/`fileImporter`, or **standard-folder capabilities** (Music, Movies, Photos) to avoid per-file consent.
- Persisting access across launches requires a **security-scoped bookmark**: `bookmarkData(options: .withSecurityScope …)` then on relaunch `URL(resolvingBookmarkData:…)` + `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`. Sources: [bookmarkData](https://developer.apple.com/documentation/foundation/nsurl/bookmarkdata(options:includingresourcevaluesforkeys:relativeto:)), [startAccessing](https://developer.apple.com/documentation/foundation/nsurl/startaccessingsecurityscopedresource()).
- Bookmarks survive **move/rename on the same volume** ("if the volume format … supports doing so"). They do **not** survive delete, unmount, or a move to another Mac: an **app-scoped bookmark fails to resolve if the caller lacks the same code signing identity**. [F] same source.
- A stale bookmark (`bookmarkDataIsStale == true`) must be recreated and re-stored. [F] same source.
- Bookmark access is a kernel resource; failing to balance start/stop **leaks** it and eventually blocks all sandbox extension. [F] `startAccessingSecurityScopedResource` warning.

### Tradeoffs

| | Copy into app library | Reference in place |
|---|---|---|
| File moved/deleted | App owns copy; safe | Broken; must reconcile |
| External drive | Copy works offline after import | Fails unless drive mounted |
| "My Music folder" expectation | Duplicate disk usage; user must understand | Meaningful to user; no duplication |
| Backup (Time Machine) | Library folder backed up as part of app data (inference for container location) [I] | Files backed up only if user backs that folder |
| Move to a new Mac | Copy the library folder (or restore from backup); self-contained [I] | Security-scoped bookmarks do **not** transfer; require re-grant [F] |
| DRM / streaming items | Cannot copy (no file access) | Same — unplayable anyway |
| Disk usage for large libs | ~2× | 1× |

- **[I]** Recommend: **copy-on-import into an app-managed library by default**, with an optional "reference in place" mode for users who insist. A live-class tool cannot tolerate a missing file mid-class; copying removes the largest failure mode. The `Music` folder entitlement can still be offered as an import source.
- **[I]** Store audio under the app's Application Support (not a temp/container cache) so Time Machine and normal backups include it. Keep a single library root the user can relocate and back up as one unit.
- **[I]** If referencing: store bookmark + last-known path + content hash; background revalidate on launch; never rely on a bookmark alone.

**[U]** Distribution channel: Mac App Store (sandbox mandatory) vs Developer ID/notarized (sandbox optional). Determines whether bookmarks/entitlements are required at all.

---

## 2. Storage engine options

### SQLite [F]
Sources: [WAL](https://www.sqlite.org/wal.html), [PRAGMA](https://www.sqlite.org/pragma.html#pragma_integrity_check).

- ACID, single-file DB; cross-platform, stable file format.
- WAL mode: readers don't block writers; one writer at a time; WAL needs **same host, no network FS**; `-wal` + `-shm` files must travel with the DB or commits may be lost/corrupted.
- `PRAGMA journal_mode=WAL` is persistent; auto-checkpoint at ~1000 pages; long readers can starve checkpointing.
- Recovery: `PRAGMA integrity_check` (full) / `quick_check` (fast); `PRAGMA foreign_key_check`.
- Version note: WAL-reset corruption bug in 3.7.0–3.51.2, fixed 3.51.3 (2026-03-13). Rare (two connections racing checkpoint+write), but real — argues for pinning a patched SQLite rather than trusting whatever the OS ships.
- Consistent backup: `VACUUM INTO 'file'` or the online backup API produce a clean single file usable even while live. (Cite: SQLite backup/VACUUM docs.) [F]
- macOS-only sync pragma: `PRAGMA fullfsync` uses `F_FULLFSYNC` (real hardware flush). [F] pragma docs.

### Core Data over SQLite [F]
Sources: [Core Data](https://developer.apple.com/documentation/coredata), [lightweight migration](https://developer.apple.com/documentation/coredata/migrating-your-data-model-automatically).

- macOS 10.4+; the mature Apple object graph + persistent store (SQLite store type).
- Migration: lightweight (inferred) for add/remove/rename/optionality; staged; manual for the rest. Renames via renaming identifiers.
- Undo/redo, background contexts, persistent history, CloudKit mirroring (unused here).
- More ceremony; Objective-C heritage; Swift-friendly via `NSManagedObject` subclasses.

### SwiftData [F]
Source: [SwiftData](https://developer.apple.com/documentation/swiftdata).

- macOS 14+; built on Core Data's persistence ("uses Core Data as its underlying storage mechanism" — `DefaultStore`); macros `@Model`, `@Query`; `ModelContext`; undo manager; history tracking; concurrency support.
- **macOS 14 floor** excludes older Macs the instructor might use. [F availability]
- Migration story inherits Core Data; SwiftData-specific schema evolution tooling is younger/less battle-tested. [I]

### GRDB.swift [F]
Source: [GRDB README](https://github.com/groue/GRDB.swift) (v7.12.1, macOS 10.15+).

- SQLite toolkit: `DatabaseQueue` (serial) / `DatabasePool` (concurrent, WAL), typed records, query interface, **migrations**, **DatabaseObservation**, SQLCipher encryption, online **backup**, interrupt.
- Can link a **custom SQLite build** (important: pin the patched 3.51.3+ to avoid the WAL-reset bug, and fix a stable engine across macOS versions).
- Lower-level but explicit: you own the schema and the migration order. [I]

### SQLite.swift
- Thin Swift wrapper; weaker observation/migration/backup tooling than GRDB. [I]

### Plain files + JSON
- Simple, diffable, human-readable; but: rewriting a large JSON on every edit is O(n), no query/index, partial-write risk unless atomic `rename` + fsync, no multi-writer concurrency, no partial recovery. Good for **export/manifest**, bad as the primary live store. [I]

### Recommendation [I]
**GRDB over SQLite, WAL mode on `DatabasePool`, pinned custom SQLite ≥ 3.51.3.** Reasons: explicit schema + ordered migrations (deterministic upgrades), read/write concurrency for analysis-in-background + UI + playback, single-file portable DB, `integrity_check` + backup/VACUUM INTO for recovery, no OS-version floor beyond macOS 10.15, and freedom to pin the engine. SwiftData only if the target is macOS 14+ and SwiftUI-first ergonomics outweigh determinism; the reliability brief argues otherwise.

- Concurrency: one writer connection; readers on pool. Analysis writes analysis rows only; UI reads; playback reads. Wrap multi-row edits (reorder, cut edit) in one transaction. [I]
- Backup: on quit/idle run checkpoint, then `VACUUM INTO` snapshot to `Backups/` with rotation; also offer "export whole library" = DB snapshot + audio folder. [I]
- Corruption drill: on open, `quick_check`; on failure, restore latest snapshot, then run `integrity_check` on next launch; surface a recovery UI, never silently continue. [I]

---

## 3. Playlist model

- **[I] Ordering**: integer `position`, `UNIQUE(playlist_id, position)`. Reorder → rewrite positions inside one transaction (playlists are tens of rows; cost trivial, no fractional-index edge cases). Avoid float order keys.
- **[I] Duplicates**: allowed and first-class. A playlist item is its own entity (`playlist_item.id`), so the same track may appear multiple times, each with its own cut and transition.
- **[I] Folders vs tags**: support both. Folders = single-parent hierarchy (e.g., "Monday 6pm", "Substitute"). Tags = many-to-many cross-cut ("warmup", "core", "cooldown", "HIIT"). Neither replaces playlists.
- **[I] Class templates**: `playlist.kind = 'class' | 'template'`. "Instantiate" copies template items (snapshot) into a new class playlist and records `template_id` for provenance. Editing a class must not mutate the template, and vice versa. Optionally a "linked template" mode later — default snapshot.
- **[I] Versioning/undo**: append-only change log (see `edit_event`) + per-entity `version` counter for optimistic concurrency. UI undo = replay inverse ops (in-memory stack) AND durable change log for crash recovery / "history" panel. Non-destructive cuts make most edits cheap to reverse.
- **Sharing/export**:
  - **M3U/M3U8** [F lineage: RFC 8216 §4 derives from the M3U format and defines `.m3u`/`.m3u8`, UTF-8, `#EXTM3U`, `#EXTINF`; URL: [RFC 8216](https://www.rfc-editor.org/rfc/rfc8216)]. Plain M3U is a de-facto format with no IANA registration [I]. Export **relative paths** so a bundle is portable; M3U cannot carry cuts/fades — export only placement + order + (optional) per-track gain. [I]
  - **Proprietary bundle**: a folder/zip with `manifest.json` (schema version, playlists, items, cuts, transitions, gain) + optional copied audio. This is the lossless sharing/recovery format. [I]
  - **Import from Apple Music** [F/U]: MusicKit talks to the **Apple Music API, a web service** ([MusicKit](https://developer.apple.com/documentation/musickit), [MusicLibrary](https://developer.apple.com/documentation/musickit/musiclibrary)); requires `NSAppleMusicUsageDescription`, user authorization, and (for catalog) an Apple Music subscription. It can **create/add library playlists** but does **not** expose raw audio files or DRM-free paths. **Offline-first means MusicKit import is out of scope for the live app** — it needs network. [I]
  - **[U]** Whether the modern Music.app still emits `iTunes Library.xml` / `Music Library.xml` on all current macOS versions (historically yes). If it does, a one-time offline XML import is the most reliable Apple-Music path: read track paths + playlist order, then import local files. Must verify per OS version. [U]
  - **[U]** Whether library-only (non-catalog, non-DRM local) songs appear to MusicKit library requests at all on macOS. Verify before promising any MusicKit import.

---

## 4. Cuts model (in-playlist, non-destructive)

- **[I] Model as virtual, non-destructive edits**: store offsets + fades; never re-encode originals. Playback applies ranges/fades at render time via AVAudioEngine (or AVPlayer time ranges + mixer).
- **Precision** [F/inference]: AVFoundation works in **sample frames** (`AVAudioFramePosition`) at the file's `sampleRate`. Store offsets and fade lengths **in samples** (Int64) plus the sample rate on the track; derive seconds for UI. This is exact and avoids float drift. [I] for the storage choice; the sample-frame domain is [F] AVFoundation.
- **Per-playlist-instance cuts**: a `cut` belongs to a `track`; a `playlist_item` references a `cut_id`. Different items/playlists can reference the **same cut** or **different cuts of the same track**. Item may also hold an inline override (`start/end/fades` nullable columns on `playlist_item`) for one-off tweaks without spawning a new shared cut. [I]
- **Crossfade into next**: store on the *earlier* item as `transition_out_*` (duration + curve). Playback overlaps the next item's start; requires the next item resolved at schedule time. Keep crossfade length ≤ min(remaining fade-out region, next fade-in region); validate on save. [I]
- **Fades**: `in/out duration` in samples + `curve ∈ {linear, equal_power, s_curve}` (equal-power for crossfades to avoid dip). [I]
- **Undo**: versioned cuts + change log; edits are rows, so undo is cheap and lossless. [I]
- **Waveform peaks** [I]: generate on ingest (async), cache multi-resolution min/max:
  - e.g. 10 peaks/s (overview) and 100 peaks/s (zoom) per channel, `Int8` min/max pairs.
  - Rough storage: 100 pps × 2 ch × 2 B × 300 s ≈ 120 KB/song; 10 pps ≈ 12 KB. Acceptable; BLOB in SQLite or sidecar files keyed by content hash.
  - Regenerate only when content hash changes. Render peaks before enabling the cut UI; show progress.
- **Rendered edits** (bake to file): only on explicit "export/bounce", never for normal use — heavy, lossy, and destroys the undo/instance model. [I]

---

## 5. Analysis metadata (BPM/loudness) — separate from file tags

- **[I]** Never write analysis into the audio file's tags: originals may be read-only/DRM, and mutating user files is a data-loss risk. Keep a **derived-analysis table** joined to the track.
- Invalidation: store the **content hash used at analysis time**; if current hash ≠ stored hash, results are stale and must be recomputed. Also key on `analyzer_version` + parameters (BPM range, window) so algorithm changes invalidate cleanly.
- **Identity**: canonical key is **content SHA-256** (`CryptoKit` `SHA256`, [docs](https://developer.apple.com/documentation/cryptokit/sha256)) [F API]. Path is a hint. Size+mtime+inode are fast pre-checks only — not identity. [I]
- Move detection: if path missing, look for a file with same size and content hash in the library/known roots; if found, update path, keep identity. [I]
- Missing-file reconciliation [I]: mark `track.status='missing'`, `missing_since`, keep all cuts/analysis; background scan + "relink by hash" prompt. Never delete rows on a missing file; let the user relink or purge explicitly.

---

## 6. Proposed schema (fields only)

Conventions: TEXT UUIDs for ids; times as INTEGER unix seconds; durations/offsets in **samples** with `sample_rate` on the track; money-free; all `*_at` INTEGER. Add `created_at`/`updated_at` on mutable tables.

**library_setting** — `key TEXT PK`, `value TEXT`

**track** (library file identity)
- `id TEXT PK`
- `content_sha256 TEXT UNIQUE` (nullable until hashed)
- `file_rel_path TEXT` (relative to library root; app-managed copy)
- `source_bookmark BLOB` (security-scoped; only if referencing mode)
- `original_path_hint TEXT`
- `file_size_bytes INTEGER`
- `format TEXT`, `codec TEXT`
- `sample_rate INTEGER`, `channels INTEGER`
- `duration_samples INTEGER`, `duration_seconds REAL` (derived)
- `title TEXT`, `artist TEXT`, `album TEXT`, `genre TEXT`
- `tag_bpm REAL`, `tag_loudness_lufs REAL` (from file tags, read-only cache)
- `status TEXT` (`ok|missing|moved|corrupt`)
- `missing_since INTEGER NULL`
- `imported_at INTEGER`

**audio_analysis** (derived; separate from tags)
- `track_id TEXT FK`
- `analyzer_version TEXT`
- `params_hash TEXT`
- `bpm REAL`, `bpm_confidence REAL`
- `integrated_lufs REAL`, `true_peak_dbtp REAL`, `loudness_range_lu REAL`
- `file_sha256_at_analysis TEXT`
- `analyzed_at INTEGER`
- PK `(track_id, analyzer_version, params_hash)`

**waveform_peaks**
- `track_id TEXT FK`
- `resolution_ppsin INTEGER` (peaks per second)
- `channels INTEGER`, `encoding TEXT`
- `data BLOB` (or `sidecar_path TEXT`)
- `generated_from_sha256 TEXT`
- PK `(track_id, resolution_ppsin)`

**playlist**
- `id TEXT PK`
- `kind TEXT` (`class|template`)
- `name TEXT`, `notes TEXT`
- `template_id TEXT NULL FK → playlist` (provenance)
- `version INTEGER`
- `created_at`, `updated_at`

**playlist_item** (ordering + per-instance cut + transition)
- `id TEXT PK`
- `playlist_id TEXT FK`
- `track_id TEXT FK`
- `position INTEGER` (UNIQUE with playlist_id)
- `cut_id TEXT NULL FK → cut`
- `inline_start_sample INTEGER NULL`, `inline_end_sample INTEGER NULL` (one-off override)
- `inline_fade_in_samples INTEGER NULL`, `inline_fade_out_samples INTEGER NULL`
- `transition_out_samples INTEGER NULL` (crossfade into next)
- `transition_curve TEXT NULL`
- `gain_override_db REAL NULL`
- `added_at INTEGER`
- INDEX `(playlist_id, position)`

**cut** (reusable per-track virtual cut)
- `id TEXT PK`
- `track_id TEXT FK`
- `start_sample INTEGER`, `end_sample INTEGER`
- `fade_in_samples INTEGER`, `fade_in_curve TEXT`
- `fade_out_samples INTEGER`, `fade_out_curve TEXT`
- `derived_from_cut_id TEXT NULL FK → cut` (undo lineage)
- `version INTEGER`
- `created_at`, `updated_at`
- CHECK `0 <= start_sample < end_sample <= track.duration_samples`

**playlist_folder** — `id TEXT PK`, `name TEXT`, `parent_id TEXT NULL FK`

**playlist_in_folder** — `playlist_id TEXT FK`, `folder_id TEXT FK`, PK `(playlist_id, folder_id)`

**tag** — `id TEXT PK`, `name TEXT UNIQUE`

**playlist_tag** — `playlist_id TEXT FK`, `tag_id TEXT FK`, PK `(playlist_id, tag_id)`

**edit_event** (durable undo/versioning/audit)
- `seq INTEGER PK AUTOINCREMENT`
- `entity_type TEXT`, `entity_id TEXT`
- `op TEXT` (`insert|update|delete`)
- `before_json TEXT NULL`, `after_json TEXT NULL`
- `at INTEGER`

**import_source** (provenance of imported playlists/tracks)
- `id TEXT PK`
- `kind TEXT` (`folder_scan|m3u|bundle|apple_music_xml|musickit`)
- `ref TEXT` (path/URL/id)
- `imported_at INTEGER`

---

## 7. Decisions this domain forces

1. Sandbox/distribution: MAS (sandbox, bookmarks required) vs Developer ID (looser file access). Drives §1.
2. Copy vs reference default: recommend **copy-on-import**; decide explicit opt-in for reference-in-place.
3. Engine: **GRDB + pinned SQLite ≥ 3.51.3, WAL**; or SwiftData if macOS 14+ floor is acceptable.
4. Cuts are **virtual/sample-accurate**, never re-encoded in normal use; rendered only on export.
5. Library location = Application Support (backed up), single relocatable root.
6. Apple Music import: **deferred / offline-only path only**; MusicKit is a network web service.

## 8. Risks

- **Missing files mid-class** if referencing in place; external-drive unmount; bookmark breakage cross-Mac (app-scoped bookmarks fail different code-signing identity).
- **WAL-reset bug** on unpatched SQLite; also `-wal`/`-shm` corruption if DB is copied while open → use `VACUUM INTO`/backup API, never raw file copy.
- **SwiftData macOS 14 floor** and younger migration tooling vs reliability priority.
- **MusicKit offline impossibility**; unknown library/local-file coverage; DRM files unplayable by any app.
- **Content-hash cost** on large libraries (full-file SHA-256) — do async, cache, and use size+mtime as a fast gate.
- **Cut boundary correctness**: crossfade longer than available audio → clicks/clipping; validate `transition_out ≤ next remaining`, clamp.
- **Undo semantics** across instances: editing a shared `cut` affects every item referencing it — decide "edit affects all vs fork-on-edit" explicitly (recommend fork-on-edit for a single item).
- **Waveform storage growth** at high resolution across a big library; cap resolution + prune old resolutions on hash change.

## 9. Open questions (grill-me)

1. Distribution: Mac App Store or direct/notarized? (Decides sandbox + bookmark complexity.)
2. Is the source library files-only, or does it include Apple Music catalog/DRM items? Can we require "files on disk"?
3. Approx library size and codecs (MP3/AAC/ALAC/FLAC/WAV/AIFF)? Drives hash cost and decode support.
4. Does "same song, different cuts in different playlists" need shared-cut editing (one change propagates) or always fork?
5. Crossfade semantics: fixed per-item duration, or auto to beat/phrase? Beat-aware crossfade changes the data model.
6. Undo scope: per-edit, per-session, or full history panel? How far back must it survive relaunch/crash?
7. Backup expectation: does the user expect Time Machine alone, or an in-app "Export Library" bundle (DB + audio) they can move to a new Mac?
8. Apple Music: is importing existing playlists a must-have at launch or a later convenience? If now, can we rely on the `Music Library.xml` export as the offline path?
9. Must the app support macOS < 14? (Rules out SwiftData.)
10. Waveform detail: do instructors need sample-level zoom (cut precision) or just coarse overview for cue points?

---

## Sources
- Apple, Accessing files from the macOS App Sandbox — https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- Apple, `bookmarkData(options:includingResourceValuesForKeys:relativeTo:)` — https://developer.apple.com/documentation/foundation/nsurl/bookmarkdata(options:includingresourcevaluesforkeys:relativeto:)
- Apple, `startAccessingSecurityScopedResource()` — https://developer.apple.com/documentation/foundation/nsurl/startaccessingsecurityscopedresource()
- Apple, Core Data — https://developer.apple.com/documentation/coredata
- Apple, Migrating your data model automatically — https://developer.apple.com/documentation/coredata/migrating-your-data-model-automatically
- Apple, SwiftData — https://developer.apple.com/documentation/swiftdata
- Apple, MusicKit — https://developer.apple.com/documentation/musickit
- Apple, MusicLibrary — https://developer.apple.com/documentation/musickit/musiclibrary
- Apple, CryptoKit SHA256 — https://developer.apple.com/documentation/cryptokit/sha256
- SQLite, Write-Ahead Logging — https://www.sqlite.org/wal.html
- SQLite, PRAGMA (integrity_check, fullfsync, journal_mode) — https://www.sqlite.org/pragma.html
- GRDB.swift README (v7.12.1) — https://github.com/groue/GRDB.swift
- IETF RFC 8216 (HLS: M3U/M3U8 lineage) — https://www.rfc-editor.org/rfc/rfc8216
