# 01 — UI/UX and live fitness-class workflow

Domain: UI/UX + live class operation for a local macOS playlist app, one instructor, high-demand settings.
Status: research only. Evidence labels: **FACT** (primary/reputable source cited), **INFERENCE** (derived), **UNKNOWN** (needs grill/validation).

Related: `RESEARCH-BRIEF.md`. Scope here is workflow + interface, not codec/loudness DSP (see sibling reports).

---

## 1. User model and jobs-to-be-done

Primary user (FACT, brief): one fitness instructor, macOS, builds class playlists, extremely low tolerance for failure.

**Before class (build / prepare)**
- Build a playlist for a class format; order = class structure. (FACT, brief)
- Reuse a past class as a starting point; duplicate, swap tracks, keep structure. (INFERENCE from common instructor practice + Press Play and Go "reorder/delete/add", §3)
- Set timed segments: work/rest, weight-change breaks, cooldown; countdown cues. (FACT for commercial fitness tools, §3; need to confirm required here — UNKNOWN)
- Cut/trim songs so transitions are simple (in-line cuts). (FACT, brief)
- Level loudness across tracks so nobody runs to the mixer. (FACT for commercial tools, §3; exact target UNKNOWN)
- Confirm every track exists and will play before the class starts. (INFERENCE — "next-track certainty" is central)
- Rehearse transitions (audition the join). (INFERENCE from DJ prep flow, §3)

**During class (live)**
- Play/pause/skip reliably, first tap, every time. (INFERENCE, but see instructor failure reports §3)
- Know with certainty what plays next and when. (INFERENCE; matches DJ "pre-trigger" concept §3)
- Adjust volume fast; sometimes duck music to talk. (INFERENCE; fitness tools expose cooldown/duck, §3)
- Recover from a wrong tap without stopping the class. (INFERENCE)
- Operate hands-free / eyes-off / big controls while coaching. (INFERENCE; UNKNOWN whether pedal/remote wanted)
- Read current track + remaining time from a distance, in low light. (FACT that fitness tools ship large class-facing timers, §3; exact distance UNKNOWN)
- Survive sleep, cable/device change, missing file without silence. (FACT that macOS audio engine drops on device change/sleep, §4)

**After class (retro)**
- See what played, actual duration vs planned. (INFERENCE)
- Save/copy the class as a template for next time. (INFERENCE)
- Fix what went wrong (bad cut, loud track) for next run. (INFERENCE)

**Priorities (FACT, brief):** stability and reliability above feature breadth. This constrains every screen: fewer states, explicit next-track, no silent autoplay failure.

---

## 2. What existing tools do well / badly

