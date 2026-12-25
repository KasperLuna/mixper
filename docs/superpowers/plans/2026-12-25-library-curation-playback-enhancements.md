# Library Curation, Downloading, and Live Scrub Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement Track Library folders, comments, play counts, re-add copy prompt, Live scrub on hold, appearance selection, playlist search, and an explicit 320 kbps download flow.

**Architecture:** Incremental GRDB v6 schema adds `library_folder` and Track columns; repositories own queries and mutations; SwiftUI view models own prompt/search state; a `DownloadQueue` over an injectable `DownloadService` runs external downloader tools; `LiveViewModel` owns arm/scrub and completion callbacks.

**Tech Stack:** Swift 5 mode, SwiftUI, Combine, GRDB 7, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-25-library-curation-playback-enhancements-design.md`

## Global Constraints

- macOS 14 minimum, Swift 5 language mode.
- Schema v6 migrates incrementally from v5 (`LibraryStore.schemaVersion = 6`).
- Track play count clamps at 0; play count increments only on completed Effective playback in Live.
- Re-add copies subtitle, brief, Cues only; never Joins, Edits, role, title override.
- Live scrub only within current entry Effective Time, respects Hard Cuts; skipped navigation never increments play count.
- Live always dark; app appearance System/Light/Dark.
- Downloads require explicit URL input; Spotify rejected; tests never touch network or processes.
- Run `swift test` before claiming completion.

## Review Focus

- Migration on an existing v5 database preserves existing Tracks with default comment/play count/folder.
- Deleting a Library Folder never deletes Tracks; they become unfiled.
- Re-add prompt never overwrites non-empty fields and same-playlist add warns without blocking.
- Live scrub at entry boundary/cuts does not jump entries or alter class clock; completed count fires once.
- Download failures/missing tools surface per-job without crashing or silently importing.

---

### Task 1: Schema v6, models, Library repository

**Files:**
- Modify: `FitnessPlaylistApp/Core/Storage/LibraryStore.swift`
- Modify: `FitnessPlaylistApp/Core/Storage/Models.swift`
- Modify: `FitnessPlaylistApp/Core/Storage/LibraryRepository.swift`
- Create: `FitnessPlaylistAppTests/LibraryCurationTests.swift`

**Interfaces:**
- Produces: `LibraryFolder { id: UUID; var name: String; var createdAt: Date }`
- Produces: `Track.comment: String = ""`, `Track.playCount: Int = 0`, `Track.folderID: UUID? = nil`
- Produces: `LibraryRepository.loadFolders() -> [LibraryFolder]`, `createFolder(name:) -> LibraryFolder`, `renameFolder(id:name:)`, `deleteFolder(id:)`, `assignFolder(trackIDs:folderID:)`, `updateComment(trackID:comment:)`, `setPlayCount(trackID:count:)`, `incrementPlayCount(trackID:)`

- [ ] Write failing `LibraryCurationTests` for folder CRUD, delete-unfiles, assignment, comment update, play count clamp/increment, and migration on reopened DB.
- [ ] Run `swift test --filter LibraryCurationTests`; expect missing API compile failure.
- [ ] Implement migration `v6_library_curation`, model fields, decoding, repository methods.
- [ ] Run tests; pass. Commit.

### Task 2: Playlist previous occurrences and copy-forward

**Files:**
- Modify: `FitnessPlaylistApp/Core/Storage/PlaylistRepository.swift`
- Create: `FitnessPlaylistAppTests/PlaylistReAddTests.swift`

**Interfaces:**
- Produces: `PreviousEntryOccurrence { id: UUID (entry); playlistID; playlistName; entryTitle: String; subtitle; brief; cues: [PlaylistCue] }`
- Produces: `previousOccurrences(forTrackID:excludingPlaylistID:) -> [PreviousEntryOccurrence]`
- Produces: `entryExists(trackID:inPlaylistID:) -> Bool`
- Modifies: `appendMainTracks(trackIDs:playlistID:copies: [UUID: UUID] = [:])` where `copies` maps trackID → source entryID; copies subtitle/brief when target new, copies Cues with new IDs.

- [ ] Write failing tests: occurrences exclude target playlist, include cues; copy creates cues with new entry; joins/edits not copied; entryExists true.
- [ ] Run filter; expect failure.
- [ ] Implement SQL/query + copy logic; run tests; pass. Commit.

### Task 3: Track Inspector curation controls

**Files:**
- Modify: `FitnessPlaylistApp/Features/Library/TrackInspectorViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Library/TrackInspectorView.swift`
- Modify: `FitnessPlaylistAppTests/TrackInspectorViewModelTests.swift`

**Interfaces:**
- Produces on VM: `folders: [LibraryFolder]`, `updateComment(_:)`, `setPlayCount(_:)`, `resetPlayCount()`, `setFolder(_ folderID: UUID?)`.

- [ ] Write failing tests for comment persistence, count clamp/reset, folder assign/unassign.
- [ ] Run filter; fail.
- [ ] Implement VM reload/mutations and inspector sections (comment TextEditor, count field + Reset, folder Picker).
- [ ] Run tests; pass. Commit.

### Task 4: Library folders, search comment, playcount column

**Files:**
- Modify: `FitnessPlaylistApp/Features/Library/LibraryViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Library/LibraryView.swift`
- Create: `FitnessPlaylistAppTests/LibraryCurationViewModelTests.swift`

**Interfaces:**
- Produces: `LibraryFolderFilter { all, unfiled, folder(UUID) }`
- VM: `folders`, `folderFilter`, `createFolder/renameFolder/deleteFolder`, `assignTracks(_:to:)`, `assignSelection(to:)`.
- `visibleRows` applies folder filter and comment search; Library table adds Play count column.

- [ ] Write failing tests for folder filter, unfiled, comment search, assignment via VM.
- [ ] Implement VM + sidebar (All/Unfiled/folders, create/rename/delete confirm) + drop target on folder rows + count column + search placeholder.
- [ ] Run tests; pass. Commit.

### Task 5: Playlist catalog and in-Playlist search

**Files:**
- Modify: `FitnessPlaylistApp/Features/Playlists/PlaylistCatalogViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlists/PlaylistCatalogView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift`
- Modify: tests `PlaylistCatalogViewModelTests.swift`, `PlaylistWorkspaceViewModelTests.swift`

**Interfaces:**
- Catalog VM: `@Published var searchText`, `filteredCards`; card gains `trackTitles: [String]`.
- Workspace VM: `@Published var searchText`, `entryMatchesSearch(_:)`; `tracklistSections` filters when search active.

- [ ] Write failing tests for catalog title/track title matching and workspace matches across title/subtitle/brief/cues.
- [ ] Implement computed filters and toolbar search fields.
- [ ] Run tests; pass. Commit.

### Task 6: Re-add prompt coordinator and UI

**Files:**
- Create: `FitnessPlaylistApp/Core/Domain/ReAddCopyPlanner.swift`
- Create: `FitnessPlaylistApp/Features/Shared/ReAddCopyPromptView.swift`
- Modify: `LibraryViewModel.swift`, `PlaylistCatalogViewModel.swift`, `PlaylistWorkspaceViewModel.swift`, corresponding Views.
- Tests in `PlaylistReAddTests.swift`.

**Interfaces:**
- `ReAddCandidate { trackID; trackTitle; occurrences: [PreviousEntryOccurrence] }`
- `PendingReAddRequest { id; playlistID; trackIDs; candidates; alreadyInPlaylistTitles; role }`
- `ReAddCopyPlanner.makeRequest(...) -> PendingReAddRequest?`
- VMs expose `pendingReAdd` + `confirmReAdd(selections: [UUID: UUID])`/`cancelReAdd`; view sheet lists candidates with Picker + Skip, warning notice for already present.

- [ ] Write failing tests for candidate creation, same-playlist notice, skip no copies, chosen occurrence copy mapping.
- [ ] Implement planner + repo copy integration across add entry points and sheet.
- [ ] Run tests; pass. Commit.

### Task 7: Live scrub while armed

**Files:**
- Modify: `FitnessPlaylistApp/Features/Live/LiveTransport.swift`
- Modify: `FitnessPlaylistApp/Features/Live/LiveView.swift`
- Modify: `FitnessPlaylistAppTests/LiveTests.swift`

**Interfaces:**
- VM: `isScrubArmed`, `scrubHoldProgress`, `beginScrubHold()`, `continueScrubHold() -> Bool`, `endScrubHold()`, `scrub(toEffectiveFraction:) -> Bool`; `LiveViewState` includes scrub fields.
- View: `LiveScrubBar` overlay using hold-to-arm (0.6 s) and drag; release disarms.

- [ ] Write failing tests: not armed before 0.6 s; armed seeks within entry, respects Hard Cut mapping, does not change entry; paused stays paused; release/completion disarms.
- [ ] Implement VM scrub state/seeking (playing and held) + overlay.
- [ ] Run tests; pass. Commit.

### Task 8: Playcount increment on completed entries

**Files:**
- Modify: `FitnessPlaylistApp/Features/Live/LiveTransport.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Tests `LiveTests.swift` / `PlaylistRepositoryTests.swift`

