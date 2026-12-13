# 02 — Audio engine & playback (macOS, local, live-use)

Status: research only. Labels: **[F]** verified fact (Apple/primary source), **[I]** inference, **[U]** unknown / needs grill. Sources at end.

Scope: decoding "any standard audio file" offline; gapless/fades/cuts/seek/loop; output routing; engine options; preload + memory; background. Not: metadata/BPM (see sibling report), normalization algorithm (see sibling report), UI.

---

## 1. What AVFoundation / Core Audio decodes natively

macOS exposes decode via Core Audio (`AudioFile`/`ExtAudioFile`) and AVFoundation (`AVAudioFile`, `AVAudioPlayer`, `AVPlayer`). Native support is defined by the OS codec list, not by file extension.

**[F] Native file containers** (`AudioFileTypeID`, AudioToolbox): AIFF, AIFC, WAVE (incl. RF64/BW64/W64), CAF, MPEG-1 Layer 1/2/3 (`.mp1/.mp2/.mp3`), MPEG-4 / M4A / M4B (`aac`, `alac`), AAC-ADTS, AC-3, NeXT/Sun, Sound Designer II, AMR, FLAC (`kAudioFileFLACType = 'flac'`), LATM/LOAS. Source: Apple *Audio File Types*, `AudioFile.h`.

**[F] Native codec IDs** include `kAudioFormatLinearPCM`, `kAudioFormatMPEGLayer3`, `kAudioFormatMPEG4AAC` (+HE/LD/ELD), `kAudioFormatAppleLossless`, `kAudioFormatFLAC`, `kAudioFormatOpus` (all since macOS 10.13 / iOS 11), `kAudioFormatEnhancedAC3`, `kAudioFormatAPAC`. Source: Apple *Audio Format Identifiers*, `CoreAudioBaseTypes.h`.

**[F] FLAC is native for file playback** — `kAudioFileFLACType` exists; FLAC is listed among AVPlayer file types (UTI list includes `flac`). Source: Apple *Audio File Types*; WWDC20-10158 states FLAC/ALAC available "for file-based playback for quite some time."

### Support matrix

| Format | Container | Native? | Notes |
|---|---|---|---|
| PCM WAV/AIFF/CAF | WAVE/AIFF/caff | **[F] yes** | All PCM bit depths; RF64/W64 too |
| MP3 (MPEG-1 L3) | MP3 | **[F] yes** | |
| AAC (.m4a/.mp4/.aac) | M4A/MP4/ADTS | **[F] yes** | AAC-LC/HE/LD; xHE-AAC (USAC) since Catalina |
| ALAC | M4A/caff | **[F] yes** | |
| FLAC | flac/caff | **[F] yes** | 10.13+ |
| AC-3 / E-AC-3 | ac3/ec3/mp4 | **[F] yes** | |
| Opus (codec) | CAF / MP4 | **[F] ID exists; [I] file path uncertain** | `kAudioFormatOpus` exists, but **no Ogg container file type** — `.opus/.ogg` not openable via `AudioFile` |
| Ogg Vorbis | .ogg | **[F] no** | no Vorbis format ID; no Ogg file type |
| Ogg Opus | .ogg | **[F] no** (container) | `.ogg` container absent from `AudioFileTypeID` |
| WMA / WavPack / APE / MPC / DSD | — | **[F] no** | no native IDs |
| M4P (DRM/FairPlay) | M4P | **[F] decodes only with entitlement** | DRM not usable for arbitrary local files |

**Conclusion [I]:** Native covers the practical instructor set — MP3, AAC/M4A, ALAC, WAV, AIFF, FLAC. The only realistic gap is **Ogg (Vorbis/Opus)**, plus exotic lossless (APE/WavPack/WMA). If the user's library is Apple-Music-derived, Ogg is very unlikely. Treat Ogg/Opus as an optional FFmpeg fallback, not a core requirement. **[U]** actual codecs in her library.

---

## 2. Licensing implications per decode path

