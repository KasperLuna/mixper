# 03 — Metadata on ingest + BPM/tempo detection

Research only. Scope: local, offline macOS app; read/write tags per format; Apple Music
access bounds; BPM/tempo detection (tagged and untagged); key-detection adjacency; UX.

Labels: **[F]** verified from primary source · **[I]** inference · **[U]** unknown /
needs grill. Sources are primary (Apple, IETF/Xiph, project repos/docs) unless marked
secondary.

---

## TL;DR

- Tag **read**: AVFoundation `AVMetadataItem` handles ID3 and iTunes/MP4; TagLib handles
  every shipping format and is the only practical **watched-folder tag writer**.
- Tag **write**: AVFoundation has no in-place edit. It rewrites via
  `AVAssetExportSession` / `AVAssetWriter`; MP4/iTunes metadata support is partial and
  output-type-sensitive. Use TagLib 2.x for writes.
- **Scope bound**: local user-owned files only. Apple Music subscription audio is
  FairPlay DRM and cannot be decoded by a third-party app; MusicKit catalog needs network
  and forbids download/modify/sync. "Any file" must be defined to exclude these.
- **BPM**: BeatThis! (MIT, code + weights) is the best accuracy/licence fit, gives beats
  **and downbeats**, and runs on Apple Silicon via ONNX Runtime or the Rust port.
  Essentia is more accurate than librosa but **AGPL-3.0**; madmom/TempoCNN models are
  **non-commercial**. librosa (ISC) is a fallback, not the accuracy answer.
- Never auto-rewrite BPM into files. Store tag BPM, detected BPM, effective BPM, source,
  confidence, model version separately. Half/double is a UI action, not a silent fold.
- Key detection: **defer**. Not required for cuts/fades; ~50–70% accurate; energy + BPM
  drive fitness classes.

---

## 1. Metadata per format

### 1.1 Field → container mapping (read/write relevant subset)

| Field | ID3v2.3/2.4 | MP4/iTunes (`ilst`) | Vorbis comment / FLAC | AIFF/WAV |
|---|---|---|---|---|
| Title | `TIT2` | `©nam` | `TITLE` | ID3 chunk |
| Artist | `TPE1` | `©ART` | `ARTIST` | ID3 chunk |
| Album | `TALB` | `©alb` | `ALBUM` | ID3 chunk |
| Album artist | `TPE2` | `aART` | `ALBUMARTIST` | ID3 chunk |
| Year/date | `TDRC` (2.4), `TYER` (2.3) | `©day` | `DATE` | ID3 chunk |
| Genre | `TCON` | `©gen` (text), `gnre` (ID3v1 index) | `GENRE` | ID3 chunk |
| Track/disc | `TRCK` / `TPOS` | `trkn` / `disk` | `TRACKNUMBER` / `DISCNUMBER` | ID3 chunk |
| **BPM** | **`TBPM`** (integer string) | **`tmpo`** (16-bit integer) | **`BPM`** (de facto; not in base spec) | ID3 chunk |
| Key | `TKEY` | freeform `----:com.apple.iTunes:initialkey` | `INITIALKEY` | ID3 chunk |
| Artwork | `APIC` | `covr` | `METADATA_BLOCK_PICTURE` (FLAC block type 6) | ID3 chunk / sidecar |
| Duration | derived; `TLEN` is advisory | derived | derived | derived |

- **[F]** ID3v2.4 `TBPM` = "number of beats per minute in the main part of the audio …
  an integer and represented as a numerical string"; `TKEY` max 3 chars; `SYTC` exists for
  time-varying tempo but is almost never written by music software.
  <https://id3.org/id3v2.4.0-frames>
- **[F]** ID3v2.4 is an *informal standard* (M. Nilsson, 2000), not IETF. ID3v2.3 is still
  the most widely written version in practice. **[I]** Write 2.3-by-default or 2.4 only if
  the file already has it; TagLib handles both.
- **[F]** MP4 iTunes atoms live at `moov/udta/meta/ilst/<atom>/data`; `tmpo` is the BPM
  integer; `covr` holds image data; freeform atoms use `----` + `mean` (`com.apple.iTunes`)
  + `name`. There is no official Apple spec for `ilst`; mp4v2/AtomicParsley/Mutagen
  document the reverse-engineered set.
  <https://mutagen.readthedocs.io/en/latest/api/mp4.html>,
  <https://atomicparsley.sourceforge.net/mpeg-4files.html>
- **[F]** MP4 `tmpo` is an integer → **fractional BPM (e.g. 128.5) cannot be stored in the
  file tag**. Same for `TBPM`. Half-BPM values like 64.5 likewise. Store canonical
  fractional BPM in the app DB; file tag is integer only.