### Apple Music (macOS) — the inciting tool
- **FACT**: Transitions are `AutoMix` (default on Apple silicon + subscription) or `Crossfade` with a seconds slider; AutoMix unavailable on Intel Macs; both unavailable with hi-res lossless; `Prefer HDMI Passthrough` disables transitions. [Apple: transition songs](https://support.apple.com/guide/music/transition-songs-muse5e9ec085/mac) · [Apple: AutoMix/Crossfade](https://support.apple.com/en-us/105067)
- **FACT**: Playback shortcuts: `Space` play/pause, `←/→` previous/next, `⌘↑/↓` volume, `⌘L` show current. [Apple: Music shortcuts](https://support.apple.com/guide/music/keyboard-shortcuts-mus1019/mac)
- **FACT**: Crossfade is unavailable over AirPlay when using the Music app. (Secondary, tested on macOS 26.x) [Sunroom](https://thesunroom.app/blog/gapless-playback-mac/)
- **INFERENCE**: AutoMix/crossfade are *global consumer* transitions, not per-join fixtures. No per-transition control, no "this join only", no class segment timing. Weak fit for choreographed classes.
- **FACT (Apple platform)**: Apple Music subscription tracks are DRM-protected; `MPMediaItem.assetURL` is nil for subscription items, so they cannot be fed into `AVAudioEngine`/`AVAudioFile` for analysis, cut, or normalization. Only owned/imported files expose a URL. [MusicKit](https://developer.apple.com/musickit/) · [SO: Apple Music + AVAudioEngine](https://stackoverflow.com/questions/36167852/apple-music-avaudioengine-in-swift) · [kadr-audio](https://github.com/SteliyanH/kadr-audio)
- **INFERENCE**: This alone forces a product decision: a custom cut/normalize/BPM app can only operate on DRM-free local files. Subscription streaming is out of scope for the core value.

### Spotify
- **FACT**: `Crossfade` (Premium, slider), `Automix` (beat-matched, "select playlists" only), `Gapless playback`; not settable over Spotify Connect; crossfade absent from web player. [Spotify: transitions](https://support.spotify.com/us/article/tracks-transitions/)
- **FACT**: Local files can be added on desktop but have known playlist/add failures and can't play over Connect. [Spotify: local files](https://support.spotify.com/us/article/local-files/) · [community report](https://community.spotify.com/forum/en/discussion/5962725/cant-add-local-files-to-an-existing-spotify-playlist)
- **INFERENCE**: Automix is not user-controllable per transition; local-file handling is the exact fragile path an instructor would hit. Bad fit for "press play and never touch it".

### DJ apps (djay Pro, Rekordbox, Serato) — the pro reference
- **FACT (djay)**: Up to 16 cue points/track, saved with track; **pre-trigger**: hold `Shift` + control and the action fires at the end of the current section; quantize; user-editable shortcut sets. [djay cue points](https://help.algoriddim.com/user-manual/djay-pro-mac/mixing/cue-points/cue-points) · [pre-trigger](https://help.algoriddim.com/user-manual/djay-pro-mac/performance-tools/pre-triggering/cue-points-play-loops) · [shortcuts](https://help.algoriddim.com/user-manual/djay-pro-mac/settings/keyboard-mouse)
- **FACT (Serato)**: "Protect Library" locks library and prevents accidental track/crate deletion and tag edits (≤3.3.5). [Serato: Library Display](https://support.serato.com/hc/en-us/articles/223364427-Library-Display)
- **FACT (NCH Zulu)**: "Safe Live Mode" enumerates what a live player blocks while audible — load onto playing deck, delete playing track, clear playlist, edit BPM of playing track, change volume, open options, quit. [Zulu Safe Live Mode](https://help.nchsoftware.com/help/en/zulu/win/safemode.html)
- **FACT (Rekordbox)**: export vs performance mode; Dual Player auditions a transition before the gig; memory cues vs hot cues; `Eject/Load Lock` prevents loading onto a playing deck; Auto Gain; audio buffer tradeoff. (Secondary but detailed) [Club Ready guide](https://www.clubreadydjschool.com/tribe-talk/dj-gear-and-software/rekordbox-7-the-ultimate-guide-for-djs-in-2025) · [djtechreviews](https://djtechreviews.com/guides/tutorials/rekordbox-dj-tips)
- **FACT**: Rekordbox/Serato historically lacked global undo for playlist deletion; users report losing hours of prep. (Community, vendor-confirmed absence) [Pioneer forum](https://community.pioneerdj.com/hc/en-us/community/posts/22978746115225-Undo-function)
- **INFERENCE (what to steal)**: pre-trigger/queue (certainty), safe-live lock (no accidental edit), non-destructive cue/cut model, dual-player audition, explicit undo. **What to drop**: decks, crossfader, FX, beatmatching — feature breadth is a stability liability for this user.

### Fitness-class music tools — closest domain match
- **FACT (vendor claims, Press Play and Go)**: timed pauses between tracks with audible countdown, all tracks volume-levelled, large class-facing timer counting up/down, auto pre/post-class music, choreography per track, offline playback (no streaming), playlist reorder/swap, reuse of class formats. [Press Play and Go](https://www.pressplayandgo.app/)
- **FACT (vendor, Set4Play)**: BPM/artist/year/length search, interval/crossfade mixing, section volume, offline playback app, choreography notes synced to music. [Set4Play](https://gymmusic.com/en/set4play-for-instructors/)
- **FACT (vendor, Power Music / Pure Energy)**: 32-count albums, tempo change, interval timers, import device music. [Power Music](https://www.powermusic.com/power-music-now-app) · [Pure Energy](https://pureenergymusic.com/features/)
- **FACT (user report, r/lesmills)**: Les Mills Releases app "crashed during every class"; Spotify local-file playback "works, but … can't add breaks between tracks, sometimes it decides it won't autoplay the next song, … then says this track is not available". [Reddit thread](https://www.reddit.com/r/lesmills/comments/1pracrq/instructors_which_app_do_you_use_to_play_music/)
- **FACT (Les Mills)**: tempo is chosen to match training goal (e.g. warm-up 100–120 BPM). [Les Mills: workout music](https://www.lesmills.com/us/articles/workout-music)
- **INFERENCE**: The domain has already converged on the required UX: **timed segments, volume leveling, big timer, offline, choreography notes, no silent autoplay**. Our differentiator is local file ownership + in-line cuts + BPM on arbitrary files.

---

## 3. Platform facts that shape the UI

- **FACT**: `AVAudioEngine` stops and uninitializes on input/output channel-count or sample-rate change, posting `AVAudioEngineConfigurationChange`; don't deallocate inside the handler. [Apple doc](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange)
- **FACT**: Notification does not fire when the engine isn't running, and may be missed on some device changes; apps must also watch CoreAudio device list/default-device. (Secondary, corroborated) [SO](https://stackoverflow.com/questions/78536093/swift-macos-avaudioengineconfigurationchangenotification-sometimes-not-getti)
- **INFERENCE (required)**: Live mode must assume audio can die on device change or wake and must show a recoverable state, not silence.
- **FACT**: On wake, USB/BT devices re-enumerate; stable identifier is `kAudioDevicePropertyDeviceUID`, not `AudioDeviceID`; debounce device events. (Secondary engineering evidence) [thock DeepWiki](https://deepwiki.com/kamillobinski/thock/5.6-sleepwake-recovery-and-device-reconnection) · [ghost-pepper #87](https://github.com/matthartman/ghost-pepper/issues/87)
- **FACT**: Bluetooth adds ~150–270 ms (SBC) / less with AAC; AirPlay buffers ~1.3–2 s. Airfoil: AirPlay ≈2 s, Bluetooth up to 2 s. [Theodore HQ](https://www.theodorehq.com/chorus/blog/posts/mac-audio-delay-lag-fix) · [Rogue Amoeba](https://rogueamoeba.com/support/knowledgebase/?showArticle=Airfoil-AudioLatency) · [Consort](https://consortaudio.com/blog/fix-wireless-speaker-delay-video-lip-sync-macos/)
- **INFERENCE**: Beat-level cue/preview over wireless is unusable; the app should mark BT/AirPlay outputs "not for cue", keep cue on wired/headphones, and warn before going live.
- **FACT**: Resolved security-scoped bookmarks don't auto-grant access; call `startAccessingSecurityScopedResource()`, handle stale bookmarks, entitlement `com.apple.security.files.bookmarks.app-scope`. [Apple: sandbox file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)
- **INFERENCE**: "File moved/renamed" is a normal state, not an error page; UI needs relink.

### Accessibility / input standards (FACT)
- WCAG 2.2 **2.5.8 Target Size (Minimum)** AA: 24×24 CSS px or sufficient spacing; **2.5.5** enhanced 44×44. [W3C WCAG 2.2](https://www.w3.org/TR/WCAG22/) · [Understanding 2.5.8](https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html)
- Apple HIG: macOS default 13 pt, minimum 10 pt; support text enlargement (≥200%); contrast 4.5:1 normal, 3:1 large/bold; don't convey info by color alone; support Full Keyboard Access; don't repurpose standard shortcuts; modifier order Control, Option, Shift, Command; avoid Control as app modifier. [HIG Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) · [HIG Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards)
- HIG Alerts: ≤3 buttons; don't alert for undoable/common actions; don't alert at startup — prefer inline status. [HIG Alerts](https://developer.apple.com/design/human-interface-guidelines/alerts) · [HIG Feedback](https://developer.apple.com/design/human-interface-guidelines/feedback)
- **FACT**: Media keys / Control Center integration via `MPNowPlayingInfoCenter.playbackState` + `MPRemoteCommandCenter` (macOS 10.12.2+); one authoritative owner; publish real state. [Apple MPNowPlayingInfoCenter](https://developer.apple.com/documentation/mediaplayer/mpnowplayinginfocenter) · [lifecycle note](https://danielcosenza.com/posts/mac-now-playing-remote-command-lifecycle/)
- **INFERENCE**: F7/F8/F9 are the "hands-free-ish" path instructors already know; wire them and Space/arrows before inventing new chords.

---

## 4. Proposed screens / flows (text sketches)

Design principle: **two modes, not one compromised UI.** Build mode = dense pro tool. Live mode = kiosk. Same data, different shell. (INFERENCE from DJ "export vs performance" split + fitness tool "teach" mode; §2)

Global: three top-level areas — `Library`, `Playlists`, `Live`. Live is a distinct full-window state, not a panel.

### 4.1 Library / ingest

```
┌ Library ──────────────────────────────────────────────── [Add folder] [Rescan] ┐
│ Folders            │ Tracks (table, multi-select)                              │
│ ▸ All              │ Title        Artist      BPM   Dur    LUFS   Status       │
│ ▸ Classes          │ …            …           128   3:42   -15.8  ● Ready      │
│ ▸ Music            │ …            …           --    4:10   --     ◐ Analyzing  │
│                    │ …            …           126   3:05   -16.1  ⚠ Missing    │
├────────────────────┴───────────────────────────────────────────────────────────┤
│ Inspector: Title/Artist/Album · BPM [tap  ⟳] · duration · loudness · format   │
│            Path: /Users/…/track.mp3            [Reveal] [Relink…]              │
└────────────────────────────────────────────────────────────────────────────────┘
```

- Ingest is **watch-folder + drag-drop**; analysis (BPM, LUFS, peaks) runs in a background queue with determinate progress; rows fill in. (INFERENCE; BPM/LUFS timing is sibling report)
- BPM is **never blocking**: shows `--` → value with confidence dot → editable by tap. Tempo detectors make octave errors (FACT: octave/double-tempo is the most common failure class; ~80% accuracy on constant-tempo music without metrical-level insistence). [Gouyon et al.](https://doi.org/10.1109/tsa.2005.858509) · [Zapata & Gómez](https://mtg.upf.edu/system/files/publications/Audio_tempo_comparison_Zapata_Gomez.pdf)
- Status vocabulary: `Ready` / `Analyzing` / `Missing` / `Corrupt` / `Unsupported`. Never a modal on import.
- Empty state: large drop target + "Add a folder of music" + "Import will analyze tempo and loudness offline."

### 4.2 Playlist build (class structure)

```
┌ Class: Tue 18:00 — BODYPUMP ───────────── total 54:10  target 55:00  −0:50 ┐
│ Library (search/filter) │ Playlist (ordered)                              │
│ [bpm 120-130 ▾]         │ 1  Track A                3:42   cut 0:08–3:20  │
│ …                       │ 2  ⏸ Rest / change weights 1:00  ▲countdown      │
│                         │ 3  Track B                4:10   cut 0:00–3:55  │
│                         │ …                                               │
├─────────────────────────┴─────────────────────────────────────────────────┤
│ [Duplicate] [Save as template] [Audition join] [Go Live ▸]                 │
└────────────────────────────────────────────────────────────────────────────┘
```

- Two-pane drag-reorder; playlist is a **list of items**, not just files: track, rest/segment, cue marker. (INFERENCE; matches fitness-tool timed pauses, §2)
- Header clock: planned total vs target class length, live remaining. Flags overrun in amber, never auto-cuts. (INFERENCE)
- Reuse: `Duplicate`, `Save as template`, `From last class`. (INFERENCE from "reuse/keep structure" JTBD)
- Reorder is keyboard-capable: `⌥↑/↓` move item, `⌘D` duplicate. (INFERENCE; HIG modifier ordering)
- Destructive ops reversible: delete shows inline `Undo` toast, not an alert. (INFERENCE; HIG Alerts says don't alert for undoable actions)

### 4.3 Cut editing surface

```
┌ Track: "…"   BPM 128   full 3:42   result 3:12 ───────────────────────────┐
│ overview waveform [====================================================]  │
│ detail  [ in ▼──────── audio ────────▼ out ]   snap: 1/4 beat ▾          │
│ fade-in 0.0s ────●────  fade-out 0.3s ──●────  [x] crossfade w/ next 4s  │
│ [▶ audition join  ←8s | +8s→]   [Reset]                                   │
└────────────────────────────────────────────────────────────────────────────┘
```

- Non-destructive: source untouched; cut stored as metadata (in/out/fades). (INFERENCE — required for trust/recovery)
- Audition the join (8 s before → 8 s after) mirrors Rekordbox Dual Player (FACT, §2). This is the pre-class "certainty" step.
- Snap to beat grid optional; ambiguous BPM means grid may be wrong → allow free positioning. (INFERENCE from BPM error fact)
- Keys: `I` set in, `O` set out, `Space` audition, `[`/`]` nudge, `Delete` reset. (INFERENCE; pairs with standard text-editor `I/O`)
- Show resulting duration + whether it still fits the segment.

### 4.4 Live / play mode (kiosk)

```
┌ LIVE ─────────────────────────────────────────────── output: Studio 24-bit ┐
│                                                                            │
│              NOW   Track B — Artist                                        │
│              01:12 elapsed          02:58 remaining      (class-facing)    │
│              [=================●=========================]                 │
│                                                                            │
│   ⏮ Prev      ⏯ Pause        ⏭ Next        🔉 −   🔊 +     ⏸ Duck          │
│                                                                            │
│   NEXT: Track C — Artist         starts in 0:12   ● ready                  │
│   Class 38:20 / 55:00                                        [🔒 Editing off]│
└────────────────────────────────────────────────────────────────────────────┘
```

- **Next-track certainty is a first-class element**: always names the next item and its countdown. Never rely on silent autoplay. (FACT: instructor hit exactly this, §2)
- Transport controls are large (≥44 px, ideally much larger; INFERENCE + HIG/WCAG baseline), spaced to avoid mis-tap, keyboard + media-key driven.
- **Editing is locked** in live mode. Unlock = hold-to-confirm ("Editing off" pill → hold 1s). Prevents accidental drag/delete. (FACT model: Safe Live Mode / Protect Library, §2)
- Volume: one big master + "Duck" (talk-over) toggle; no fine fader as primary control. (INFERENCE from fitness-tool cooldown/duck, §2)
- **Back = restart current track from its cut-in**, not undo an edit. `⌘Z` is build-mode only. (INFERENCE — separates performance recovery from edit history)
- Output device shown by name; if it changes, pause + "Audio moved to <device> — Resume" (see §5).
- Optional second/class-facing window or fullscreen: giant track name + timer + progress, no BPM/waveform clutter. (INFERENCE; vendor tools ship class-facing timer, §2)

### 4.5 Keyboard map (proposed; respects HIG)

| Key | Action | Note |
|---|---|---|
| `Space` | Play / pause | matches Apple Music, §2 |
| `←` / `→` | Previous / next track | matches Apple Music, §2 |
| `⇧←` / `⇧→` | Seek −10 s / +10 s | |
| `↑` / `↓` | Volume up / down | matches Apple Music `⌘↑/↓` intent |
| `1`–`9` | Jump to cue/segment | DJ muscle memory, §2 |
| `N` | Show / pre-trigger next | |
| `Esc` | Exit live (confirm) | |
| `⌘Z` / `⇧⌘Z` | Undo / redo (build only) | don't repurpose, HIG |
| `I` / `O` | Set cut in / out | cut editor only |

Avoid `Control` as an app modifier (HIG). All controls reachable by Full Keyboard Access; visible focus ring.

### 4.6 Accessibility baseline

- Targets ≥24×24 (AA); transport ≥44×44. (FACT WCAG)
- Contrast ≥4.5:1 body text, ≥3:1 large; test Increase Contrast + dark. (FACT HIG)
- State conveyed by icon + text + position, not color alone (playing / queued / error). (FACT HIG)
- Text scales to ≥200%; live-mode timer has its own size control. (FACT HIG; INFERENCE for layout)
- VoiceOver labels on transport and track change; `Reduce Motion` honored (no bouncing/looping decoration). (INFERENCE from HIG)
- No time-limited interactions; countdowns are informational, not required input. (INFERENCE)

---

## 5. Failure-mode UX

Rule: **the class must not stop because the app did.** Every failure has a visible, pre-decided outcome. (INFERENCE; stability is the acceptance criterion, brief)

| Failure | Detection | UX behavior | Rationale |
|---|---|---|---|
| Missing file at build | bookmark resolve + stat | Row `⚠ Missing`, `Relink…` / `Relink folder`; playlist shows count | Relink is normal, not fatal (FACT sandbox, §3) |
| Corrupt / unsupported codec | decode probe on ingest | Row `Corrupt/Unsupported`, excluded from playable; explain format | Catch at import, not at play (INFERENCE) |
| Missing/corrupt at play | pre-flight + at-load check | Keep current audio; show red inline banner; policy: skip after ≤1.5 s or stop — **must be configured, not guessed** | Silence is worst outcome (INFERENCE) |
| Accidental edit during playback | mode flag | Live mode read-only; edits require leaving live; undo scope separated | Pattern proven by Safe Live/Protect Library (FACT §2) |
| Mistaken tap | hit-area design | Large spaced targets; destructive actions confirm; **back = restart track** | (INFERENCE + WCAG/HIG) |
| Laptop sleep / lid | `NSWorkspace.willSleep/didWake`, power assertion | Block idle sleep during live; on wake `pause` + "Resume class?" + rebuild engine | Engine invalidated on wake (FACT §3) |
| Output device change | `AVAudioEngineConfigurationChange` + CoreAudio listeners | Pause, name the new device, require Resume; remember preferred device by UID | Silent reroute = wrong room/silence (FACT §3) |
| Wireless output | route type query | Warn before live: "Bluetooth/AirPlay adds latency; cue unavailable"; cue only on wired | 150 ms–2 s latency (FACT §3) |
| Disk unmounted / moved | bookmark stale / stat fail | "Volume not mounted" state, keep playlist, offer relink | (FACT sandbox) |
| Class overrun | playlist clock | Amber "−0:50 over target"; no auto-stop | Instructor decides (INFERENCE) |
| Crash / relaunch | journal + last-state | Reopen to "Resume at Track B 01:12?"; never auto-play on launch | Don't alert at startup; offer resume (HIG) |

Empty states: Library → drop zone; Playlist → "Pick tracks from the library"; Live with empty playlist → `Go Live` disabled with reason text, not an alert. (INFERENCE; HIG)

---

## 6. Fit-for-purpose visual design

Verdict: **hybrid — dense pro tool in Build, radically simple kiosk in Live.** One UI cannot serve both; a "consumer-simple everything" loses cut precision, a "DJ-dense everything" is unsafe on stage. (INFERENCE from §2 split)

Requirements (requirements, not mockups):
- **Density by mode.** Build: tables, waveforms, inspector, multi-select, keyboard-first, information-dense but aligned. Live: ≤8 controls, one dominant timer, no tabs, no scrolling.
- **Dark-first** for dim studios; still meet 4.5:1; support Increase Contrast. Gray-on-black is a known low-vision trap (FACT HIG). [Apple contrast criteria](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/sufficient-contrast-evaluation-criteria/)
- **Class-facing legibility.** Timer/track name must scale with window and be validated at the real viewing distance (UNKNOWN distance). Use tabular numerals; avoid thin weights. (INFERENCE; vendor "large timer seen by class", §2)
- **State color discipline.** One accent = playing, one = next/queued, one = warning; never color alone. (FACT HIG)
- **Immediate feedback.** Every transport action reflects in <100 ms perceived (state change, not animation). (INFERENCE)
- **No decorative motion** in Live; motion only for progress/countdown, and honor Reduce Motion. (INFERENCE)
- **Error surfaces inline**, not modal, except true data-loss confirmations. (FACT HIG Alerts/Feedback)
- **Provenance visible**: file path, format, sample rate, loudness — a pro tool shows its sources. (INFERENCE)
- **No pixel mockups / code** in this report by instruction.

---

## 7. Forced decisions

1. **Local DRM-free files are the core input.** Subscription Apple Music tracks cannot be analyzed/cut/normalized (nil assetURL). Decide: local-only, or read-only passthrough for subscription tracks. (FACT §2)
2. **Two modes with a hard read-only Live mode.** Editing and playback are separate shells; live edits locked behind hold-to-confirm. (FACT pattern §2)
3. **Cuts are non-destructive metadata.** Source files never modified; undo/reset always possible. (INFERENCE — trust requirement)
4. **Analysis is async and overridable.** BPM/LUFS never block ingest or Go Live; values editable; confidence shown. (FACT BPM error rates §4)
5. **Explicit next-track model.** UI always names next item + countdown; no silent autoplay. (FACT instructor failure §2)
6. **Wired output is the supported live path.** Wireless allowed with warning; cue never over wireless. (FACT latency §3)
7. **Recoverable audio lifecycle.** Sleep/device-change → pause + named state + resume; block idle sleep during live. (FACT engine invalidation §3)
8. **Live performance recovery ≠ edit undo.** `Back` restarts current track; `⌘Z` is build-only. (INFERENCE)
9. **Timed segments are first-class items** (rest/change/cooldown), not just tracks. (FACT fitness-tool domain §2)

---

## 8. Top risks

- **Mid-class silence** from `AVAudioEngine` invalidation (sleep, device change, USB re-enum). Highest severity; must be designed, not patched. (FACT §3)
- **Trust in analysis.** Wrong BPM octave or loudness makes the tool feel unreliable; instructors revert to Apple Music. (FACT BPM error class §4)
- **Feature creep into DJ territory** (FX, beatmatch, stems) contradicts "stability first" and multiplies failure surface. (FACT brief + inference)
- **No undo on destructive playlist actions** — the exact industry failure that lost instructor prep. (FACT §2)
- **Wireless latency / cue mismatch** — cue on BT/AirPlay is unusable; users may not know why. (FACT §3)
- **Distance/low-light legibility** unvalidated until tested in a real studio. (UNKNOWN)
- **Long playlist / large library performance** at Go Live. (UNKNOWN; brief doesn't state scale)

---

## 9. Open questions for grill-me (exact; each would change the design)

1. Are source files exclusively DRM-free local files she owns, or must the app play Apple Music subscription/library tracks? If the latter, is **read-only playback with no cuts/normalize** acceptable?
2. Is one PA output enough, or does she need a separate **cue/preview channel** (headphones) during class?
3. Is the live machine the **same laptop** used to build playlists, or a dedicated playback device / second display?
4. What is the **class-facing display** (laptop only, projector, TV), and at what **viewing distance**? This sets minimum timer/track-name size.
5. Are cuts **trim-only**, **fade**, or **beat-matched crossfade**? Do cuts only trim within a track, or also blend A→B?
6. What is the **exact loudness target and reference** (e.g. −16 LUFS / −1 dBTP, or relative to a chosen anchor track), and the acceptable per-track window?
7. Is BPM used for **choreography timing (beat-exact)** or just **browsing/filtering**? What tolerance is acceptable, and is octave error tolerable if flagged?
8. When she makes a mistake live, what does she want: **restart current track**, **go back one**, or **jump to next segment**?
9. Must playlists support **fixed-length timed segments** independent of track length (e.g. 4:00 work / 1:00 rest), or is duration always track-driven?
10. Is **hands-free control** required (foot pedal, remote, MIDI), or is keyboard + trackpad enough?
11. Should the app **prevent Mac sleep** and **auto-resume after crash** during a class? What restart behavior is acceptable mid-class?
12. Reuse model: **templates/snapshots** vs **duplicate-and-edit**? Roughly how many playlists and total tracks (library scale) must Go Live handle smoothly?