### AVFoundation / Core Audio (native) — **[F/I]**
- Part of macOS; app links Apple frameworks, no third-party license, no source-offer obligation. Codec patent licensing for MP3/AAC/ALAC is handled by Apple's OS in the playback path. **[I]** (standard platform assumption; not a legal opinion).
- Works fully offline. Zero bundle size for decoders. **[F]**
- Cannot play Ogg/Vorbis/Opus-in-Ogg, WMA, APE.

### FFmpeg / libav (fallback decoder) — **[F]** (`ffmpeg.org/legal.html`)
- Core license **LGPL-2.1-or-later**. Build **without** `--enable-gpl` and **without** `--enable-nonfree` to stay LGPL. Enabling GPL parts (`--enable-gpl`, e.g. libx264) makes the whole build GPL and forces your app GPL if distributed. `--enable-nonfree` makes binaries unredistributable.
- LGPL compliance (official checklist): dynamic linking preferred; **ship exact corresponding source even if unmodified**, on same server; state "uses FFmpeg under LGPLv2.1" in About + EULA; do not forbid reverse-engineering for debugging; don't obfuscate dylib names.
- **App Store nuance [F/I]:** static linking + Mac App Store sandbox makes §6 "user can relink" practically unverifiable → historical conflict (VLC). Dynamic framework inside the bundle is the conservative route. **Distribution channel is [U]** and changes the analysis.
- For a **direct-download / Developer ID + notarized** macOS app (not MAS), bundling signed FFmpeg dylibs with the source offer is straightforward. **[I]**
- Decode-only use (audio, no GPL codecs) stays LGPL. Audio decoders (Vorbis/Opus/WMA) are LGPL. **[F]**

### FFmpeg + other output/backends (SDL2/PortAudio)
- SDL2 = zlib; PortAudio = MIT. Both permissive, but neither is a complete decoder nor a gapless mixer; you still own the engine. **[I]** Not worth it on macOS vs Core Audio.

### BASS (un4seen) — **[F]** (`un4seen.com/bass.html`)
- Closed source. **Free for non-commercial only.** Commercial: Shareware €125 (product ≤€40), **Single Commercial €950** per platform (macOS), Unlimited €3,450. Per-platform; no royalties; updates included. Add-ons (BASSFLAC, BASS_FX) separate.
- Ships own decoders (MP3 via minimp3, Vorbis, FLAC add-on, Opus add-on). Reliable gapless + crossfade + sample-accurate + format breadth out of the box. **[I]**
- Licensing cost + closed-source dependency + vendor lock for a bespoke professional app. MP3 patent note historically required (now largely moot).

### FMOD (Firelight) — **[F]** (`fmod.com/legal`, `/licensing`)
- Closed source. Free for non-commercial/indie; **commercial tiers priced for games** ($2k/$6k/$18k, budget/revenue thresholds). Non-game products need a **custom license**. EULA is game-oriented. Mismatch for a desktop utility. **[I]** reject.

---

## 3. Gapless, crossfade, precise start/stop, seek, loop

### AVAudioEngine + AVAudioPlayerNode — **[F]** (Apple `AVAudioPlayerNode`, `AVAudioFile`)
- `scheduleBuffer(_:at:options:completionHandler:)` / `scheduleFile(_:at:completionHandler:)` / `scheduleSegment(_:startingFrame:frameCount:at:…)`.
- **Sample-accurate back-to-back [F]:** "If the `when` parameter is `nil` … if there are previous commands, the new one plays immediately following the last one." Scheduling on one player node's timeline is sample-contiguous → gapless, no timer jitter.
- **Gapless requires matching format [F/I]:** player-node buffers are assumed to be at the node's output format; file segments get rate-converted by the node "if necessary." For zero-gap across files with *different* sample rates/channels, convert to a common format (`AVAudioConverter`) or give each source its own player node into a `AVAudioMixerNode` (mixer does SRC/up-down-mix). **[F]** mixer "accepts input at any sample rate and … channel count and correctly upmixes or downmixes."
- **Cuts [F]:** `scheduleSegment(file, startingFrame:, frameCount:, at:)` plays an exact frame range from a file → this *is* the in-playlist trim/cut primitive; sample-exact.
- **Seek [F/I]:** no `seek` on the node; implement by `stop()` then `scheduleSegment` from the target frame. `AVAudioFile.framePosition` allows random-access reads. `stop()` unschedules and returns timeline to 0, so re-schedule explicitly.
- **Loop [F]:** `AVAudioPlayerNodeBufferOptions.loops` loops a buffer; loop a region by re-scheduling a segment buffer with `.loops`, or schedule the segment again before it ends. `AVAudioPlayerLooper`/`AVQueuePlayer` loop whole items, less useful for sub-song loops.
- **Fade / crossfade [I, built on F]:** not a one-call API. Reliable approaches: (a) pre-render the fade/crossfade envelope into PCM buffers (`AVAudioPCMBuffer`) and schedule the result — fully sample-accurate; (b) two player nodes + mixer, ramp per-bus `volume`; (c) AudioUnit parameter automation on the render thread (`AUParameterTree.scheduleParameterBlock`) for sample-accurate gain ramps. Timer-driven `volume` ramps are **not** sample-accurate — avoid for live transitions.

