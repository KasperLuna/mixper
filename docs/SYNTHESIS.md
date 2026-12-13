# Synthesis — fitness playlist app (research round 1)

Sources: `docs/research/01`–`06` (1,714 lines). Status: pre-grill draft, not approved design.

## Convergent recommendation (all 6 reports agree)
- **Scope: local, non-DRM files only.** Apple Music subscription/streamed and pre-2009
  `.m4p` audio is FairPlay-DRM'd; third-party apps get no decodable asset
  (`01:247`, `02:168`, `03:128`, `06:79`). MusicKit catalog needs network + forbids
  download/modify — incompatible with offline analysis/cuts/normalization. Any promise
  of "any standard file" must read "any standard *local, DRM-free* file" until Q1 below
  is answered. This is the incumbent's exact failure mode to avoid inheriting (`06:92`).
- **Stack: native SwiftUI+AppKit + AVFoundation/AVAudioEngine + GRDB/SQLite.**
  Ranked #1 in `06:147`; engine #1 in `02:137`. Smallest dependency surface, sample-accurate
  `scheduleSegment`/gapless/crossfade, native sandbox/TCC/notarization/a11y.
  Rejected: Electron/React Native macOS (unfit for low-bug live tool, `06:147`),
  FMOD (game licensing), Core Audio HAL direct (only if sub-10ms cue proven needed).
- **Two shells: dense pro Build mode + locked read-only Live kiosk** (`01:94`).
  Live = big transport, named next track + countdown, no silent autoplay,
  hold-to-confirm unlock, Back≠undo.
- **Storage: copy-on-import app-managed library + GRDB/SQLite WAL pinned ≥3.51.3**
  (`05:38`). Security-scoped bookmarks break on move/unmount/cross-Mac. Backups via
  `VACUUM INTO`, never raw WAL file copy. Apple Music import deferred; offline path
  would be `Music Library.xml` export [unverified].
- **Cuts: virtual, non-destructive, in samples/frames** (`02:66`, `05:104`).
  Reusable `cut` optionally referenced by `playlist_item`; crossfade stored on earlier
  item; render only on export. Source files never modified in normal use.
- **Analysis: async, background, resumable, overridable; never blocks ingest/Go Live.**
  Stored separate from file tags, keyed by content SHA-256 + analyzer version (`05:120`).
  - BPM: BeatThis! (`small0` default, `final0` on low confidence) via ONNX Runtime/Rust FFI,
    MIT code+weights (`03:377`). Essentia=AGPL, madmom/TempoCNN=CC BY-NC-SA, aubio=GPL — avoid.
    Store tag/detected/effective separately; explicit ×2/÷2; no silent octave folding.
    ~5s (`small0`) to ~15s (`final0`) per song on Apple Silicon; MIREX GTZAN F1 89 (beats),
    octave errors remain — correction UX mandatory. Integer BPM only in file tags (TBPM/tmpo);
    fractional in DB. TagLib 2.x is writer; AVFoundation cannot write in place.
  - Loudness: offline gated LUFS (libebur128, MIT) + true-peak ≥4× oversample at ingest;
    static linear gain `min(target−I, ceiling−TP)` at playback; files untouched (`04:125`).
    Proposed defaults: −16 LUFS, −1.5 dBTP ceiling, ±1 LU tolerance, track gain, no limiter
    by default, no live auto-gain. Essentia AGPL avoided (`04:65`).
  - Key detection deferred (~50–70% accurate, not needed for cuts/fades, `03:308`).
- **Output: wired/USB PA is the supported live path.** Bluetooth 150–270ms, AirPlay 1.3–2s
  (`01:74`); cue over wireless unusable. `AVAudioEngine` stops on device/sample-rate change
  and sleep → pause+named-state+resume, block idle sleep, hold ProcessInfo activity,
  pre-cache next track's first seconds (stream rest; stereo float32 PCM ≈21–23MB/min).
- **Decode breadth fork:** AVFoundation natively covers MP3/AAC/M4A/ALAC/WAV/AIFF/CAF/FLAC
  (since macOS 10.13)/AC-3 (`02:9`). Ogg/Vorbis/Opus-in-Ogg, WMA, APE, WavPack need FFmpeg
  (LGPL-2.1 dynamic dylib, no `--enable-gpl/nonfree`; source offer required; MAS static-link
  §6 risk). BASS €950/platform closed-source is the paid shortcut.