**Interfaces:**
- `LiveViewModel.onTrackCompleted: ((UUID) -> Void)?`; called exactly once per completed entry; not called on next/jump/restart/held.
- Workspace wires callback to `repository.incrementPlayCount(trackID:)`.

- [ ] Write failing test: auto-advance increments previous entry once; final completion increments; next()/jump() do not; paused resume does not duplicate.
- [ ] Implement observed-entry tracking in tick/checkForEnd + wiring.
- [ ] Run tests; pass. Commit.

### Task 9: Appearance setting

**Files:**
- Create: `FitnessPlaylistApp/App/AppAppearance.swift`
- Modify: `FitnessPlaylistApp/App/FitnessPlaylistApp.swift`
- Modify: `FitnessPlaylistApp/Features/Start/StartPageView.swift`
- Create: `FitnessPlaylistAppTests/AppAppearanceTests.swift`

**Interfaces:**
- `enum AppAppearance: String, CaseIterable, Identifiable { system, light, dark }` with `colorScheme: ColorScheme?`; `AppStorage` key `appAppearance`; app root applies `.preferredColorScheme`; app menu + Start Page picker.

- [ ] Write failing mapping tests.
- [ ] Implement enum/menu/start picker/root modifier; keep Live dark.
- [ ] Run tests; pass. Commit.

