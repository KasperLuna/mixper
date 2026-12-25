# Acceptance checklist — Fitness Playlist App redesign

**Status: AUTOMATED SUITE GREEN; MANUAL REDESIGN PASS, INSTRUCTOR SESSIONS, AND
REMAINING MAC SPIKES NOT YET EXECUTED.** Automated verification ran on macOS
27.0.1 / Xcode 27.3 on 2026-12-25: `swift test` and
`xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'`
→ 334 tests, 0 failures. ONNX Runtime 1.24.2 + BeatThis! `small0`/`final0` are
wired. No manual visual, gesture, or audible verification of the redesign has
been performed. The two instructor calibration sessions below have never
happened. **Do not claim acceptance until every box on this page is checked on
the Mac and both sessions are recorded.**

An acceptance "pass" requires all three parts:

1. Automated suite green (`FitnessPlaylistAppTests`, including `AppShellIntegrationTests` and `ExportTests`).
2. Manual redesign pass below (UX, Live safety, restore) on the Mac.
3. Session A — BPM ground truth on ≥30 of her real tracks meets the bars, and
   Session B — full classroom rehearsal on her Mac and PA.

---

## Part 1 — Automated suite (Mac step)

Run:

```bash
xcodegen generate
swift test
xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'
```

| Area | Representative suites / tests | Expected | Pass | Evidence |
|---|---|---|---|---|
| Persistence schema v5 | `StorageTests`, repository tests | v5 tables/columns/FKs; legacy tables gone | ☑ | 2026-12-25, Xcode 27.3 |
| Ingest + analysis + folders | `IngestTests`, `AnalysisQueueTests`, `SourceFolderTests` | named errors, dedupe, stall/retry, Live pause | ☑ | same run |
| Library + Inspector | `LibraryViewModelTests`, `TrackInspectorViewModelTests` | search/sort/filter, BPM lock, shared Segments | ☑ | same run |
| Playlist catalog | `PlaylistCatalogViewModelTests` | cards, covers, duration, actions, drops | ☑ | same run |
| Workspace + waveform | `PlaylistWorkspaceViewModelTests`, `Waveform*Tests`, `PlaylistTimingTests` | Edit preflight, Cues/Edits/Segments, joins, undo/redo | ☑ | same run |
| Preview + Live core | `EditPreviewControllerTests`, `LiveTraversalTests`, `LiveTests`, `RecoveryTests` | paused starts, hold/restore, effective timing, no autoplay | ☑ | same run |
| Export / backup | `ExportTests` | schema v5 manifest inventory, round-trip, tombstones | ☑ | same run |
| Shell integration | `AppShellIntegrationTests` | Library default, catalog→Edit/Back, import gating in Live, create→Edit, relaunch restore | ☑ | same run |
| Updater | `UpdaterTests` | checksum/signature, rollback, freeze, Live refusal | ☑ | same run |

Notes:
- The legacy v1 `AcceptanceTests` drills and Build/cue-sheet UI were removed in
  the v5 redesign; there is no `AcceptanceTests` target/file in this tree.
- Any red automated test is a bug in the owning surface, not something to patch
  inside a test.

### Manual redesign UX/audio checklist — NOT YET EXECUTED

Perform on the built Mac app. Do **not** tick these from automated tests alone.
These boxes are intentionally unchecked; no agent manual verification is claimed.

- ☐ **Cuts zebra**: In Edit Mode, a Hard Cut removes audio from preview/playback
  while the source waveform stays visible in place under a gray zebra mark;
  Restore removes the cut and restores the audio; cut range editor validates
  bounds/overlap.
- ☐ **Cue timestamps**: Point and range Cues show Source Time in Edit and
  cut-shifted Effective Time where played; Cues inside a Hard Cut are excluded
  and shown as in-cut; Live cue sheet shows cue timestamps/active cue/remaining.