- **[F]** Vorbis comments are UTF-8 `NAME=value`, names case-insensitive, duplicates
  allowed. The base spec's suggested names do **not** include `BPM`; `BPM`/`INITIALKEY`
  are de facto conventions used by TagLib, Picard, foobar2000.
  <https://xiph.org/vorbis/doc/v-comment.html>
- **[F]** FLAC uses a `VORBIS_COMMENT` metadata block (type 4); RFC 9639 §8.6; FLAC tags
  are not `key:value` slotted files like MP3 — editing preserves audio frames.
  <https://www.rfc-editor.org/rfc/rfc9639.html>
- **[F]** TagLib property map: `BPM` → ID3v2 `TBPM`, RIFF `IBPM`, MP4 `tmpo`, ASF
  `WM/BeatsPerMinute`; `INITIALKEY` → ID3v2 `TKEY`, ASF `WM/InitialKey`. This is the
  cleanest cross-format API.
  <https://taglib.org/api/p_propertymapping.html>
- **[U]** AIFF/WAV metadata coverage: TagLib supports ID3 chunks in WAV/AIFF and RIFF
  `INFO`; AVFoundation support for *writing* ID3 into WAV/AIFF is not documented as a
  guarantee. Treat AIFF/WAV as "read what TagLib/AVFoundation expose; write ID3 chunk via
  TagLib; verify in the app's own reader". Test with the real library.

### 1.2 Duration, artwork, embedded vs sidecar

- **[F]** Duration is container/stream derived, not a reliable tag: `AVAsset.duration`
  (AVFoundation), `ffprobe -show_entries format=duration`, or `TagLib::File::audioProperties()`.
  `TLEN` is advisory and often wrong; never trust it for playlist math.
- **[F]** Artwork is embedded (`APIC`, `covr`, FLAC picture block) or sidecar
  (`folder.jpg`, `cover.jpg`). Embedded artwork bloats every rewrite; sidecar is cheaper.
- **[I]** Recommended: read embedded artwork once on ingest, cache a downscaled copy in
  the app store keyed by file hash; do **not** write artwork back during BPM edits.

### 1.3 Who reads/writes what on macOS

| Tool | Read | Write | Formats | Licence / constraint |
|---|---|---|---|---|
| AVFoundation `AVAsset`/`AVMetadataItem` | Yes, format-specific key spaces (`id3Metadata`, `iTunesMetadata`, `quickTimeMetadata`, `commonMetadata`) | No in-place. `AVAssetExportSession.metadata` / `AVAssetWriter.metadata` rewrite the file | MP3/AAC/M4A/ALAC/WAV/AIFF/MP4/MOV | Apple framework; no dep |
| MusicKit / MediaPlayer | Library metadata, playback | No library/tag writes | Apple Music + local | auth + DRM limits (§2) |
| TagLib 2.x | Yes | Yes | MP3, MP4/AAC/ALAC, FLAC, Ogg/Opus, WAV, AIFF, WavPack, APE, DSF, … | LGPL-2.1 or MPL-1.1; C++, no deps |
| ffprobe / ffmpeg | Yes | Yes, but by rewrite/remux (`-c copy`) | broad | GPL/LGPL build-dependent; subprocess |
| ExifTool | Yes | Yes | broad | Perl; not a library |

- **[F]** AVFoundation read API and key spaces:
  `asset.load(.availableMetadataFormats)` then `asset.loadMetadata(for:)`; BPM is exposed as
  `AVMetadataIdentifier.id3MetadataBeatsPerMinute` and
  `AVMetadataIdentifier.iTunesMetadataBeatsPerMin`; artwork as
  `AVMetadataIdentifier.iTunesMetadataCoverArt`.
  <https://developer.apple.com/documentation/avfoundation/retrieving-media-metadata>,
  <https://developer.apple.com/documentation/avfoundation/avmetadataidentifier>
- **[F]** AVFoundation authoring: `AVAssetExportSession` and `AVAssetWriter` have a
  `metadata: [AVMetadataItem]` property. `AVAssetExportSession` passes through source
  metadata unless you set `metadata`, which replaces it; to augment, copy the array, append,
  then set. Export re-writes the file (a passthrough preset avoids re-encoding audio).
  <https://developer.apple.com/documentation/avfoundation/avassetexportsession/metadata>,
  WWDC 2014 session 505.