**Verdict [I]:** AVAudioEngine is the only native stack that gives sample-accurate segments + real crossfade + real-time mixing in one graph. This is the core fit.

### AVPlayer / AVQueuePlayer — **[F]** (Apple, WWDC21-10142, WWDC23-10238)
- `AVQueuePlayer` plays items "as gaplessly as possible," but gapless across *different* audio formats is not guaranteed; HLS gapless explicitly needs matching audio formats in each variant. Local heterogeneous files (MP3→FLAC 48k) can gap on format reconfig. **[F/I]**
- No native crossfade, no per-segment gain automation, no in-graph routing of cuts beyond `AVPlayerItem` in/out points (`forwardPlaybackEndTime` + `seek`), which are coarse relative to frame-accurate `scheduleSegment`.
- Strength: AirPlay 2 "enhanced audio buffering" is automatic with `AVQueuePlayer`. **[F]** WWDC23-10238.

### Core Audio HAL / AudioUnit (direct) — **[F]**
- Full control, lowest latency, render callbacks with frame counts, exact device access. But you build decoding, buffering, SRC, mixer, fades, scheduling yourself. Higher defect surface → conflicts with "stability ahead of features." **[I]**

### FFmpeg/libav + custom output
- You must implement the entire playback graph (ring buffers, SRC, output). Maximum format breadth, maximum code/risk. **[I]**

**Summary:** sample-accurate transitions = AVAudioEngine (native) or BASS (commercial). AVQueuePlayer is not sample-accurate across formats and lacks crossfade.

---

## 4. Output routing, latency, device switching, SRC

- **Built-in / USB / Thunderbolt audio: low, stable latency. [I]** `AVAudioIONode.presentationLatency` exposes hardware latency; total output latency ≈ `kAudioDevicePropertySafetyOffset` + `kAudioStreamPropertyLatency` + `kAudioDevicePropertyLatency` + `kAudioDevicePropertyBufferFrameSize` (in frames / sampleRate). **[F]** (Apple `presentationLatency`; Core Audio latency properties).
- **Bluetooth: high latency + profile switching. [F/I]** A2DP playback is buffered (tens–hundreds of ms); switching to HFP (mic) changes sample rate/channels and triggers engine reconfig, which can invalidate scheduled buffers (Apple Developer Forums reports completion handlers firing early on config change). Unreliable for live PA. **[F/I]**
- **AirPlay: ~2 s latency. [F]** Apple: "Using an AirPlay-enabled device for your audio content can result in a 2-second delay." Fine for background music, unusable for cueing to movement. **[I]**
- **Device switch mid-session: engine stops. [F]** `AVAudioEngineConfigurationChangeNotification`: when hardware channel count or sample rate changes, "the audio engine stops, uninitializes itself, and issues this notification. The nodes remain … with the previously set formats. The app must reestablish connections." Do not deallocate the engine inside the handler (deadlock). Rebuild graph / re-schedule playback. Apple's own guidance + community confirm scheduled buffers are lost.
- **SRC [F]:** `AVAudioMixerNode` performs SRC and channel up/down-mix; `AVAudioConverter` for explicit conversion; player-node buffers must match node output format or you get gaps/pitch errors. Mixer output by default tracks output-node format.
- **Live-PA recommendation [I]:** target wired/USB/Thunderbolt output; detect transport type via `kAudioDevicePropertyTransportType` (`builtin`, `usb`, `bluetooth`, `airplay`) and surface a warning for Bluetooth/AirPlay in live mode.