- ☐ **Joins**: Crossfade, Fade out/in, and Hard cut joins are editable between
  ordered entries, render their labels, affect `PlaybackProgram`/class clocks,
  survive reopen/export, and Beat snap quantizes durations to stored beat-grid
  beats (falling back to the entered duration when no grid exists).
- ☐ **Auto Normalize**: Toggle is on by default, persists per Playlist, shows
  applied gain in Edit and Live, and switching it off removes automatic gain.
- ☐ **Tombstones**: Deleting a Track or removing its referenced file leaves
  Playlist Entries in place with snapshot title, position, Cues, Edits, and
  obvious “Unavailable” caution in Edit, catalog, preflight, and Live; Locate
  relinks; explicit remove works.
- ☐ **Waveform scrub**: Dragging/clicking the waveform moves the playhead and
  Edit preview; pending analysis shows the pending overlay and disables
  annotation actions; cut-aware seeking never lands inside a cut.
- ☐ **Source folders**: Add copy/reference Source Folder, Scan Now picks up new
  files, Remove keeps existing Tracks/source files, and no automatic imports
  start while Live is active.
- ☐ **Analysis popover**: Active/Queued/Failed/Completed counts and job rows
  update, failed jobs name their reason and offer Retry, manual BPM lock holds
  across reanalysis.
- ☐ **Drag import**: Dropping audio files on the Track Library imports with
  copy-on-import default and names non-audio/undecodable failures; dragging
  Library rows into Playlist catalog cards/workspace role sections adds Tracks
  to the expected Main/role.
- ☐ **Preflight / caution**: Partial unavailable Playlists list unavailable
  entries with Back to Edit and explicit “Continue Without Unavailable Tracks”;
  Continue enters Live paused with tombstones kept in the left tracklist marked
  Unavailable and a persistent caution banner; all-unavailable/empty blocks Live
  with only Back to Edit and creates no Live session.
- ☐ **Hold-to-edit**: Releasing the lock before 1.2 s stays Live; holding ≥1.2 s
  returns to Edit with the current logical entry selected, preview/waveform
  paused at current Source Time, and no audio.
- ☐ **Live safety / transport**: Live is locked (no edit/undo/redo affordances
  besides hold-to-edit), targets are ≥44 pt with labels/tooltips, hold
  Restart/Next fires only after 0.6 s and latches until release, Duck lowers
  only while pressed and restores on release even if playback becomes held,
  and Import/Update commands are disabled while Live is active.
- ☐ **Auto-follow**: Current entry scrolls to the top on entry change; manual
  trackpad/wheel scroll pauses follow; follow resumes and scrolls to the current
  entry after 8 s.
- ☐ **Output warning**: Wired badge names device/low latency; Bluetooth/AirPlay
  shows worded Wireless warning with device/latency; mid-play device change
  holds paused with alarm banner naming the new device and position and
  requires explicit Resume (the badge refreshes to the new device while held).
- ☐ **Live waveform**: Full-source read-only waveform shows Hard Cut zebra,
  Level spans/badges, Segments, and Cues; pending peaks shows pending; tombstone
  entries show Unavailable and never show another entry’s peaks.
- ☐ **Relaunch restore**: Kill/relaunch (or quit; not explicit Back) mid-Live
  restores paused with the restored hold alarm/banner and preserved logical
  position; zero audio before explicit Resume; explicit Back clears the saved
  session so a later launch opens on the Track Library tab; a launch whose
  reconciled source is missing opens Edit with the unavailable preflight and no
  Live session (never remaps to another entry); a fresh launch with no journal
  opens on the Track Library tab and never autoplays.
- ☐ **Completion**: End of program shows “Class complete” and stays terminal
  through hold-to-edit, edits, and Live re-entry without autoplay.
- ☐ **Edit↔Live round trip with cut edit**: Editing a Hard Cut in Edit and
  re-entering Live stays paused at preserved Effective Time with cut-shifted
  Source mapping and never autoplays.