- **[F]/[I]** MP4 metadata writing through AVFoundation is quirky: generic `mp4` output
  can silently drop iTunes keys; `.mov` is permissive; `.isoUserData` needs 4-char keys and
  `NSData` values. This is a known limitation, not a bug you can configure away.
  <https://nonstrict.eu/blog/2023/working-with-custom-metadata-in-mp4-files>
  → **Inference: do not use AVFoundation as the tag writer.** Use TagLib.
- **[F]** TagLib: reads/writes ID3v1/v2, Vorbis comments, FLAC, MP4/iTunes, WAV/AIFF,
  no external deps; LGPL-2.1/MPL-1.1, usable in closed apps if changes are published.
  Current release line 2.3.x (2.3.2, Sep 2026).
  <https://taglib.org/>, <https://taglib.org/api/>

---

## 2. Apple Music access constraints — bounds on "any file"

This is a **product-scope forcing function**, not a metadata detail.

### 2.1 What is legally + technically ingestible

| Source | On-disk form | Third-party decode | Notes |
|---|---|---|---|
| User's own MP3/FLAC/WAV/AIFF/ALAC/M4A rips/downloads | ordinary files | Yes | Core target |
| iTunes Store purchase, **after Apr 2009** | `.m4a`, 256 kbps AAC, no DRM | Yes | "iTunes Plus" |
| iTunes Store purchase, **before Apr 2009** | `.m4p`, FairPlay DRM | **No** | Burn+rip or iTunes Match upgrade |
| Apple Music **subscription** stream / download | protected AAC/ALAC | **No** | FairPlay; only Apple players |
| iCloud Music Library "Matched"/"Uploaded" track | may download as DRM-free 256k AAC, but status is unreliable | Maybe | Verify per file; don't assume |
| Apple Music catalog via MusicKit | network stream | No local file | Requires network + developer token |

- **[F]** All songs sold by the iTunes Store are DRM-free "iTunes Plus" since the Jan 2009
  announcement / Apr 2009 transition; pre-transition purchases may remain protected.
  <https://www.apple.com/newsroom/2009/01/06Changes-Coming-to-the-iTunes-Store>,
  <https://support.apple.com/guide/music/intro-to-the-itunes-store-mus3e2346c2/mac>
- **[F]** `.m4p` = FairPlay-encrypted AAC in an MP4 container; only Apple software with the
  purchasing Apple ID can decrypt. Third-party players cannot.
  <https://www.file-extension.info/format/m4p>
- **[F]** Apple Music subscription tracks are DRM-protected. Anytune (a commercial
  slow-down/practice app) states Apple "has not made Apple Music streamed songs or songs
  saved for offline playback accessible to app developers."
  <https://develop.anytune.us/mac-user-guide/faqs>
- **[F]** Apple Developer Program License Agreement §D (MusicKit): you may not "download,
  upload, or modify any MusicKit Content"; content may be played "only as rendered by the
  MusicKit APIs"; metadata from users may be used only for the disclosed in-app function.
  <https://developer.apple.com/support/terms/apple-developer-program-license-agreement>
- **[F]** `MPMediaItem.hasProtectedAsset` reports DRM; `isCloudItem` reports
  not-downloaded. On macOS the library-read path is `ITLibrary` (iTunesLibrary.framework,
  macOS 10.13+, **read-only**, code-signed, entitlement
  `com.apple.security.assets.music.read-only` or `read-write`). `ITLibMediaItem` exposes
  `location`, `locationType`, `isDRMProtected`, `isPurchased`, `beatsPerMinute`.
  <https://developer.apple.com/documentation/mediaplayer/mpmediaitem/hasprotectedasset>,
  <https://developer.apple.com/documentation/ituneslibrary>,
  <https://developer.apple.com/documentation/ituneslibrary/itlibmediaitem/location>
- **[F]** `MPMediaLibrary` authorization is iOS/iPadOS/Mac Catalyst, **not** native macOS;
  don't design the macOS app around it.
  <https://developer.apple.com/documentation/mediaplayer/mpmedialibrary/requestauthorization(_:)>
- **[F]** MusicKit is an Apple Music **web service** client; catalog requests need the
  network and a signed developer token. An offline-only app cannot use the catalog.
  <https://developer.apple.com/documentation/musickit>
- **[F]** macOS 2024+: playing DRM content requires the system Music player, which launches
  the Music app; `AVPlayer` cannot decode it. This kills in-app playback of protected
  tracks.
  <https://stackoverflow.com/a/78572694> (secondary; consistent with Apple docs)

### 2.2 Scope consequence

- **[I]** Define ingest as: files the user owns and can decode — `mp3, m4a (DRM-free), aac,
  alac, flac, wav, aiff, ogg/opus` — via folder watch or explicit import. Optionally read
  `ITLibrary` to discover local files and flag `isDRMProtected`/`locationType`, but never
  attempt to play or analyze protected assets.