---

## 5. Candidate engines — comparison

| Engine | Format breadth | Gapless | Crossfade | Latency | Stability | Offline | License / signing | Maintenance |
|---|---|---|---|---|---|---|---|---|
| **AVAudioEngine** (AVAudioFile/PlayerNode/Mixer) | Native set (MP3/AAC/M4A/ALAC/WAV/AIFF/FLAC); no Ogg/WMA/APE | **Sample-accurate** on one node (matching fmt) | Manual (pre-render or AU automation) | Low | Apple-native, battle-tested | Yes | Apple frameworks; no 3rd-party | OS-updated |
| **AVQueuePlayer** | Native set via AVAsset | "As gapless as possible"; **not** sample-accurate across formats | No | Low–moderate | Apple-native | Yes | none extra | OS-updated |
| **Core Audio HAL/AudioUnit** | Whatever codecs you wire | Full control (you implement) | You implement | Lowest | High code risk | Yes | none extra | You maintain |
| **FFmpeg/libav + custom output** | Near-universal (Ogg/Opus/WMA/APE/DSD…) | You implement | You implement | Depends | Highest code/risk; LGPL duties | Yes | LGPL 2.1; dynamic-link + source offer; App Store caveat | You maintain; security updates |
| **BASS** | Very broad (MP3/OGG/FLAC/Opus/AAC/WMA + add-ons) | Yes | BASS_FX | Low | Mature, closed | Yes | Commercial €950/platform | Vendor |
| **FMOD** | Broad | Yes | Yes | Low | Mature, closed | Yes | Game-oriented; custom for non-game | Vendor |

---

## 6. Preloading / caching next track, memory bounds

- **PCM size formula [F math]:** `bytes = sampleRate × channels × bytesPerSample × seconds`. Float32 stereo 44.1 kHz = 352,800 B/s ≈ **21.2 MB/min**; 48 kHz ≈ 23.0 MB/min.
- **Do not fully decode classes. [I]** A 2-hour class at 44.1k float32 stereo ≈ **2.5 GB** RAM. Native `scheduleFile`/`scheduleSegment` stream+decode on demand, so only the working set is resident.
- **Preload strategy [I]:** keep the next track's first ~2–10 s decoded as `AVAudioPCMBuffer` to remove disc/decoder latency at the transition; schedule the next `scheduleSegment`/`scheduleFile` on a second player node via the previous one's `.dataPlayedBack` completion. Crossfade: start next node N ms early with gain ramps; pre-render the overlap.
- **Cache bound [I]:** cap decoded buffers per track (~10 s), not per class; free buffers on track advance. Songs themselves stay on disk (memory-mapped/streamed), never all-in-RAM.
- **Metadata/tagging** reads are cheap (`AVAsset`/`AVAudioFile.fileFormat`); unrelated to playback memory. Keep BPM/loudness analysis out of the audio render thread.

---

## 7. Background / throttle behavior

- **macOS ≠ iOS:** no background-suspend of an audio app the way iOS suspends; a desktop app keeps running. But **App Nap** can down-rank/throttle a non-foreground, non-audible app (priority + timer + I/O throttling). **[F]** Apple *Energy Efficiency Guide*.
- **Playing audio keeps you out of App Nap:** App Nap candidate only if "it isn't audible" (among other conditions). Audio output (and any held assertion) prevents napping. **[F]**
- **Defensive [I]:** while a class is playing, hold `ProcessInfo.beginActivity(options: .userInitiated …, reason:)` (optionally `.latencyCritical` for audio I/O) and end it on stop. Prevents App Nap during active playback and long preload/analysis. **[F]** `beginActivity` docs.
- Closing the lid / system sleep will stop output regardless — **[U]** whether the workflow ever sleeps the Mac mid-class; irrelevant if it doesn't.

---

## 8. Recommendation (ranked)

