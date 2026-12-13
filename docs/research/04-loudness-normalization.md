# 04 — Reliable loudness normalization (macOS, offline)

Status: research only. Labels: **[F]** verified fact (cited) · **[I]** inference · **[U]** unknown — needs user/PA context.

## Recommendation (answer first)

- Measure **ITU-R BS.1770 gated integrated loudness (LUFS)** per track, **offline at ingest**, full decode.
- Apply a **static linear gain** at playback: `gain = target − integrated`, clamped so **true peak ≤ ceiling**. Do **not** rewrite files.
- Defaults: **−16 LUFS** integrated · **−1.5 dBTP** ceiling · tolerance **±1 LU** · **track gain** (not album). All user-configurable.
- Measurement engine: **libebur128 (MIT)** embedded; FFmpeg `ebur128` CLI is an acceptable measuring pass. Avoid Essentia for this (AGPL-3.0).
- Do **not** run live auto-gain riding on the programme. A final true-peak limiter is optional safety only.
- Why: gated K-weighted LUFS is the same perceptual model every streaming service normalizes to, is robust across bass-heavy vs mid-heavy masters, and its gate ignores silence and quiet intros. [F]

---

## 1. Metrics compared

| Metric | What it measures | Silence / quiet intros | Genre robustness | Role |
|---|---|---|---|---|
| Sample peak | Highest sample value | — | none | Clip detection only |
| **True peak (dBTP)** | Inter-sample peak, ≥4× oversampled [F] | — | none | **Ceiling**, never a loudness target |
| RMS | Average power over a window | pull-down by silence | poor (no weighting) | Diagnostic |
| **LUFS integrated (BS.1770)** | K-weighted, 400 ms blocks, absolute gate −70 LUFS + relative gate −10 LU [F] | gate **ignores** silence/quiet blocks [F] | good | **Per-track normalization target** |
| LUFS short-term (3 s) | Sliding 3 s loudness (EBU Tech 3341) [F] | responds to silence | good | Transition/cut checks, live meter |
| LUFS momentary (400 ms) | 400 ms loudness [F] | responds | good | Limiter/metering |
| LRA (EBU Tech 3342) [F] | Loudness spread (LU) | — | describes dynamics | Flag highly dynamic tracks |
| ReplayGain 1.0 | Equal-loudness filter, ~50 ms RMS, 95th percentile, target 89 dB SPL [F] | statistical | fair | Legacy tags only |
| **ReplayGain 2.0** | BS.1770 measurement, **−18 LUFS** reference, track + album gain + peak tags [F] | inherits gate | good | Tag convention; player applies gain [F] |
| EBU R128 | −23 LUFS program, TP ≤ −1 dBTP, ±1 LU practical (±0.2 LU QC) [F] | gate | broadcast-oriented | Reference, **not** a music target |
| Apple Sound Check | Per-track loudness → metadata → raise/lower at playback, album or track mode [F]; ~−16 LUFS measured [I]; **no published stereo target, algorithm opaque** [F] | proprietary | good in practice [I] | Behavioral reference only |

**Verdict — which keeps adjacent songs perceptually consistent:** **gated integrated LUFS** is the best single per-track predictor; pair it with a **true-peak ceiling**. Peak and RMS fail on real music (two tracks can peak within 0.4 dB and differ by >20 dB in level [F]). [I] In a gym/PA the room EQ and subwoofer color the sound, but relative *level* consistency is preserved.

**Caveat for live transitions:** integrated LUFS equalizes the *whole track*. A cut or crossfade joins *specific moments*, whose short-term loudness can differ even when integrated loudness matches (quiet outro → loud intro). Equalize on integrated LUFS, then check the **3 s short-term** level at cut boundaries. This is the single most important design nuance for this app.

---

## 2. Offline pre-analysis vs live measurement

| | Offline (ingest, full decode) | Live (short-term meter → auto-gain) |
|---|---|---|
| Accuracy | Exact for the file; deterministic | Approximate; rides the programme |
| Latency | None at playback | Needs look-ahead; adds pumping risk |
| CPU | One decode pass per file, amortized | Continuous |
| Behaviour on intros/drops | Stable single gain | Gain jumps mid-song — jarring |
| Reliability for class | **High** | Low (reacts to music, fights drops) |

**[F]** Integrated LUFS is defined over a program and needs the whole file. Short-term (3 s) is the live meter. [F]
**[I]** A full-decode ebur128/libebur128 pass runs many× realtime on Apple Silicon; a few-thousand-track library is a background job (minutes to tens of minutes), cacheable by content hash. Measure real timings before promising a number. [U]

**True peak / boosting / clipping:** a quiet track normalized up can exceed 0 dBFS on inter-sample peaks. [F] Three policies:
1. **Cap gain** (`applied = min(target−I, ceiling−TP)`) — linear, transparent, may fall short of target. **Recommended default.**
2. **True-peak limiter** — reaches target, changes dynamics; opt-in.
3. **Skip + warn** — leave gain 0, surface "quiet track".