- **[I]** "Accepts any standard audio file" must be written into the spec as "any local,
  non-DRM audio file". Otherwise the acceptance criterion is unsatisfiable on macOS.
- **[U]** Does the sister's library contain Apple Music subscription tracks or pre-2009
  purchases? This decides how much of her current library the app can actually use. Ask.

---

## 3. BPM / tempo detection

### 3.1 Algorithm families

- **DSP / onset-autocorrelation + dynamic programming** — librosa `beat_track` (Ellis 2007
  DP), Essentia `RhythmExtractor2013`, aubio `tempo`. Fast, no model, no downbeat except
  Essentia (ticks + confidence), prone to **octave errors** (½×/2×, sometimes ⅓×/3×).
- **CNN tempo classification** — TempoCNN (Schreiber & Müller) predicts a tempo
  distribution over BPM classes; better octave handling; no beats unless followed by a
  tracker.
- **Transformer beat/downbeat** — BeatThis! (ISMIR 2024) predicts beat + downbeat frames
  directly; current strong baseline. Gives downbeats, which DSP trackers do not.
- **RNN + DBN** — madmom; strong on 4/4 electronic, weaker on tempo changes/odd meters;
  models are non-commercial.

### 3.2 Library comparison

| Library | Method | Beats | Downbeat | Confidence | Licence | Runtime | macOS fit |
|---|---|---|---|---|---|---|---|
| **librosa** | DP beat tracker | Yes | No | No (tempo only) | **ISC** | Python; seconds/song | Callable from a helper, not embeddable as-is |
| **Essentia** `RhythmExtractor2013` | multifeature / degara | Yes | No | Yes (multifeature) | **AGPL-3.0** (commercial licence sold) | C++, 44.1 kHz required | Excellent C++ fit, licence is the blocker |
| **aubio** `tempo` | onset + beat tracking | Yes (real-time) | No | Yes | **GPL-3.0-or-later** | C, tiny | Licence blocker for closed distribution; 0.4.9 is latest (2019) |
| **BeatThis!** | CNN+transformer | Yes | **Yes** | Frame logits → derived | **MIT** (code + weights) | PyTorch; see §3.4 | Best fit via ONNX Runtime / Rust FFI |
| **madmom** | RNN + DBN | Yes | Yes | — | Code **BSD**, models **CC BY-NC-SA 4.0** | Python | Non-commercial model licence; last release 0.16.1 (2018) |
| **TempoCNN** (essentia-tensorflow) | CNN tempo classes | No (tempo only) | No | Class posterior | Models **CC BY-NC-SA 4.0** | TF | Accuracy via NC models; needs a tracker for beats |
| **BeatNet** | CRNN + particle filter | Yes | Yes | — | **CC BY 4.0** | Python | Possible; less evidence than BeatThis! |

- **[F]** librosa `beat_track`: DP method after Ellis 2007; returns tempo + beat frames;
  warning that estimates can be half/double; no downbeat.
  <https://librosa.org/doc/latest/api/generated/librosa.beat.beat_track.html>
- **[F]** Essentia `RhythmExtractor2013`: `multifeature` (confidence) vs `degara`
  (confidence always 0); BPM, ticks, confidence, BPM estimate distribution; **requires
  44,100 Hz**; tempo range default 40–208 BPM, max 250.
  <https://essentia.upf.edu/reference/std_RhythmExtractor2013.html>
- **[F]** Essentia is **AGPL-3.0**, models **CC BY-NC-SA 4.0**, commercial licence on
  request. <https://github.com/MTG/essentia>, <https://essentia.upf.edu/models.html>
- **[F]** aubio is **GPL-3.0-or-later**; `aubio_tempo_get_bpm`/`_get_confidence`; the
  algorithm "prefers measurements around 107 BPM", so 80 vs 160 is biased; 0.4.9 (2019)
  remains latest. <https://aubio.org/doc/latest/tempo_8h.html>, <https://github.com/aubio/aubio>
- **[F]** BeatThis! code and published weights are **MIT**; models `final*` ~78 MB,
  `small*` ~8.1 MB; beats + downbeats; paper reports SOTA F1 without DBN.
  <https://github.com/CPJKU/beat_this>, <https://arxiv.org/abs/2407.21658>
- **[F]** madmom source is BSD; model/data files are **CC BY-NC-SA 4.0** (non-commercial;
  contact for commercial). <https://github.com/CPJKU/madmom/blob/main/LICENSE>