1. **AVAudioEngine + AVAudioFile/AVAudioPlayerNode/AVAudioMixerNode (native).** Best fit: sample-accurate `scheduleSegment` for cuts, gapless back-to-back scheduling, real crossfade via pre-rendered buffers or two-node mixer, SRC in the mixer, zero third-party license, offline, Apple-maintained stability. Add `AVAudioConverter` for mixed sample rates. This is the default engine.
2. **Hybrid: AVAudioEngine native + optional FFmpeg (LGPL, dynamic dylib) decode-to-PCM** *only if* the library actually contains Ogg/Vorbis/Opus/WMA/APE. Keeps core license-free; adds breadth where needed. Gate behind a real format scan **[U]**. Direct-download+notarization keeps LGPL simple; Mac App Store complicates §6.
3. **Core Audio HAL/AudioUnit direct** — only if sub-10 ms cue latency or device-exclusive control is proven necessary. Not justified for playlist playback; high defect surface.
4. **BASS** — strongest "batteries-included" gapless+crossfade+breadth, but closed-source and €950/platform commercial. Choose only if engine build time dominates and closed dependency is acceptable. Reject for a bespoke app that values control.
5. **AVQueuePlayer** — simplest gapless for uniform formats and best AirPlay buffering, but not sample-accurate across formats and no crossfade. Use only as an optional AirPlay/cast path, not the primary engine.
6. **FFmpeg/libav + custom output** — maximum breadth, maximum risk/licensing work. Only as the decode layer under (2), not as the engine.
7. **FMOD** — game-oriented licensing; reject.

---

## 9. Decisions this domain forces

- **Engine = AVAudioEngine** (native) as primary; decide now whether format breadth justifies an FFmpeg decode fallback — this is the single biggest scope/licensing fork.
- **Gapless/crossfade strategy:** sample-accurate via pre-rendered buffers (recommended for live reliability) vs two-node mixer gain ramps. Pick one before build.
- **Cut model:** frame-accurate `scheduleSegment` (trim points in frames, not seconds) — commits the data model to frame/sample positions.
- **Distribution channel** (Developer ID direct vs Mac App Store) — decides whether FFmpeg is low-risk (direct+notarize) or high-risk (MAS static-link).
- **Output policy:** warn/block Bluetooth+AirPlay in live mode; require wired/USB. Affects UX and "stable" acceptance criterion.
- **App Nap defense:** hold a `ProcessInfo` activity during playback/analysis.

## 10. Risks

- **Format gap** (Ogg/Opus/WMA/APE) if her library is non-Apple-sourced — **[U]**, could force FFmpeg.
- **Heterogeneous sample rates** across files → gaps if not converted; must normalize to the engine graph format.
- **Device switch mid-class** drops scheduled audio; recovery must be tested (rebuild graph, resume at correct position) or a live class cut out.
- **Bluetooth/AirPlay latency** could make cueing unusable; users may not know their speaker is wireless.
- **FFmpeg LGPL/App Store** compliance if that path is chosen; **BASS €950** + closed dependency otherwise.
- **App Nap** could throttle analysis/preload if no activity assertion held while not yet audible.
- **DRM/FairPlay** files (M4P/Apple Music downloads) are not playable as local files without entitlement — **[U]** whether her library has them (ties to sibling "sources/DRM" report).

## 11. Grill-me questions

1. What codecs are actually in her library — all Apple-Music/AAC/MP3, or is there Ogg/FLAC/WAV from elsewhere? (Decides native-only vs FFmpeg.)
2. Distribution: direct download + notarize, or Mac App Store? (Decides FFmpeg risk, sandbox.)
3. What do "cuts" and "transitions" mean precisely — hard trim, fade-out, or overlapping crossfade? Overlap length? (Decides scheduleSegment vs pre-rendered crossfade.)
4. Live output hardware: wired/USB PA, or does she use Bluetooth/AirPlay speakers? Is cueing latency (vs music-only) required?
5. Does she edit/skip/reorder *during* a class, or is the set fixed before start? (Mid-class edits raise device-switch/seek risk.)
6. Is sub-10 ms response needed for cue buttons, or is ~50–100 ms acceptable?
7. Acceptable commercial spend: €0 (native/hybrid) vs ~€950 one-time (BASS)?
8. Must the app keep playing reliably if the Mac display sleeps / lid closes, or is the machine always open during class?

