# Acceptance checklist — Fitness Playlist App v1

**Status: PART 1 GREEN; PARTS 2–3 NOT YET EXECUTED.** Authored on a Linux host.
Part 1 (automated drills + full suite) was executed on macOS 27.0.1 / Xcode
27.3 on 2026-12-24: `xcodebuild test -scheme FitnessPlaylistApp -destination
'platform=macOS'` → 133 tests, 0 failures (also green via `swift test`). The two
instructor calibration sessions below have never happened. **Do not claim
acceptance until every box on this page is checked on the Mac and both sessions
are recorded.**

An acceptance "pass" requires all three parts:

1. Automated drills green (`AcceptanceTests` + the existing suite).
2. Session A — BPM ground truth on ≥30 of her real tracks meets the bars.
3. Session B — full classroom rehearsal on her Mac and PA.

---

## Part 1 — Automated drills (Mac step)

Run:

```bash
xcodebuild test -scheme FitnessPlaylistApp -destination 'platform=macOS'
```

| # | Drill | Test | Expected | Pass | Evidence (paste/notes) |
|---|-------|------|----------|------|------------------------|
| 1 | Simulated crash → relaunch holds paused, ≤1 s loss, zero audio | `AcceptanceTests.testCrashDrillRestoresPausedWithin1s` | `.heldPaused`, \|saved−crash\| ≤ 1 s, `play()` count 0 before explicit play | ☑ | passed 2026-12-24, Xcode 27.3 |
| 2 | 10⁴-track library stays responsive | `AcceptanceTests.testTenThousandTrackLibraryStaysResponsive` | search, ±2 band filter, builder load, preflight, resolve each < 1 s | ☑ | passed 2026-12-24, Xcode 27.3 |
| 3 | Fixture playlist loudness adjacency | `AcceptanceTests.testFixturePlaylistLoudnessAdjacency` | uncapped tracks land at −16 LUFS (adjacent ≤ ±1 LU); capped track reports shortfall > 0 | ☑ | passed 2026-12-24, Xcode 27.3 |
| 4 | Corrupt-ingest fuzz corpus | `IngestTests.testTruncatedFileIsNamedErrorNotCrash`, `IngestTests.testGarbageHeadersOnlyProduceUndecodable` | named `.undecodable`, zero crashes, zero tracks inserted (covered; not duplicated) | ☑ | passed 2026-12-24, Xcode 27.3 |
| 5 | Device-switch hold | `RecoveryTests.testDeviceChangeHoldsPausedAtPosition` | hold paused, banner names device, never auto-plays (covered) | ☑ | passed 2026-12-24, Xcode 27.3 |
| 6 | Full existing suite | all `FitnessPlaylistAppTests` | green, no regressions | ☑ | 133 tests, 0 failures |

Notes:
- Drill timing budgets are wall-clock on CI hardware; re-run once on a quiet
  machine before filing a perf bug.
- Any red drill is a bug in the owning Task 1–12 surface, not something to patch
  inside `AcceptanceTests`.

### Manual UX verification note — Build/Live (agent-assisted, 2026-12-25)

Not an acceptance session; instructor Sessions A/B remain unexecuted and unclaimed.
Both suites passed on 2026-12-25: `swift test` and `xcodebuild test -scheme
FitnessPlaylistApp -destination 'platform=macOS'` each ran 191 tests with 0
failures (only pre-existing `#UnnecessaryEffectMarker` warnings in
`AcceptanceTests`/`UpdaterTests` plus QoS runtime warnings).

Agent-assisted Accessibility smoke against the built app (temporary library,
restored afterward): verified Show in Finder for managed copy and reference,
disabled "File missing" library-row action, cue drag ≥2 s, Note-only tag
commit, Escape and click-away cancel, Add cue at playhead, numeric edit
splitting an overlap, note commit when focus moves to another field (not on
clicking non-focusable background), Undo (restored the cue state but required
multiple clicks because focus-loss commits added extra rounded `update_song_section`
events), Trim selection prompt (Cancel/Discard) and invalid-cut rejection,
Block create/add-child/select-child, Live entry list with active-cue NOW and
current expansion, wired output badge. Hold-to-edit was manually sampled only
(0.5 s stayed Live, 1.5 s returned to Build); the 1.2 s threshold itself is
unit-tested, not boundary-sampled.

Not verified: class-distance legibility/theme rendering and other visual items
(no screen capture available), complete/held banners, 8 s auto-follow pause,
next cue/song text progression against audio, wireless warning, audible cue
independence, other cue tags, sequence-row disabled "File missing", and Block
resize retaining timing. Build pane minimum is 1040×680, not 960×680: pane
minima total 300+320+420.

Observed failure: "Save cut (forks)" on a track with `cut_id` NULL (the default
for newly added playlist tracks) fails with `SQLite error 19: FOREIGN KEY
constraint failed` because the synthetic default cut is not persisted before
`BuildRepository.editCut` references it as `derived_from_cut_id`.

---

## Part 2 — Session A: BPM ground truth (instructor + Mac)

**Goal:** prove the BPM detector on *her* real, ingested tracks.