- **[F]** TempoCNN models (Essentia) are CC BY-NC-SA 4.0.
  <https://essentia.upf.edu/models.html>

### 3.3 Accuracy — what the numbers mean

- **[F]** MIREX 2025 Audio Beat Tracking, GTZAN: BeatThis! baseline F1 **89.02**; SMC:
  **71.81**; Yamaha_Balanced: **90.59**. SMC is the hard, varied set; pop/EDM is easier.
  <https://music-ir.org/mirex/wiki/2025:Audio_Beat_Tracking_Results>
- **[F]** BeatThis! paper per-dataset beat F1: Ballroom **97.5**, Beatles **94.5**, RWC Pop
  **96.1**, RWC Classical **77.1**, SMC **62.7**; downbeat F1 lower throughout (e.g. RWC
  Pop 93.7, Classical 66.3).
  <https://archives.ismir.net/ismir2024/paper/000107.pdf>
- **[F]** Tempo evaluation separates **Accuracy 1** (exact within tolerance) from
  **Accuracy 2** (exact or metrical octave). Reporting one number without saying which is
  misleading. <https://transactions.ismir.net/articles/10.5334/tismir.43>
- **[F]** Octave error is the dominant failure mode: e.g. 146 BPM read as 73.5; aubio
  prefers ~107; Essentia `degara` folds fast genres to half-time.
  <https://stackoverflow.com/questions/61621282>, <https://aubio.org/doc/latest/tempo_8h.html>
- **[S]** Vendor benchmark (AudioForges, secondary): on 662 GiantSteps EDM tracks,
  exact ±3% — Essentia `degara` 42%, DSP consensus 65%, TempoCNN 85%. Treat as
  vendor-measured, not peer-reviewed.
  <https://www.audioforges.com/guides/bpm-detection-tempocnn>
- **[I]** Practical expectation for a fitness library of steady pop/EDM/hip-hop: a strong
  model should land the correct metrical level on most tracks, but **half/double and
  half-time choruses will still occur**. Live, rubato, orchestral, and tracks with long
  beatless intros are materially worse. Build the UI around correction, not blind trust.
- **[U]** No published accuracy number exists for "fitness class music" as a genre. The
  target must be defined and measured on her actual library.

**Downbeat / first-beat**

- **[F]** librosa and aubio return beats, not downbeats. Essentia returns ticks, not bar
  position. BeatThis! returns beat + downbeat.
- **[I]** For **in-line cuts and 8-count cueing**, the downbeat (and ideally bar/phrase
  position) is the musically correct anchor. Beat-level only is enough for a BPM number,
  not for phrase-aligned transitions. If cuts are arbitrary trim/fade, downbeat is optional.
- **[I]** "First beat" for a fixed grid is a separate problem from downbeat: BeatThis!
  gives beat times; deriving a constant-tempo grid + phase is straightforward post-processing.

### 3.4 Processing cost / Apple Silicon

- **[F]** BeatThis! Python, CPU, M4 MacBook Pro: 4:32 MP3 **5.1 s**, 13:48 MP3 **11.9 s**;
  Rust/rten port 4.6 s / 12.1 s. <https://github.com/danigb/beat-this-rs>
- **[F]** BeatThis! Rust probes (AMD Ryzen AI MAX+ 395): 180 s full model ~2.1–2.3 s,
  peak RSS ~564 MiB; two concurrent 180 s jobs peak ~1.4 GiB; small model ~1.4–1.6 s,
  ~495 MiB. Memory includes decoded audio + mel spectrogram, not just weights.
  <https://github.com/tobert/kaijutsu/blob/main/docs/audio-inference.md>
- **[F]** Mixxx BeatThis! integration reports CPU ~15–20 s/track with `final0`, ~3–5 s with
  `small0` (hardware unspecified, older CPU class); GPU <1 s.
  <https://github.com/Slickytail/mixxx-beatthis>
- **[I]** For a 1,000-song library on Apple Silicon: `small0` at ~5 s/song ≈ 1.4 h;
  `final0` at ~15 s/song ≈ 4 h. Batch in background, persist results, never block ingest.
- **[F]** ONNX export of BeatThis! `final0` exists (opset 18, 32 kHz mono in, built-in
  resampler + log-mel), weights unchanged, validated against PyTorch.
  <https://huggingface.co/Chris-Kode/beat-this-final0-onnx>
- **[I]** macOS-native feasibility: (a) bundle ONNX Runtime and run the exported model, or
  (b) use the Rust `beat-this` crate behind a C ABI, or (c) convert to Core ML. (a)/(b) are
  proven; (c) is **[U]** — transformer ops may not all map cleanly, and conversion must be
  validated for numerical parity. PyTorch/Python cannot ship inside a signed app cleanly.