```text
gain_dB   = target_LUFS − integrated_LUFS
gain_max  = ceiling_dBTP − true_peak_dBTP
applied   = min(gain_dB, gain_max)     # linear only
shortfall = gain_dB − applied          # >0 ⇒ peak-limited, report it
```

---

## 3. Implementation options on macOS (offline)

| Option | License | Accuracy / reproducibility | Apple Silicon | Integration cost | Verdict |
|---|---|---|---|---|---|
| **libebur128** | **MIT** [F] | BS.1770 M/S/I + LRA + true peak, any sample rate [F] | builds arm64/universal (C) [I] | Low: C API via bridging header; decode with AVAudioFile or FFmpeg [I] | **Pick this** |
| **FFmpeg `ebur128` filter** | FFmpeg **LGPL-2.1+**; GPL only if built `--enable-gpl` [F] | Same BS.1770 class; `ebur128=peak=true` emits I/LRA/true-peak [F] | arm64 builds available [I] | Low: spawn + parse summary | **Acceptable measuring pass** |
| **FFmpeg `loudnorm` (render)** | same as FFmpeg [F] | Two-pass `linear=true` deterministic; falls back to **dynamic** if TP/LRA impossible [F]; dynamic upsamples to 192 kHz [F] | yes [I] | Medium | Optional render; not needed if gain applied at playback |
| **FFmpeg libs (libavfilter)** | same as FFmpeg [F] | as above | yes [I] | High (C ABI, IO callbacks) | Only if already linking FFmpeg |
| **Essentia `LoudnessEBUR128`** | **AGPL-3.0** [F] (commercial license available) | good | yes [I] | High (C++/Python, large deps) | **Avoid** for closed app unless licensed |
| **SoX** | GPL/LGPL per build | **applies** ReplayGain tags, does **not generate** them [F] | yes | Low | Not a measurement tool |
| Native BS.1770 (K-weight biquads + gating) | your code | correct if tested | yes | Medium + conformance testing | Reuse libebur128 instead (rung 2) |

**[F]** FFmpeg is LGPL-2.1+; bundling a static `ffmpeg` requires the LGPL checklist (source offer, dynamic link, license notice). [F] **libebur128 (MIT)** avoids that entirely — strongest reason to embed it.
**[F]** loudgain/rsgain/`ffmpeg-normalize` are higher-level RG2 wrappers; useful as reference or dev tools, not required in-product.
**[I]** macOS exposes no public LUFS API; Sound Check is opaque and not computable via AVFoundation. Measure independently.

**Reproducibility rule:** one engine, one pinned version, for every track. Store `engine+version` and the content hash with each measurement; re-measure when either changes. True-peak values differ slightly between oversampling implementations — keep ≥0.3 dB margin.

---

## 4. UX / controls + gain staging