**Prep**
1. ☐ Ingest her class files into a fresh library (copy-on-import default).
2. ☐ Let analysis finish (ReviewQueue shows measured values / placeholders clear).
3. ☐ Pick ≥30 representative tracks (tempos she actually uses; include a couple
   of half/double-time tracks on purpose).

**Steps**

| # | Action | Expected | Pass | Evidence |
|---|--------|----------|------|----------|
| A1 | In `docs/acceptance/labeled.csv`, enter `track_title` + true BPM for each track | ≥30 rows, `true_bpm` numeric | ☐ | |
| A2 | In the ReviewQueue, read each track's effective BPM, confidence, and octave-ambiguity flag into `docs/acceptance/observed.csv` (`track_title`, `app_bpm`, `app_confidence`, `octave_flagged`) | one observed row per labeled track, same title | ☐ | |
| A3 | Run `node docs/acceptance/measure-bpm.js` (from repo root; no deps) | script prints per-row table + bars; exit code 0 | ☐ | |
| A4 | Confirm bars | automatic ±2 BPM ≥ 90% **and** ≤1 ×2/÷2 correction ≥ 98% **and** silent octave errors = 0 | ☐ | |

**Bars (verbatim, enforced by the script's exit code):**
- ≥ 90% within ±2 BPM automatically
- ≥ 98% within ±2 BPM after at most one ×2/÷2 interaction
- 0 silent octave errors (app octave-off from truth and not flagged)

The script's one-click and silent-octave definitions are documented in its
header (`docs/acceptance/measure-bpm.js`). If a bar fails, the fix belongs in the
detector/ReviewQueue UX (Task 6/9), **not** in loosened thresholds. Record
misses and the resulting fixes in the Evidence column.

Script smoke-proof (synthetic, labelled EXAMPLE — run now, inspect the math):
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
- ☐ Expected: current item, named next item, countdown timers, and state banner
  are all readable; transport targets are large enough to hit.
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
- Automated complement (journal-level, not a substitute for this OS-level check):
  `AcceptanceTests.testSleepWakeHoldsPausedAndResumesOnExplicitPlayOnly`.
- Pass ☐  Evidence: ______________________________

### B6. Crash drill (`kill -9`, real subprocess)
- ☐ Action: mid-play, `kill -9 <FitnessPlaylistApp pid>`; relaunch the app.
- ☐ Expected: restored paused at the last journaled position (≤ 1 s loss),
  banner shown, **zero audio** before an explicit play press.
- Pass ☐  Evidence (pid, position before/after): ______________________________

### B7. Go Live preflight block drill
- ☐ Action: make a playlist fail preflight — remove a reference-mode file and/or
  introduce a cut that fails validation.
- ☐ Expected: **Go Live is blocked** with a named, fixable banner; no silent skip
  or partial start.
- Pass ☐  Evidence: ______________________________

### Session B gate

> **No class-critical use before ALL boxes above pass** (Parts 1, 2 and 3).

Signed: ____________________  Date: __________  Mac/OS: __________  PA/room: __________

---

## Part 4 — Deferred-verification roll-up (every ⚠️ Mac-step item, Tasks 1–12)

Tick each after verifying on the Mac. These are named doubts carried from the
task reviews; none are proven by the Linux host.

- ☐ Full test run: whole `FitnessPlaylistAppTests` suite green on Mac (Tasks 1–13).
- ☐ ONNX Runtime wiring spike: vendor runtime/model, confirm `small0`/`final0`
  shapes/IO, and record model parity on synthetic clicks + her tracks (Task 6).
- ☐ Sparkle spike decision: signature continuity under ad-hoc signing, quarantine
  behavior of app-delivered updates, rollback swap; record keep-custom vs switch
  (Task 12).
- ☐ Pure-Swift true-peak parity spot-check against known reference files, if
  available (Task 7); swap to libebur128 only if parity/calibration demands it.
- ☐ Positive artwork integration fixture: a real embedded-artwork file caches and
  renders (Task 2 — only no-artwork negative was tested).
- ☐ Production deferred-refill ordering test: real-time overlap enqueue never
  reorders; first item plays on explicit press (Task 3).
- ☐ CoreAudio device query compile/run: output-device name + latency class on real
  hardware, wired and wireless (Tasks 3/4).
- ☐ `/Applications` swap permission: moving the running `.app` to
  `PreviousVersions/` succeeds for the user; rollback restores a working bundle
  (Task 12).
- ☐ Swift-6 concurrency warnings sweep: build with Swift 6 language mode (or the
  Xcode 26 warning set) and triage every warning (all tasks).
- ☐ Frozen-badge pixel check: the "Updates frozen" badge renders correctly in
  Build and never in Live (Task 12).
- ☐ Cross-rate SRC proof: mixed sample-rate joins stay gapless and ordered (Task 3).
- ☐ Launch-restore uses the preflighted program; no double `startAt` on
  restore+resume (Task 10).
- ☐ 24 pt / 44 pt Live hierarchy legibility confirmed visually at class distance
  (Task 10, folds into B3).

When every box in Parts 1–4 is ticked, record the result here:
**Acceptance verdict: __________ (date __________).**