- **Distribution: Developer ID + Hardened Runtime + notarized *and stapled* DMG; manual
  updates only, freeze before class, rollback path** (`06:71`). Avoid Mac App Store:
  sandbox mandate, Apple-controlled update timing, review latency — discovery is
  irrelevant for one user, hotfix speed is not.
- **Reliability engineering:** journaled SQLite WAL, autosave, crash auto-resume to known
  state, watchdog/fallback output, XPC-isolated playback considered (`06:92`),
  corrupt-file fuzzing at ingest, soak tests with long playlists, pinned
  Xcode/Swift/deps/model versions, local redacted diagnostics export, no telemetry by default.

## Approaches (pick one — brainstorming step)
- **A. Native-first (recommended).** SwiftUI/AppKit + AVAudioEngine + GRDB, copy library,
  BeatThis!/libebur128 offline, Developer ID. Optional FFmpeg decode fallback *only if*
  format scan finds Ogg/Opus/WMA. Tradeoff: maintainer must be Swift-productive; macOS-only.
- **B. Native player first, analysis later.** Same stack, v1 = bulletproof playback +
  playlists + virtual trim/fade cuts; BPM/LUFS ships as phase 2. Tradeoff: defers the two
  headline differentiators; less v1 surface to break live.
- **C. Cross-platform (Tauri/Qt/Electron).** Portability nobody needs (one user, one Mac),
  weaker sample-accurate audio story, more churn. Only defensible if maintainer is
  web/Qt-fluent and not Swift (`06:35`). Not recommended.

## Grill round 1 — settled (user answers)
- Q1: DRM-free local files only. Q3/Q4/Q6: agreed (Approach A, single output + timed
  segments + Live kiosk, −16 LUFS ±1 / −1.5 dBTP defaults).
- Q2: unbounded/infinite track library by design, Apple Silicon Mac, lid open in class,
  system/default output.
- Q5: cuts offer all options — trim, fades, and beat-aligned crossfade.
- Q7: BPM is class-defining (fixed-BPM classes); a BPM number suffices for display.
- Q8: maintainer = requester. Distribution via GitHub Releases; explicit in-app
  self-update flow, no full installer re-download.
- Q9: zero failure tolerance. On crash during class: hold exact track position,
  paused, waiting for instructor to press play (no silent auto-resume).
- Open from round 1: copy-vs-reference at infinite scale, exact BPM tolerance for
  fixed-BPM classes, device-switch/wireless policy, update freeze/soak + signing,
  backup/export expectation, minimum macOS version, fork-vs-shared cuts.

## Grill round 2 — settled (user answers)
- Q10: beat/downbeat grid computed+stored for all tracks; UI shows BPM number, grid in
  cut editor; beat-snap is a confirmed suggestion, manual nudge always wins.
- Q11: hybrid import — copy-on-import default, reference-in-place opt-in per import,
  missing-file reconciliation by content hash.
- Q12: fixed-BPM filtering/sorting with ±2 BPM tolerance band; octave-equivalents flagged,
  never silently folded; manual lock wins.
- Q13: per-join fade/crossfade (defaults 2s/4s, editable), optional beat-snap, fork-on-edit cuts.
- Q14: crash/interruption contract = journal position continuously, relaunch paused at exact
  position (+next cue) with banner, mid-crossfade restores to earlier track at crossfade start,
  audio resumes only on explicit play. No silent autoplay ever.
- Q15: system output; wireless warned (device name + latency class in Live), never blocked;
  device switch mid-class = hold-position-paused.
- Q16: GitHub Releases + explicit in-app self-update, previous-version rollback, freeze toggle.
  BUT: free, no paid Developer ID (no notarization — see round 3).
- Q17: no Time Machine requirement; exportable library bundle is the backup path.
  Minimum macOS 14, Apple Silicon only.

## Load-bearing unknowns (grill round 1)
DRM share of her library; actual codecs/library size/Mac+macOS; cue-vs-single-output;
cut semantics (trim/fade/beat-crossfade); loudness target vs her PA/room; BPM accuracy bar
(choreography-exact vs browse/filter) and downbeat need; maintainer identity/Swift fluency
and update authority; live mistake-recovery preference; timed segments; backup expectation.