---

## Sources

- Apple, *Audio File Types* (AudioToolbox) — https://developer.apple.com/documentation/audiotoolbox/1576497-audio-file-types
- Apple, *AudioFileTypeID* — https://developer.apple.com/documentation/audiotoolbox/audiofiletypeid
- Apple, *Audio Format Identifiers* — https://developer.apple.com/documentation/coreaudiotypes/audio-format-identifiers
- Apple, *kAudioFormatFLAC* — https://developer.apple.com/documentation/coreaudiotypes/kaudioformatflac
- Apple, *kAudioFormatOpus* — https://developer.apple.com/documentation/coreaudiotypes/kaudioformatopus
- Apple, *kAudioFormatAppleLossless* — https://developer.apple.com/documentation/coreaudiotypes/kaudioformatapplelossless
- Apple, *AVAudioFile* — https://developer.apple.com/documentation/avfaudio/avaudiofile
- Apple, *AVAudioEngine* — https://developer.apple.com/documentation/avfaudio/avaudioengine
- Apple, *AVAudioPlayerNode* — https://developer.apple.com/documentation/avfaudio/avaudioplayernode
- Apple, *scheduleBuffer(_:at:options:completionHandler:)* — https://developer.apple.com/documentation/avfaudio/avaudioplayernode/schedulebuffer(_:at:options:completionhandler:)
- Apple, *AVAudioPlayerNodeBufferOptions* — https://developer.apple.com/documentation/avfaudio/avaudioplayernodebufferoptions
- Apple, *AVAudioMixerNode* — https://developer.apple.com/documentation/avfaudio/avaudiomixernode
- Apple, *mainMixerNode* — https://developer.apple.com/documentation/avfaudio/avaudioengine/mainmixernode
- Apple, *AVQueuePlayer* — https://developer.apple.com/documentation/avfoundation/avqueueplayer
- Apple, *AVAudioEngineConfigurationChangeNotification* — https://developer.apple.com/documentation/avfaudio/avaudioengineconfigurationchangenotification
- Apple, *AVAudioIONode.presentationLatency* — https://developer.apple.com/documentation/avfaudio/avaudioionode/presentationlatency
- Apple, *AVAudioSession.outputLatency* (AirPlay ~2s) — https://developer.apple.com/documentation/avfaudio/avaudiosession/outputlatency
- Apple, *kAudioDevicePropertyLatency* — https://developer.apple.com/documentation/coreaudio/kaudiodevicepropertylatency
- Apple, *kAudioDevicePropertySafetyOffset* — https://developer.apple.com/documentation/coreaudio/kaudiodevicepropertysafetyoffset
- Apple, *ProcessInfo.beginActivity(options:reason:)* — https://developer.apple.com/documentation/foundation/processinfo/beginactivity(options:reason:)
- Apple, *Energy Efficiency Guide — Extend App Nap* — https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/AppNap.html
- Apple, *Energy Efficiency Guide — Prioritize Work at the App Level* — https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/PrioritizeWorkAtTheAppLevel.html
- Apple WWDC20-10158, *Deliver a better HLS audio experience* (FLAC/ALAC) — https://developer.apple.com/videos/play/wwdc2020/10158
- Apple WWDC21-10142, *Transition media gaplessly with HLS* — https://developer.apple.com/videos/play/wwdc2021/10142
- Apple WWDC23-10238, *Tune up your AirPlay audio experience* — https://developer.apple.com/videos/play/wwdc2023/10238
- Apple WWDC15-507, *What's New in Core Audio* (mixer SRC) — https://developer.apple.com/videos/play/wwdc2015/507
- FFmpeg, *License and Legal Considerations* — https://ffmpeg.org/legal.html
- FFmpeg, *LICENSE.md* — https://github.com/FFmpeg/FFmpeg/blob/master/LICENSE.md
- Un4seen, *BASS* (formats + pricing) — https://www.un4seen.com/bass.html
- Firelight, *FMOD Legal* — https://www.fmod.com/legal ; *FMOD Licensing* — https://www.fmod.com/licensing