- **[F]** Core ML exists as an ONNX Runtime execution provider, but no published BeatThis!
  Core ML package was found. **[U]**.

### 3.5 Half/double and tempo ranges

- **[F]** Octave errors are inherent to tempo estimation; no library eliminates them.
- **[I]** Fitness cadence ranges (typical, to confirm with the user): walking ~100–130,
  running ~150–180, cycling ~80–110, HIIT/strength varies. A single global "fold into
  90–180" rule will be wrong for cycling and walking tracks.
- **[I]** Therefore: show the raw estimate, offer explicit ×2 / ÷2 (and ⅔ / 1.5 if needed),
  never silently fold. If a preferred range is used, make it a visible, per-class setting
  and label the result as adjusted.

---

## 4. Key detection — scope-creep check

- **[I]** **Not required** by the stated requirements. BPM, energy, duration, and explicit
  cut points drive class pacing; key only matters for harmonic overlap (DJ-style blending).
- **[F]** Key detectors compute an HPCP/chroma profile and correlate against 24 key
  templates (Essentia `KeyExtractor`, default profile `bgate`); they confuse relative
  major/minor, fifths, and tuning, and fail on modal or modulating tracks.
  <https://essentia.upf.edu/reference/std_KeyExtractor.html>
- **[F]** Camelot wheel: safe moves are same code, ±1 number, or A/B flip (relative
  major/minor). <https://mixedinkey.com/camelot-wheel/>
- **[S]** Analysis of 70k+ published DJ sets: 22% of transitions are Camelot-compatible vs
  16.7% expected by chance — key is a weak filter in real sets.
  <https://mixready.art/tools/camelot-wheel>
- **[F]** Essentia key accuracy is modest; a vendor test scored `bgate` on harmonic audio
  20/40, `edma` 16/40. <https://www.audioforges.com/guides/bpm-detection-tempocnn>
- **[I]** Recommendation: reserve `TKEY`/`INITIALKEY` read + a DB column for a future key
  feature; do **not** implement detection now. If the user later asks for harmonic
  transitions, revisit with Essentia (licence caveat) or madmom (NC models).

---

## 5. UX for BPM

### 5.1 Display

- Show **effective BPM** (large) + small provenance line: `tag 128` / `detected 127.9` /
  `manual 128.5` / `adjusted ×2`.
- Show confidence as a coarse badge (`high` / `medium` / `low`), not a raw 0–5 float.
  Map: Essentia confidence is roughly 0–5 in practice (tests use ~3.8 as "good");
  BeatThis! has no scalar confidence — derive one from beat-interval variance and
  downbeat logit margin. **[I]** Define thresholds empirically.
- Flag low confidence and octave ambiguity visibly; never hide it in a tooltip.

### 5.2 Correction

- Manual BPM entry (accept decimals).
- Tap tempo (median of last N taps).
- `×2` / `÷2` buttons; optional `×1.5` / `÷1.5` for triplet feels.
- "Lock BPM" — excludes track from batch re-analysis and from tag overwrite.
- One-click "write BPM to file" (explicit, per track or selection) via TagLib; default
  **off**. Writing is irreversible-ish and can desync from other apps.

### 5.3 Analysis lifecycle

- **Batch on ingest** in a background queue, lowest QoS, resumable, cancellable; never
  block import or playback.
- **Priority**: analyze tracks added to the active playlist first; full library later.
- **Re-analyze triggers**: file content hash changed, model version changed, user requests,
  previous confidence below threshold. Not on every app launch.
- **Storage** (separate fields, never overwrite):

  | Field | Meaning |
  |---|---|
  | `bpm_tag` | value read from file tag (`TBPM`/`tmpo`/`BPM`) |
  | `bpm_detected` | model output, unmodified |
  | `bpm_effective` | what the UI/playlist uses |
  | `bpm_source` | `tag` / `detected` / `manual` / `adjusted` |
  | `bpm_confidence` | normalized 0–1 + method |
  | `bpm_model` + `bpm_model_version` | reproducibility |
  | `bpm_analyzed_at` | timestamp |
  | `bpm_locked` | user override guard |
  | `first_beat`, `beat_grid`, `downbeats` | optional, for cuts/cues |
  | `file_hash` | invalidation key |

- **File tags are foreign state**: another app may edit them. Always re-read on ingest and
  never assume `bpm_tag` is yours.

---

## 6. Recommended pipeline

1. **Ingest**: watch/import local non-DRM files. Decode/validate with AVFoundation; read
   tags with AVFoundation for speed + TagLib for completeness. Record `file_hash`,
   duration, title/artist/album/year/genre, embedded artwork (cached, downscaled).