### Task 10: Download service, queue, and sheet

**Files:**
- Create: `FitnessPlaylistApp/Core/Downloads/DownloadService.swift`
- Create: `FitnessPlaylistApp/Core/Downloads/DownloadQueue.swift`
- Create: `FitnessPlaylistApp/Features/Library/DownloadSheet.swift`
- Modify: `LibraryViewModel.swift`, `LibraryView.swift`, `AnalysisQueuePopover.swift`
- Create: `FitnessPlaylistAppTests/DownloadTests.swift`

**Interfaces:**
- `DownloadRequest { url; destinationFolder; bitrateKbps = 320 }`
- `DownloadService { download(_:) async throws -> URL }`
- `MediaDownloadService` validates hosts (YouTube/SoundCloud allowed, Spotify unsupported), locates `yt-dlp`/`ffmpeg`, runs yt-dlp with 320k MP3 args via injectable tool runner/locator.
- `DownloadQueue` publishes `DownloadJob` list, sequential `enqueue`/`run`.
- VM `startDownload(urlsText:folderID:) -> String?`; UI sheet + Analysis Queue downloads section; on completion scansSourceFolder.

- [ ] Write failing tests for URL validation/Spotify rejection/missing tool/args include 320K and destination/queue ordering + failure state.
- [ ] Implement service, queue, VM integration, sheet + popover rows.
- [ ] Run tests; pass. Commit.

### Task 11: Verification and docs

- [ ] Run `swift test` full suite; fix failures.
- [ ] Confirm `docs/research/07-mediahuman-download-curation.md` exists.
- [ ] Update README schema version/summary and CONTEXT terms if new domain terms are stable.
