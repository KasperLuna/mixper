# Design — local macOS fitness playlist app

Date: 2026-12-13. Status: DRAFT for approval (builder check resolved 2026-12-13).
Evidence base: `RESEARCH-BRIEF.md`, `docs/research/01`–`06`, `docs/SYNTHESIS.md`
(grill rounds 1–3 settled; decisions below are the user's unless marked builder's call).

## Intent and the why
A fitness instructor builds and runs class playlists on macOS. Apple Music's recent
updates destabilized that workflow. She needs a tailor-made, completely local app
whose playback she can trust in a live, high-demand class: any standard *local,
DRM-free* audio file, playlists with in-line cuts/transitions, BPM on every track,
and consistent loudness between tracks — with effectively zero tolerance for
instability. The requester (her sibling) is the sole maintainer.

## Goals
- Offline macOS playback of standard local audio files, indefinitely large library.
- Playlists as class structures: ordered tracks + timed segments, reusable templates.
- Non-destructive in-playlist cuts: trim points, fades, beat-aligned crossfades.
- Metadata on ingest, incl. detected BPM (with confidence + manual correction) on
  untagged files; beat/downbeat grid stored for alignment (BPM number shown in UI).
- Loudness normalization so adjacent tracks land within a tight loudness window.
- Live mode that cannot ambush her: named next item, no silent autoplay, and after
  any interruption (crash/sleep/device switch) the app holds exact position, paused,
  until she presses play.

## Non-goals (v1 freeze)
Key detection; DJ features (FX, stems, beatmatching, two-deck cueing); streaming or
DRM/Apple Music subscription playback; legacy Apple Music playlist import (the library
is built from zero by ingestion — no migration, no `Music Library.xml` importer);
per-track/per-item notes and in-track cue markers (notes are playlist-bound, see below);
cloud sync/accounts; telemetry; sample-level waveform zoom; writing tags back into
source files; Mac App Store distribution.

## Anti-goals — what would make this a failure even if it "works"
- Any silent failure, silent autoplay, or silent wrong value (BPM octave, loudness
  jump, missing file) reaching a class.
- An update, prompt, or analysis job ever interrupting or audibly disturbing playback.
- Data loss of playlists/cuts, or a cut edit in one playlist silently changing another.
- inheriting the incumbent's failure mode: dependence on Apple Music/MusicKit state.

## Constraints (settled)
- Platform: macOS 14+, Apple Silicon only. Lid open during class. System output device.
- Files: local, DRM-free only. Subscription/streamed/`.m4p` audio is FairPlay-locked
  and undecodable by third-party apps — out of scope by fact, not by choice
  (`docs/research/01-ui-ux-fitness-workflow.md:247`, `03-bpm-metadata.md:128`).
- Formats: AVFoundation-native decode (MP3, AAC/M4A/ALAC, WAV, AIFF, CAF, FLAC since
  macOS 10.13, AC-3). No separate inventory step: **ingestion is the inventory** — the
  importer reports undecodable formats by name as files arrive (library built from
  zero). Ogg/Vorbis/Opus-in-Ogg, WMA, APE, WavPack need an FFmpeg decode fallback,
  decided from the first ingestion reports (open spike, below); v1 core is native-only.
- Access: scheduled sessions with the instructor/Mac/PA are assumed — one to label a
  BPM ground-truth subset from ingested tracks, one live rehearsal before acceptance.
- Distribution: free, no paid Apple Developer ID → no notarization, non-sandboxed,
  distributed as GitHub Releases from a **public** repo. First launch on a new Mac
  requires the one-time Gatekeeper “Open Anyway” step; instructions ship in-app/README.
- Updates: explicit in-app self-update only (she clicks; never automatic, never
  prompted before/during class; freeze toggle; previous version retained for rollback).
  Mechanism (Sparkle vs small custom updater) decided by a throwaway spike validating
  signature behavior under ad-hoc signing — a wrong guess here strands updates.
- Maintenance: one maintainer (requester), pinned toolchain/dependency/model versions.

## Approaches considered
- **A. Native-first (chosen).** SwiftUI + AppKit where SwiftUI is weak, AVAudioEngine,
  GRDB/SQLite. Smallest dependency surface, sample-accurate scheduling
  (`scheduleSegment`), native file access, best accessibility. Tradeoff: macOS-only,
  maintainer must work in Swift.
- **B. Native player first, analysis in phase 2.** Same stack, smaller v1. Rejected:
  BPM + loudness are the core differentiators and the classes are fixed-BPM; deferring
  them ships a lesser Apple Music clone first.
- **C. Cross-platform (Tauri/Qt/Electron).** Rejected: portability nobody needs
  (one user, one Mac), weaker sample-accurate audio story, more churn
  (`docs/research/06-macos-stack-stability.md:147`).

## The design