- ☐ **Start Page / navigation / inspector**: Track Library is the default tab;
  Playlists tab shows catalog; New Playlist creates and opens Edit; Back from
  the workspace returns to the Playlists tab; Track Info opens from Library and
  workspace Tracklist; Show in Finder/Locate/Add Tracks work from both places.
- ☐ **Class-distance legibility / theme**: Live kiosk dark hierarchy is
  readable at class distance; current title/cue hero, next cue/song, class-left
  clock, output badge, and tracklist are legible; complete/ready/paused/restored
  banners render correctly.

---

## Part 2 — Session A: BPM ground truth (instructor + Mac)

**Goal:** prove the BPM detector on *her* real, ingested tracks.

**Prep**
1. ☐ Ingest her class files into a fresh library (copy-on-import default).
2. ☐ Let analysis finish (Track Library / Analysis popover shows measured values
   or placeholders clear).
3. ☐ Pick ≥30 representative tracks (tempos she actually uses; include a couple
   of half/double-time tracks on purpose).

**Steps**

| # | Action | Expected | Pass | Evidence |
|---|--------|----------|------|----------|
| A1 | In `docs/acceptance/labeled.csv`, enter `track_title` + true BPM for each track | ≥30 rows, `true_bpm` numeric | ☐ | |
| A2 | In the Track Library / Track Inspector, read each track's effective BPM, confidence, and octave-ambiguity flag into `docs/acceptance/observed.csv` (`track_title`, `app_bpm`, `app_confidence`, `octave_flagged`) | one observed row per labeled track, same title | ☐ | |
| A3 | Run `node docs/acceptance/measure-bpm.js` (from repo root; no deps) | script prints per-row table + bars; exit code 0 | ☐ | |
| A4 | Confirm bars | automatic ±2 BPM ≥ 90% **and** ≤1 ×2/÷2 correction ≥ 98% **and** silent octave errors = 0 | ☐ | |