2. **Tag read**: `TBPM`/`tmpo`/`BPM`, `TKEY`; store as `bpm_tag`, `key_tag`. If BPM tag is
   present and non-zero, still run detection once (tags lie); mark tag vs detected.
3. **Detect**: BeatThis! `small0` (MIT) first pass for every track → beats, downbeats,
   tempo. Use `final0` for low-confidence tracks or a "high accuracy" batch. Run via
   ONNX Runtime or Rust FFI, not Python.
4. **Post-process**: derive global BPM from median beat interval; detect octave ambiguity
   (energy at ½/2×); derive static grid + first beat; keep downbeats if cuts need them.
5. **Confidence**: combine beat-interval stability, downbeat margin, and agreement with
   tag; bucket high/medium/low.
6. **Persist**: write DB fields from §5.3. Do not touch files.
7. **Present**: effective BPM + provenance + confidence; correction controls; batch
   progress; low-confidence review queue.
8. **Optional write-back**: explicit, per-track, TagLib, integer-rounded, atomic
   (temp copy + replace), with a pre-write backup/hash check.
9. **Verify**: unit tests on synthetic click tracks (known BPM, half/double), plus a
   hand-labeled sample of her real tracks. Track error distribution, not one average.

**Do not** add key detection, loudness, or streaming integration to this pipeline now.

---

## 7. Forced decisions

1. **Scope "any file" to local, non-DRM audio.** Apple Music subscription/streamed audio is
   out; pre-2009 `.m4p` is out unless the user upgrades. This must be explicit in the spec.
2. **Tag writer = TagLib 2.x, not AVFoundation.** AVFoundation is the reader/decoder.
3. **BPM engine = BeatThis! `small0` default, `final0` on demand**, shipped via ONNX
   Runtime or Rust FFI. Essentia only if AGPL/commercial licence is acceptable;
   madmom/TempoCNN only if non-commercial use is acceptable.
4. **Integer BPM in file tags; fractional BPM in the DB.** Never round silently.
5. **Detected ≠ tag ≠ effective.** Three fields minimum; manual lock.
6. **No silent octave folding.** Explicit ×2/÷2, visible.
7. **Key detection deferred.**
8. **Analysis is background and resumable**; ingest and playback never wait on it.

---

## 8. Risks

- **DRM surprise**: a large share of her Apple Music library may be unusable. Validate
  before promising "any file". *(High impact, high likelihood if she streams.)*
- **Octave errors** on half-time/double-time tracks cause wrong class pacing. Mitigation:
  confidence + one-click fix + review queue; measure on her library.
- **Downbeat errors** make phrase-aligned cuts land off the 8-count. Mitigation: show beat
  grid, allow manual first-beat/downbeat nudge; don't auto-cut on downbeats at v1.
- **Tag write corruption**: third-party writers + unusual encodings/ID3v2.3 vs 2.4.
  Mitigation: TagLib only, atomic replace, backup, verify by re-reading.
- **Licence contamination**: Essentia AGPL, madmom/TempoCNN NC models, aubio GPL. Shipping
  the wrong one into a closed app is a legal problem. Mitigation: BeatThis! MIT default.
- **Model/ONNX drift**: conversion or runtime update changes BPM. Mitigation: pin model +
  runtime versions, store `bpm_model_version`, regression-test on fixtures.
- **Performance on large libraries**: full-library `final0` takes hours. Mitigation:
  `small0` default, prioritized queue, incremental analysis.
- **False confidence**: a scalar confidence is not calibrated. Mitigation: bucket +
  manual review, measure precision per bucket.
- **Metadata divergence**: user edits tags in Music.app; app DB goes stale. Mitigation:
  hash/mtime invalidation, re-read on play.
- **File moves/renames**: bookmarks/security-scoped URLs break. Mitigation: content hash as
  identity, path as hint.

---

## 9. Unknowns / grill-me

### Product scope
1. Does her library contain **Apple Music subscription** tracks, or only purchased/imported
   files? What share is DRM-protected? (Decides whether the app can serve her at all.)
2. Are her files already on disk in Finder, or only inside the Music app library? Is she
   willing to export/consolidate?
3. Which formats actually appear: MP3, M4A, WAV, AIFF, FLAC? Any 24-bit/96 kHz? Any
   variable-bitrate MP3 with broken duration headers?

### Accuracy target (must be agreed in "fitness-usable" terms)
4. Is BPM used for **class pacing/cadence targets**, or only as a sort/filter? This sets
   the tolerance.