### Modes and screens
Two shells. **Build mode** (dense, keyboard-first): library ingest/search, playlist
builder (tracks + timed segments, class clock), cut editor (waveform overview, trim/
fade/crossfade controls, beat-grid snap *suggestion* she confirms, manual nudge always
wins), analysis review queue (low-confidence BPM/LUFS, one-click ×2/÷2, manual lock).
**Live mode** (kiosk): hard read-only (hold-to-confirm unlock), huge transport,
current + named next item + countdown timers, output device name + latency class,
plain-language state banners. Transport: Play/Pause, Next (hard jump into next
item's stored fade-in — no Prev-item, no loop), `Back` restarts the current track,
in-app master volume, momentary Duck (−12 dB while held). Normal playback
auto-advances item-to-item applying each stored transition; "no silent autoplay"
applies only to startup/recovery. End of last item = stop-and-hold with a
"Class complete" banner. Undo (⌘Z) is build-only; Live recovery ≠ edit undo.
Time awareness is visual only: per-item/segment countdowns + remaining class time
in Live (no audible cues, no second display — OS display mirroring covers
projector/TV). Build shows playlist target duration with overrun warning.
**Playlist-bound notes**: one notes field on the playlist (class/choreography notes),
edited in Build, optionally shown small in Live — not per-track/per-item.

### Ingest and storage
Hybrid import: **copy-on-import default** into an app-managed library (survives
moves, self-contained backup); reference-in-place opt-in per import, reconciled by
content SHA-256 (path is a hint, hash is identity). Library location under
Application Support, relocatable as one root. Missing/duplicated/changed files are
reconciled on launch and on play — a missing file blocks Go Live for that playlist
with a named, fixable banner, never a mid-class surprise.

Store: **GRDB + SQLite WAL, SQLite pinned ≥3.51.3** (WAL-reset bug fixed), frequent
`quick_check`/`integrity_check`, backups/export via `VACUUM INTO` (never raw-copy a
live WAL). Schema headline (`docs/research/05-storage-playlists-cuts.md:130`):
`track`, `audio_analysis` (by content hash + analyzer version), `waveform_peaks`,
`playlist`, `playlist_item` (ordered, duplicates distinct), `cut` (reusable),
`segment` items, folders/tags, append-only `edit_event` (durable undo), `import_source`,
`library_setting`, `playback_state` (journaled position/next-cue).

Playlist semantics: integer `position` unique per playlist; templates snapshot on
instantiate; **fork-on-edit cuts** (editing a cut in one playlist never alters another
playlist's items); timed segments are first-class items whose duration is authoritative
and which act as **containers**: a segment may hold multiple items played sequentially
to fill it; anything still unfilled at segment end is silence (no hold/loop); an
overrunning item is truncated **ephemerally** at segment end (never stored as a cut —
extending the segment restores the audio); then the next segment auto-advances.

### Cuts and transitions (virtual, sample-accurate)
Source files are never modified in normal use. A cut stores in/out points in
frames/samples, fade-in/out (default 2 s), and transition-out into the next item
(default 4 s crossfade, editable per join, optional beat-snap). No playlist
mixdown/render-to-file in v1 — the export bundle (§Backup) carries virtual cuts
losslessly; a mixdown feature would reopen this design (builder's call, builder-check Q4).
**"Beat-aligned" defined**: join boundaries snap to the nearest downbeat on each side
independently; crossfade length is quantized to whole beats of the outgoing track; no
tempo-stretch or phase-locking (beatmatching is a non-goal) — drift inside the overlap
is accepted. Snap is a suggestion she confirms; manual nudge always wins.
Crossfade bounds are validated
(`transition_out` ≤ available audio) to prevent clicks/clipping.

### Playback engine (reliability core)
AVAudioEngine + AVAudioPlayerNode/AVAudioMixerNode; `scheduleSegment` for
frame-accurate cuts; back-to-back scheduling for gapless joins (mixed sample rates
normalized through AVAudioConverter into the engine graph format); streaming decode
via `scheduleFile` with only the next item's head preloaded (PCM ≈21–23 MB/min
float32 stereo — never load a library, or a long class, into RAM). Holds a
`ProcessInfo` activity during playback/analysis (App Nap defense). Blocks idle sleep
in Live mode.

Interruption contract (the acceptance heart): playback position + next-cue are
journaled to `playback_state` continuously (loss ≤1 s of position). On crash, wake,
or output-device/sample-rate change, the engine stops, state is named on screen
(“Paused at 1:23 — kitchenpod USB — press play”), position restored paused —
mid-crossfade restores to the earlier track at crossfade start — and **no audio
resumes without an explicit play press**. The same hold applies if a reference-mode
file disappears or its volume unmounts mid-class: stop, hold paused, named banner —
never skip silently to the next item (builder-check Q8, answered by the Q14 contract).
Wireless output (Bluetooth ≈150–270 ms,
AirPlay ≈1.3–2 s) is warned with device+latency class, never blocked, and cueing
over wireless is never promised. Restarting the current track is the in-class
mistake recovery; there is no hands-free requirement (keyboard+trackpad; pedal/remote
deferred — cheap now via keyboard map if ever needed).

### Analysis pipeline (one background decode pass per track)
Runs off the playback path, resumable, prioritized on playlist-add, whole-library
batch opt-in, paused/throttled during Live. Never blocks ingest or Go Live
(placeholders shown; unmeasured loudness = unity gain until measured).
- **BPM/grid:** BeatThis! `small0` first pass (MIT code+weights, beats+downbeats),
  `final0` on low confidence, via ONNX Runtime (arm64) — pinned model+runtime
  versions recorded per result. Essentia (AGPL), madmom/TempoCNN (CC BY-NC-SA),
  aubio (GPL) avoided. Store `bpm_tag`, `bpm_detected`, `bpm_effective` separately
  (fractional in DB; file-tag formats are integer-only), plus confidence bucket and
  manual lock. A track may be explicitly marked **“no BPM”** (warmup/voice/ambient):
  shown as such, excluded from fixed-BPM filters, never force-fit — forcing a number
  onto non-musical audio violates the no-silent-wrong-value anti-goal
  (builder's call, builder-check Q10). **No silent octave folding**: ×2/÷2 explicit, ambiguity flagged.
  Fixed-BPM classes: filter/sort/warn within ±2 BPM of target; octave-equivalents
  flagged as matches. Cost on Apple Silicon ≈5 s/track (`small0`) to ≈15 s (`final0`).
- **Loudness:** libebur128 (MIT) gated integrated LUFS + true-peak (≥4× oversample)
  at ingest; playback gain `min(target−I, ceiling−TP)`, persisted with provenance.
  Defaults: **−16 LUFS target, ±1 LU tolerance, −1.5 dBTP ceiling, gain-capped
  (no limiter by default)**, track gain (not album). Tuned later against her real PA;
  cuts/fades operate on already-normalized audio.
- **Waveform:** peaks cached at capped resolution for the cut editor; invalidated
  on content-hash change.
- **Metadata:** read via AVFoundation (+ TagLib only if a future explicit write-back
  is approved — v1 writes nothing). Duration/title/artist/album/year/genre/artwork
  ingested; artwork cached downscaled.

### Backup / portability
One-click export bundle = DB + copied audio + cuts/analysis + manifest; reference-mode
tracks export as manifest entries with a missing-file report. Importing a bundle on a
new Mac restores everything with zero re-analysis. Time Machine may capture the
library but is not required or tested-for.

### Updates and distribution
Public GitHub repo + Releases; in-app explicit check-and-install updates with
checksums (and EdDSA if the spike validates the mechanism under ad-hoc signing);
previous `.app` retained for one-click rollback; freeze toggle suppresses even
check *prompts* (manual checks still allowed construction-wise, but nothing is ever
auto-downloaded silently). Version, model, and dependency pins are recorded in-app
(“About/diagnostics”) with a local, redacted diagnostics export — no telemetry.

## Acceptance criteria (measurable)
- Crash/sleep/device-switch drills: relaunch restores exact track+position+next
  paused, banner shown, zero audio before play; position loss ≤1 s.
- Gapless joins sample-accurate in tests across mixed formats/sample rates; cuts
  land frame-accurate; segment end cuts/fades on time.
- BPM on a hand-labeled set of *her* tracks: ≥90% within ±2 BPM automatically,
  ≥98% after ≤1 ×2/÷2 interaction, 0 silent octave errors.
- Loudness: adjacent playlist tracks within ±1 LU of each other unless true-peak
  capped (shortfall reported, never hidden).
- Soak: full-length class playlists run repeatedly (incl. overnight library batch
  analysis) with no crash/hang; corrupt/truncated files fuzzed at ingest produce
  named errors, never crashes.
- Infinite-library behavior: scroll/search/filter and Go Live stay responsive with
  a large (10⁴+) track library — virtualized lists, indexed queries, streamed audio.

## Risks and open spikes (builder resolves before/at plan time)
1. **Updater spike:** Sparkle vs custom updater under ad-hoc signing + GitHub
   Releases (signature continuity, quarantine behavior of app-delivered updates,
   rollback). Throwaway; result recorded in plan.
2. **Decode spike:** no pre-inventory — ingestion reports formats as she imports
   (library from zero); FFmpeg LGPL dynamic-dylib fallback added only if ingestion
   reports actually show Ogg/Opus/WMA/APE; undecodable files meanwhile get a named
   import error, never a crash or silent skip.
3. **BeatThis! integration:** ONNX Runtime on arm64 macOS, model size (~10–80 MB),
   conversion determinism; pin + regression fixtures (synthetic clicks + her tracks).
4. **Live-environment unknowns:** real PA/room loudness tuning, class viewing
   distance/legibility, device-switch behavior — rehearsed manually per release,
   not CI-testable.
5. **Bus factor:** one maintainer; known-good build + rollback retained, freeze
   before any class-critical use.

## Left to the builder
Updater mechanism outcome; FFmpeg go/no-go from first ingestion reports; exact waveform
resolution/storage caps; journal flush interval within the ≤1 s loss bound;
SwiftUI-vs-AppKit split per screen; module/class decomposition; test harness design.
Everything above is the user's call, not the builder's.