Controls:
- **Target**: single integrated-LUFS target. Default **−16** (matches Apple's measured behavior, leaves dynamics). Gym/PA often wants hotter, but the right lever is the **PA master gain, not the normalization target** — normalization is relative, absolute SPL is set downstream. Range −20…−10. [I]
- **Tolerance band**: ±1 LU default; surface tracks outside it.
- **Per-track override**: trim dB, disable/lock, force album gain.
- **Track vs album gain**: **track** for a mixed workout playlist (each song equal); album only preserves intra-album dynamics, which is wrong for a class mix. [F semantics]
- **Jump warnings**: flag adjacent applied-gain delta > ~3 dB, and short-term level delta at cut/crossfade boundaries.
- **Peak-limited badge**: show when `shortfall > 0`.

**Gain staging order (decided):**
```text
decode → per-track normalize gain (linear)
       → user trim / per-cut trim
       → cuts (trim) + fades (envelope)
       → crossfade (equal-power, reserve ~3 dB headroom)
       → optional true-peak limiter (safety)
       → output
```
- Normalize the **full track before cuts**; do **not** re-measure on every edit (cost + instability).
- A cut removes material, so post-cut perceived loudness can drift from the measured value → expose a **per-cut trim**; do not silently re-normalize.
- Crossfade sums two tracks; matched integrated loudness makes the blend seamless, but the sum can exceed the ceiling → headroom and/or the final limiter.

---

## 5. Failure cases

| Case | Behavior | Mitigation |
|---|---|---|
| Highly dynamic classical | Integrated dominated by loud passages; gate keeps quiet parts quiet; boost hits TP ceiling → lands below target, high LRA [F]/[I] | Report shortfall; allow lower target or limiter; warn on high LRA |
| Brick-walled EDM (~−6 LUFS) | Gain is negative (turn down); safe; TP near 0 handled by attenuation [I] | No action; never boost above source |
| Quiet intro / outro | Gate ignores sub-threshold blocks → no huge boost, no silence skew [F] | Boundary short-term check for cuts; per-cut trim |
| Long silence / hidden gap | Gate ignores (absolute −70 LUFS) [F] | Fine; silent file needs a "no measurable loudness" guard |
| Digitally silent / near-silent file | Integrated undefined below gate | Detect, set gain 0, mark "not measurable"; never boost noise |
| Mono file | Channel weighting differs; loudnorm needs `dual_mono` [F] | Measure as mono correctly; don't fake stereo |
| Clipped source | Boosting won't recover; adds no headroom | Flag clipping; do not boost |
| Lossy source (MP3/AAC) | Decode TP differs from encode; AAC overshoot [I] | Keep TP margin (−1.5 dBTP), measure decoded PCM |

---

## 6. Recommended architecture

1. **Ingest (background, resumable):** decode each file once; libebur128 (or FFmpeg `ebur128`) → `integrated_lufs`, `true_peak_dbtp` (≥4×), `lra_lu`, channels, sample rate, engine+version, content hash.
2. **Gain:** `min(target − I, ceiling − TP)`. Persist `applied_gain`, `shortfall`, `peak_limited`.
3. **Playback:** apply `applied_gain` in the player graph (AVAudioEngine mixer volume / pre-gain node). Files untouched.
4. **Edits:** cuts/fades/crossfade operate on already-normalized audio, in the order above; per-cut trim available.
5. **Safety:** optional output true-peak limiter only.
6. **Cache** keyed by hash+engine; invalidate on either change.

---

## 7. Decisions this domain forces

1. Measurement engine: **libebur128 (MIT)** vs FFmpeg `ebur128` (LGPL). Pick one; pin version.
2. Target LUFS and tolerance (**−16 / ±1** proposed; gym may want hotter).
3. TP ceiling and policy: **cap gain** vs **limiter** (−1.5 dBTP proposed).
4. Track vs album default (**track** proposed).
5. Measure at ingest (full scan, cache) vs on demand.
6. Handling of peak-limited tracks (report vs limit vs lower target).
7. Gain-staging order relative to cuts/crossfade (normalize-then-cut proposed).

## 8. Risks

- Engine/version drift changes gains → pin and store provenance.
- Boost reveals noise / shifts tonal balance; no EQ in normalization.
- LUFS ≠ perceived loudness for extreme bass content; PA/sub may differ → tune with real classes. [I]
- Library scan time and disk I/O; must be background and resumable.
- Bundled FFmpeg ⇒ LGPL obligations; Essentia ⇒ AGPL. libebur128 avoids both.
- Cuts change effective loudness; pre-cut measurement can mismatch post-cut playback.
- True-peak estimation variance (~0.1–0.3 dB) → keep ceiling margin.

## 9. Grill-me questions (need user / PA context)

- **PA + room**: output SPL target, subwoofer, background noise? Determines whether −16 LUFS is loud enough or she needs hotter.
- **Exactness**: must every track be *identical* in loudness, or preserve some dynamics/album relationships?
- **Tolerance**: what delta is audible/acceptable in class — ±1 LU, ±2 LU?
- **Limiter**: is transparency non-negotiable (then accept peak-limited shortfall), or is a limiter acceptable?
- **Source files**: lossless or lossy (MP3/AAC)? DRM/Apple Music library out of scope?
- **Cut semantics**: hard trim or crossfade? Lengths? (Sets gain staging + headroom.)
- **Library size + formats**; **preview/cue** channel normalized too?
- **Apple Music**: does she expect to play DRM/streamed tracks, or local files only?

---

## Sources

- ITU-R BS.1770-5 (11/2023), *Algorithms to measure audio programme loudness and true-peak audio level* — https://www.itu.int/rec/R-REC-BS.1770
- EBU R 128-2023, *Loudness normalisation and permitted maximum level* — https://tech.ebu.ch/publications/r128 · https://tech.ebu.ch/docs/r/r128.pdf
- EBU Tech 3341 (metering) / Tech 3342 (loudness range) — https://tech.ebu.ch/publications/tech3341 · https://tech.ebu.ch/publications/tech3342
- ReplayGain 2.0 specification (Hydrogenaudio) — https://wiki.hydrogenaud.io/index.php?title=ReplayGain_2.0_specification
- ReplayGain overview (target 89 dB SPL / −18 LUFS, clipping) — https://wiki.hydrogenaud.io/index.php?title=ReplayGain
- Apple, *If music in Apple Music sounds quiet* (Sound Check) — https://support.apple.com/en-us/109331
- Apple Digital Masters technology brief — https://apple.com/apple-music/apple-digital-masters/docs/apple-digital-masters.pdf
- Apple Video and Audio Asset Guide (immersive −18 LKFS, −1 dBTP) — https://help.apple.com/itc/videoaudioassetguide/en.lproj/static.html
- FFmpeg filters: `loudnorm`, `ebur128` — https://ffmpeg.org/ffmpeg-filters.html#loudnorm
- FFmpeg license/legal — https://ffmpeg.org/legal.html
- libebur128 (MIT) — https://github.com/jiixyj/libebur128
- Essentia licensing (AGPL-3.0) — https://essentia.upf.edu/licensing_information.html
- SoX manual (applies, does not generate ReplayGain) — https://manpages.debian.org/testing/sox/sox.1.en.html
- loudgain (ReplayGain 2.0 tool) — https://github.com/Moonbase59/loudgain