5. Proposed target: **≥90% of pop/EDM tracks auto-correct within ±2 BPM**, **≥98% after at
   most one ×2/÷2 click**, **0 silent octave errors** (ambiguity must be flagged). Is that
   acceptable, or does choreography need ±1 BPM / exact?
6. Do you need **downbeats / 8-count phrase anchors**, or is a BPM number enough? This is
   the difference between a tempo estimator and a full beat/downbeat pipeline.
7. For cuts: trim/fade at arbitrary points, or musically aligned to bars/phrases? If
   aligned, downbeat accuracy becomes a hard requirement.

### Workflow
8. Batch-analyze the whole library on first run, or only tracks as they are added to a
   playlist? (Hours vs minutes.)
9. Is a low-confidence review queue acceptable, or must every track be auto-decided?
10. Should the app ever write BPM back into files so Music.app/other tools see it, or is
    an internal DB enough?
11. Half/double: should the app guess a preferred range per class type (walk/run/cycle),
    or always show raw + manual buttons?
12. Do you want key/Camelot for transitions now, or defer? (Recommend defer.)

### Technical
13. Minimum macOS version and Apple Silicon only, or Intel too? (ONNX Runtime/Rust
    binaries and Core ML differ.)
14. Is a bundled ~80 MB model acceptable, or must it stay under ~10 MB (`small0`)?
15. Is a background analysis process allowed to use significant CPU for minutes after
    import, or must it be throttled aggressively?
16. Commercial distribution, or personal use? (Essentia AGPL / madmom NC models become
    options only for non-commercial personal use.)

---

## 10. Source index

- ID3v2.4 frames: <https://id3.org/id3v2.4.0-frames>
- ID3v2.4 structure: <https://id3.org/id3v2.4.0-structure>
- Vorbis comments: <https://xiph.org/vorbis/doc/v-comment.html>
- FLAC RFC 9639 §8.6: <https://www.rfc-editor.org/rfc/rfc9639.html>
- FLAC format overview: <https://xiph.org/flac/documentation_format_overview.html>
- MP4/iTunes atoms (Mutagen): <https://mutagen.readthedocs.io/en/latest/api/mp4.html>
- MP4 atoms (AtomicParsley): <https://atomicparsley.sourceforge.net/mpeg-4files.html>
- TagLib: <https://taglib.org/>, mapping: <https://taglib.org/api/p_propertymapping.html>
- AVFoundation metadata: <https://developer.apple.com/documentation/avfoundation/retrieving-media-metadata>
- AVMetadataIdentifier: <https://developer.apple.com/documentation/avfoundation/avmetadataidentifier>
- AVAssetExportSession.metadata: <https://developer.apple.com/documentation/avfoundation/avassetexportsession/metadata>
- MP4 metadata writing caveats: <https://nonstrict.eu/blog/2023/working-with-custom-metadata-in-mp4-files>
- iTunesLibrary framework: <https://developer.apple.com/documentation/ituneslibrary>
- MPMediaItem.hasProtectedAsset: <https://developer.apple.com/documentation/mediaplayer/mpmediaitem/hasprotectedasset>
- MusicKit: <https://developer.apple.com/documentation/musickit>
- Apple DPLA §D: <https://developer.apple.com/support/terms/apple-developer-program-license-agreement>
- iTunes Plus / DRM-free: <https://www.apple.com/newsroom/2009/01/06Changes-Coming-to-the-iTunes-Store>
- librosa beat_track: <https://librosa.org/doc/latest/api/generated/librosa.beat.beat_track.html>
- Essentia RhythmExtractor2013: <https://essentia.upf.edu/reference/std_RhythmExtractor2013.html>
- Essentia licence: <https://github.com/MTG/essentia>
- aubio tempo: <https://aubio.org/doc/latest/tempo_8h.html>
- BeatThis!: <https://github.com/CPJKU/beat_this>
- BeatThis! paper: <https://arxiv.org/abs/2407.21658>
- BeatThis! ONNX: <https://huggingface.co/Chris-Kode/beat-this-final0-onnx>
- beat-this-rs: <https://github.com/danigb/beat-this-rs>
- madmom licence: <https://github.com/CPJKU/madmom/blob/main/LICENSE>
- MIREX 2025 beat results: <https://music-ir.org/mirex/wiki/2025:Audio_Beat_Tracking_Results>
- Tempo estimation overview: <https://transactions.ismir.net/articles/10.5334/tismir.43>
- Essentia KeyExtractor: <https://essentia.upf.edu/reference/std_KeyExtractor.html>
- Camelot wheel: <https://mixedinkey.com/camelot-wheel/>