**Bars (verbatim, enforced by the script's exit code):**
- ≥ 90% within ±2 BPM automatically
- ≥ 98% within ±2 BPM after at most one ×2/÷2 interaction
- 0 silent octave errors (app octave-off from truth and not flagged)

The script's one-click and silent-octave definitions are documented in its
header (`docs/acceptance/measure-bpm.js`). If a bar fails, the fix belongs in the
detector/Track Library UX, **not** in loosened thresholds. Record misses and the
resulting fixes in the Evidence column.

Script smoke-proof (synthetic, labelled EXAMPLE — inspect the math):
`docs/acceptance/example-*.csv` pass (exit 0); `example-fail-*.csv` fail
(exit 1) on both a low auto rate and a silent octave error.

---

## Part 3 — Session B: live rehearsal (her Mac + her PA/room)

Set up exactly as for class: same Mac, same output device chain, same
projector/TV mirroring, same room. Each drill: perform the action, compare to
expected, check the box, record what you saw.

### B1. PA / room loudness sanity
- ☐ Action: play a mix of quiet and loud ingested tracks back-to-back.
- ☐ Expected: loudness is even track-to-track (no audible jump); a deliberately
  true-peak-capped track is quieter, never louder/clipping.
- ☐ Action: compare the −16 LUFS default against the room.
- ☐ Expected: comfortable, not thin; retune only by **spec amendment**, never by
  an ad-hoc setting. Record the measured level and room impression.
- Pass ☐  Evidence: ______________________________

### B2. Wired + one wireless warning check
- ☐ Action: run wired output. Expected: device name + latency class shown.
- ☐ Action: switch to one wireless device (Bluetooth or AirPlay). Expected: the
  app **warns** with device + latency class and is **not blocked**; cueing over
  wireless is not promised. Record the observed latency class.
- Pass ☐  Evidence: ______________________________

### B3. Viewing-distance legibility
- ☐ Action: stand at class viewing distance with the mirror/projector on.
- ☐ Expected: current title/cue hero, next cue/song, countdown timers, and
  state banner are all readable; transport targets are large enough to hit.
- Pass ☐  Evidence: ______________________________

### B4. Device-switch drill
- ☐ Action: mid-play, switch output device.
- ☐ Expected: stop, hold **paused**, banner names the device/position; **zero
  audio** until an explicit play press.
- Pass ☐  Evidence: ______________________________

### B5. Sleep/wake drill
- ☐ Action: mid-play, put the Mac to sleep; wake it.
- ☐ Expected: hold paused at the last position, banner shown, no audio before
  play; position loss ≤ 1 s.
- Pass ☐  Evidence: ______________________________

### B6. Crash drill (`kill -9`, real subprocess)
- ☐ Action: mid-play, `kill -9 <FitnessPlaylistApp pid>`; relaunch the app.
- ☐ Expected: restored paused at the last journaled logical position (≤ 1 s
  loss), restored hold banner shown, **zero audio** before an explicit play
  press.
- Pass ☐  Evidence (pid, position before/after): ______________________________

### B7. Go Live preflight drill
- ☐ Action: make a Playlist partially unavailable (delete a Track or remove a
  reference file) and also test an all-unavailable/empty Playlist.
- ☐ Expected: partial lists unavailable entries and waits for explicit
  “Continue Without Unavailable Tracks” (Back to Edit changes nothing); continue
  enters Live paused with tombstones still listed/cautioned and no autoplay;
  all-unavailable/empty blocks Live with only Back to Edit.
- Pass ☐  Evidence: ______________________________

### Session B gate

> **No class-critical use before ALL boxes above pass** (Parts 1, 2, 3 and the
> manual redesign checklist).

Signed: ____________________  Date: __________  Mac/OS: __________  PA/room: __________

---

## Part 4 — Deferred-verification roll-up (Mac-step items)

Tick each after verifying on the Mac. These are named doubts carried from the
task reviews; none are proven by automated tests alone.

- ☑ Full test run: whole `FitnessPlaylistAppTests` suite green on Mac under both
  `swift test` and `xcodebuild test` (334 tests, 0 failures each, 2026-12-25).
- ☑ ONNX Runtime wiring spike: ONNX Runtime 1.24.2 (arm64) + bundled
  `small0`/`final0`/`logmel` models (hashes in
  `FitnessPlaylistApp/Resources/Models/SHA256SUMS`); synthetic 120 BPM clicks
  pass both models, and a real 2:48 stereo FLAC (`Jetta`) analyzed to 115.38 BPM
  high confidence, −10.20 LUFS, −0.04 dBTP in ~13 s on Debug.
- ☐ Sparkle spike decision: signature continuity under ad-hoc signing, quarantine
  behavior of app-delivered updates, rollback swap; record keep-custom vs switch.
- ☐ Pure-Swift true-peak parity spot-check against known reference files, if
  available; swap to libebur128 only if parity/calibration demands it.
- ☐ Positive artwork integration fixture: a real embedded-artwork file caches and
  renders (only no-artwork negative was tested).
- ☐ Production deferred-refill ordering test: real-time overlap enqueue never
  reorders; first item plays on explicit press.
- ☐ CoreAudio device query compile/run: output-device name + latency class on real
  hardware, wired and wireless.
- ☐ `/Applications` swap permission: moving the running `.app` to
  `PreviousVersions/` succeeds for the user; rollback restores a working bundle.
- ☐ Swift-6 concurrency warnings sweep: build with Swift 6 language mode (or the
  Xcode warning set) and triage every warning.
- ☐ Cross-rate SRC proof: mixed sample-rate joins stay gapless and ordered.
- ☐ Launch-restore uses the preflighted program; no double `startAt` on
  restore+resume; fresh launch opens on Track Library.
- ☐ Real typeface/contrast check for Live glyph controls at 24 pt / 44 pt
  hierarchy (folds into B3).
- ☐ Frozen-update state check: toggle is menu-only; app has no frozen badge in
  Edit/Start or Live.

When every box in Parts 1–4 is ticked, record the result here:
**Acceptance verdict: __________ (date __________).**
