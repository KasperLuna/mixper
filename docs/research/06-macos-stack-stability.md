# 06 — macOS stack, distribution, stability (offline live-use app)

Status: research only. Labels: **[F]** verified fact (Apple/vendor primary source), **[I]** inference, **[U]** unknown / needs grill.
Companions: `02-audio-engine-playback.md` (codecs/engine), `04-loudness-normalization.md`, `05-storage-playlists-cuts.md`. This report does not repeat codec or schema detail.

Acceptance frame: professional live class, one operator (sister), tolerates zero mid-class failure. Stability > features. Offline always.

---

## 1. Stack options, ranked on stability grounds

Criteria: native audio + file access, offline, sandbox fit, notarization, auto-update control, accessibility, maintainer reality (single family developer, single user), long-term platform churn.

| Rank | Stack | Native audio | Sandbox/MAS | Update control | A11y | Maintainer cost | Verdict |
|---|---|---|---|---|---|---|---|
| 1 | **SwiftUI + AppKit escape hatches + AVFoundation + GRDB/SQLite** | Direct (`AVAudioEngine`, `AVAudioPlayer`, `AVAssetExportSession`) | Native entitlements; MAS or Developer ID | Yours (Sparkle, can disable auto) | Built-in | One toolchain, one language | **Recommend** |
| 2 | **AppKit-heavy native (Swift/ObjC)** | Same | Same | Same | Built-in | One toolchain; more UI code | Fallback if SwiftUI fights complex UI |
| 3 | **Qt 6 (C++/QML)** | Core Audio/AVFoundation via C++/ObjC++ | MAS needs appstore-compliant build | Yours | Qt a11y bridge | Two skills; large SDK; license care | Viable, heavier |
| 4 | **Tauri 2 (Rust + system WebView)** | Rust `cpal`/CoreAudio or AVFoundation bridge | Entitlements via bundle | Yours | WebView + native bridge | Two runtimes/languages; WebView version tied to macOS | Acceptable if team is web-first |
| 5 | **Flutter (Dart)** | Plugin-mediated (`just_audio` etc.) | Default sandboxed; entitlement files | Yours | Flutter semantics + bridge | Engine layer; plugin churn; Intel deprecation | Workable, more moving parts |
| 6 | **Electron** | Chromium + native addon | MAS build **disables** `crashReporter` and `autoUpdater` | MAS: Apple's; direct: yours | "Certain accessibility features may not work" in MAS | Largest runtime; 3 layers | Poor fit for this app |
| 7 | **React Native macOS** | Bridge/native module | Possible | Yours | Bridge-dependent | Microsoft fork, docs lag, version skew | Worst maintenance risk |

Evidence for the table:
- **[F]** `AVAudioPlayer` plays file/buffer, controls rate/looping/volume/metering, macOS 10.7+ ([AVAudioPlayer](https://developer.apple.com/documentation/avfaudio/avaudioplayer)); `AVAudioEngine` builds a node graph and posts `AVAudioEngineConfigurationChangeNotification` ([AVAudioEngine](https://developer.apple.com/documentation/avfaudio/avaudioengine)). Note: removing a mixer node can break the graph.
- **[F]** `AVAssetExportSession` exports an asset with a `timeRange` — the supported primitive for rendered cuts ([AVAssetExportSession](https://developer.apple.com/documentation/avfoundation/avassetexportsession)).
- **[F]** No `AVAudioSession` on macOS — its availability lists iOS/iPadOS/macCatalyst/tvOS/visionOS/watchOS only ([AVAudioSession](https://developer.apple.com/documentation/avfaudio/avaudiosession)). **[I]** Route/interruption handling on macOS is Core Audio device listeners + `AVAudioEngine` config notifications, not an audio session.
- **[F]** Qt 6.12 targets macOS 14.4+ (incl. 26), `x86_64`/`arm64`, Xcode 16; MAS requires building Qt with `-feature-appstore-compliant` ([Qt for macOS](https://doc.qt.io/qt-6.12/macos.html)).
- **[F]** Tauri uses the system WebView and Rust; vendor claims a minimal app <600 KB ([What is Tauri](https://v2.tauri.app/start/)).
- **[F]** Flutter macOS builds are signed and sandboxed by default; entitlements live in `macos/Runner/*.entitlements`; Intel x64 support is being deprecated ([Building macOS apps](https://docs.flutter.dev/platform-integration/macos/building)).
- **[F]** Electron MAS build disables `crashReporter` and `autoUpdater`, may break certain accessibility features, and disallows DNS-change awareness ([Electron MAS guide](https://www.electronjs.org/docs/latest/tutorial/mac-app-store-submission-guide)).
- **[F]** React Native macOS is a Microsoft fork of `facebook/react-native`; runs on Big Sur (11)+; "still working on the documentation for macOS" ([react-native-macos](https://github.com/microsoft/react-native-macos)).
- **[F]** GRDB is an MIT SQLite toolkit focused on app development ([GRDB.swift](https://github.com/groue/GRDB.swift)).

### Maintainer reality **[I]** (flag, not fact)
- One part-time family developer, one user. Hiring is irrelevant; bus factor is 1.
- Every added runtime (Chromium, Flutter engine, WebView, Node) is a second update treadmill the maintainer must track on top of macOS/Xcode changes.
- Native has the smallest dependency surface and the only "one vendor owns the whole stack" story. It also makes crash reports, signing, notarization, and accessibility one system.
- Counter-risk: if the developer does not write Swift, native has the highest initial defect rate. **[U]** developer's Swift/AppKit fluency and available hours.
- Qt/Tauri are defensible only if the maintainer is already fluent in C++/Rust/web and would ship fewer bugs faster. For a 1-user app, "fastest correct" beats "trendiest".

---

## 2. macOS platform specifics

### 2.1 Supported versions and architecture
- **[F]** macOS 26 Tahoe runs on listed Apple-silicon Macs plus exactly four Intel models: MacBook Pro 16" 2019, MacBook Pro 13" 2020 (4×TB3), iMac Retina 5K 27" 2020, Mac Pro 2019 ([Apple compatibility list](https://support.apple.com/en-us/122867)).
- **[I]** Tahoe is the last macOS supporting Intel (Apple announced at WWDC25 Platforms State of the Union; secondary: [Wikipedia: macOS Tahoe](https://en.wikipedia.org/wiki/MacOS_Tahoe)). Treat Intel as a sunset target, not a growth target.
- **[I]** Ship `arm64` + `x86_64` only if her Mac is Intel or she may move to one; otherwise `arm64` only reduces build/QA matrix. **[U]** her exact Mac model.
- **[I]** Minimum deployment target: macOS 14 (Sonoma) is a safe floor for modern SwiftUI + `MetricKit` (macOS 12+) and still covers ~3 OS generations; macOS 15 buys `NSAppleMusicUsageDescription` enforcement and newest APIs. Set from her machine, not from fashion. **[U]** minimum macOS decision.

### 2.2 Hardened Runtime **[F]**
- Required for notarization. Blocks code injection/DLL hijacking/memory tampering. JIT is disallowed unless an exception entitlement is added ([Hardened Runtime](https://developer.apple.com/documentation/security/hardened-runtime)).
- Add only the exceptions actually needed. A plain file-playback app should need **none** of the JIT/unsigned-memory/library-validation exceptions.
- Audio **input** entitlement is only for microphone/Core Audio input (`com.apple.security.device.audio-input`). A playback-only app should not request it ([Audio Input Entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input)). Fewer prompts, fewer attack surfaces.

### 2.3 App Sandbox and entitlements **[F]**
- Sandbox is kernel-enforced; container at `~/Library/Containers`; outside needs entitlement or user grant ([Configuring the macOS App Sandbox](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox)).
- `com.apple.security.app-sandbox` is **required for Mac App Store submission** ([same](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox)).
- File access options: User Selected File (open/save panel), Music/Movies/Pictures folder capabilities, security-scoped bookmarks to persist across relaunch ([Accessing files from the macOS App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)).
- Bookmark flow: create with `.withSecurityScope`; on relaunch resolve, check `bookmarkDataIsStale`, recreate if stale, `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`. Bookmark resolution depends on code-signing identity; it does not transfer across Macs ([same](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)).
- **[I]** For this app: sandbox **on**, user-selected file access + Music-folder read (for import), copy-on-import into app library (matches `05-storage-playlists-cuts.md`), no network entitlement unless Sparkle is used. Playback-only needs no audio-input entitlement.
- **[I]** If user files are referenced in place, a stale bookmark or moved file is a live-class failure. Copy-on-import removes it.

### 2.4 TCC (user consent prompts)
- **[F]** Since macOS 10.15, all apps (sandboxed or not) need consent before accessing Desktop, Documents, Downloads, iCloud Drive, network volumes, removable volumes ([Apple Platform Security: Controlling app access to files](https://support.apple.com/guide/security/controlling-app-access-to-files-secddd1d86a6/web); user-facing: [Files & Folders](https://support.apple.com/guide/mac-help/control-access-to-files-and-folders-on-mac-mchld5a35146/mac)).
- **[F]** Music-library access: `NSAppleMusicUsageDescription` is required for apps linked against the macOS 15 SDK+; missing key terminates the app on access ([NSAppleMusicUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapplemusicusagedescription)). MusicKit repeats the termination warning ([MusicKit](https://developer.apple.com/documentation/musickit)).
- **[F]** `MPMediaLibrary.requestAuthorization` has **no macOS availability** — iOS/iPadOS/visionOS only ([requestAuthorization](https://developer.apple.com/documentation/mediaplayer/mpmedialibrary/requestauthorization(_:))). **[I]** The old cross-platform "read the Music library" path is not what it was; on modern macOS the supported integration is MusicKit + TCC grant.
- **[I]** Prompt timing matters: trigger TCC during setup, never mid-class. If a prompt is denied, show a plain-language recovery panel before the class, not during.

### 2.5 Signing, notarization, Gatekeeper **[F]**
- Notarization prerequisites: Developer ID certificate, Hardened Runtime, secure timestamp, no `get-task-allow=true`, macOS 10.9+ SDK, valid code signatures ([Notarizing macOS software](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)).
- Notarization is automated scanning, not App Review; returns a ticket; Gatekeeper uses the ticket ([same](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)).
- **Staple the ticket.** "If you don't staple the ticket … Gatekeeper might block a user from installing or using your product while their Mac is offline" ([Packaging Mac software](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)). This is the single most important offline-distribution fact.
- Gatekeeper only checks quarantined files on first open; test the actual shipped DMG, from a download, on a clean Mac ([same](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)).
- MAS apps skip notarization because App Store submission includes equivalent checks ([Notarizing](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)).
- **[I]** Developer ID + notarization + stapled DMG is the right channel for this app: no App Review delay, no MAS sandbox mandate, developer controls updates, works offline.

### 2.6 Why MAS / Apple updates hurt the incumbent (analysis)

The incumbent is Apple Music. Failure modes that a replacement must not inherit:
- **[F]** MAS requires sandboxing and Apple hosts updates; users can "opt in to always download the latest version" ([Distributing software on macOS](https://developer.apple.com/macos/distribution)). The developer does not decide when the user's copy changes.
- **[F]** Outside MAS, updates are "managed by developer" and sandboxing is merely "recommended" ([same](https://developer.apple.com/macos/distribution)).
- **[F]** Apple Music catalog playback in third-party apps is MusicKit + subscription + permission, and `SystemMusicPlayer` drives the Music app's state ([MusicKit](https://developer.apple.com/documentation/musickit)). MusicKit's catalog access is a network service, not offline file playback.
- **[F]** Music-library access is gated by TCC and, on macOS 15 SDK+, a usage string; denial/termination is a hard failure ([NSAppleMusicUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapplemusicusagedescription)).
- **[I]** Chain of custody: if the app still reads the Apple Music library or plays DRM/catalog tracks, it inherits Apple's library format, TCC policy, MusicKit availability, and Music-app behavior. The recent instability is exactly this chain changing under her.
- **[I]** Stable replacement = **own the files** (local, non-DRM, imported/copied) + **own the playback** (AVFoundation) + **own the update clock** (Developer ID, manual/staged updates). No Apple Music library dependency for core playback.
- **[I]** MAS is not automatically unstable, but it removes three controls this use case needs: sandbox exemption, update timing, and rollback speed. App Review can also delay an urgent fix.

---

## 3. Reliability engineering for a live class

Principle: the audio path is the product; UI, analysis, and networking must never be able to stop it. Design for "crash at 19:05, class starts 19:10".

### 3.1 Playback isolation and watchdog **[I]**
- Put decoding/playback in a separate helper process (XPC service or a small `SMAppService`/launchd agent) so a malformed file or decoder crash kills only the helper. **[F]** XPC services are Apple's supported inter-process mechanism; `NSXPCConnection` isolates failure domains ([NSXPCConnection](https://developer.apple.com/documentation/foundation/nsxpcconnection)).
- Watchdog: helper heartbeats every 1–2 s; UI restarts helper and resumes from the last journaled sample time. Bound to `AVAudioEngine` config-change notifications and Core Audio device listeners.
- Fallback output: a second, simpler path (`AVAudioPlayer` on the same file, or a pre-rendered safety mix) if the graph fails. Automatic failover, then a visible notice.
- **[F]** Removing a mixer or mismatched-channel node can break an `AVAudioEngine` graph; reconnect only upstream of a mixer ([AVAudioEngine](https://developer.apple.com/documentation/avfaudio/avaudioengine)). **[I]** Do not mutate the live graph mid-class; prebuild per-track graphs.

### 3.2 Crash recovery / journaling **[I]**
- Source of truth is an append-only journal, not the UI or system state restoration.
- On every state transition (track start/stop, seek, cut applied, reorder) write a small record; `fsync`/WAL commit. SQLite WAL is the standard mechanism ([SQLite WAL](https://www.sqlite.org/wal.html)). GRDB exposes it.
- On launch: replay journal, verify file hashes/paths, restore current track + offset + queue + cut state. If a file is missing, mark it and continue (never block the whole set).
- Autosave edits continuously; never a modal "save?" prompt at class time.
- **[F]** AppKit/SwiftUI state restoration exists for UI continuity (window, selection) via `NSWindowRestoration` / `@SceneStorage` ([Restoring state with AppKit](https://developer.apple.com/documentation/appkit/restoring-your-app-s-state-with-appkit)). **[I]** Use it for window/selection only; it is not a durable playback journal and may be discarded.

### 3.3 Audio behavior under real conditions **[I]**
- Handle: output device change/unplug, sleep/wake, Bluetooth/AirPlay latency and dropouts, sample-rate mismatch, other apps grabbing the device.
- Preload next track and pre-roll before the current one ends; render fades/cuts offline so the live path only schedules buffers.
- Never do loudness analysis, BPM detection, waveform rendering, or import on the playback thread or during class; precompute at import.
- Clamp/normalize gain in the graph, not by rewriting files at show time.

### 3.4 Corrupt-file fuzzing and ingest validation **[I]**
- Fuzz: truncated headers, zero-length, wrong duration/sample-rate, malformed ID3/Vorbis comments, VBR without Xing header, files renamed to wrong extension, huge/absurd durations.
- Ingest contract: decode-probe fully (not just header) before accepting; quarantine failures with a readable reason; never let a bad file enter a class playlist unmarked.
- Run ingest in a crash-isolated helper; a fuzz crash is a bug, not a user problem.

### 3.5 Test strategy
- **Unit [I]:** BPM estimator, loudness (ITU-R BS.1770 / EBU R128 targets), cut math (in/out points, fades, crossfade curves), playlist ordering, journal replay. Pure functions, golden vectors.
- **[F]** Loudness is standardized: ITU-R BS.1770 ([ITU](https://www.itu.int/rec/R-REC-BS.1770)) and EBU R128 ([EBU](https://tech.ebu.ch/publications/r128)). Test against reference signals, not vibes.
- **Integration [I]:** offline-render engine (`AVAudioEngine` manual rendering) and assert sample counts, boundaries, gain; import→analyze→cut→export round-trip; kill/restart helper and assert resume.
- **Soak [I]:** 4–6 h continuous playback, full 60–90 min class playlist, repeated 20×; device switching; sleep/wake; low disk; 8 GB RAM; both architectures if shipping universal.
- **Manual live simulation [I]:** checklist run on the actual PA/speakers, actual Mac, actual room: start cold, skip, reorder, cut, pause/resume, unplug output, sleep, force-quit, relaunch mid-class.
- **Beta [I]:** she runs the release candidate in real classes for ≥2 weeks before "stable"; keep the prior build installed.

### 3.6 Update policy **[F]/[I]**
- **[F]** Sparkle supports appcast feeds, EdDSA signatures, delta updates, and explicit controls: `SUAutomaticallyUpdate` defaults `NO`; `SUAllowsAutomaticUpdates=NO` forbids silent installs; checks can be disabled ([Sparkle customization](https://sparkle-project.org/documentation/customization/)).
- **[I]** Policy: **never auto-update**. Manual "Check for Updates…" only, and the app refuses to install within N hours of a scheduled class. Keep N-1 build; rollback = reinstall prior signed build. Staged rollout = ship to her first, then no one else (single user).
- **[F]** If sandboxed, Sparkle needs its XPC services/entitlements ([Sparkle sandboxing](https://sparkle-project.org/documentation/sandboxing/)). **[I]** Simpler: Developer ID, unsandboxed, hardened runtime, notarized, stapled DMG — sandbox is "recommended", not required, outside MAS ([macOS distribution](https://developer.apple.com/macos/distribution)).
- **[I]** Pin Xcode, Swift, GRDB, Sparkle, and the deployment target in the repo; upgrade only in a maintenance window with a full soak before the next class.

---

## 4. Observability and support for one non-technical user

- **[F]** Unified logging (`os.Logger`/`OSLog`) is the supported local log system; privacy is controlled per interpolated value via `OSLogPrivacy` ([Logging](https://developer.apple.com/documentation/os/logging); [Message Argument Formatters](https://developer.apple.com/documentation/os/message-argument-formatters)). **[F]** Apple explicitly says do not put privacy-sensitive data in logs ([Diagnosing issues](https://developer.apple.com/documentation/xcode/diagnosing-issues-using-crash-reports-and-device-logs)).
- **[F]** Crash reports are the primary stability artifact; symbolicate with the retained archive; `.ips` preferred ([same](https://developer.apple.com/documentation/xcode/diagnosing-issues-using-crash-reports-and-device-logs)).
- **[F]** MetricKit gives on-device daily metrics and immediate crash/hang diagnostics on macOS 12+ ([MetricKit](https://developer.apple.com/documentation/metrickit)). **[I]** It is local/OS-mediated; no server needed, but it is not a substitute for a manual export.
- **[I]** Design: one **Export Diagnostics** button → redacted zip (last log window, crash reports, journal tail, app/OS/hardware versions, loaded files' hashes/paths). No file contents, no audio, no personal paths beyond what is needed. She emails/AirDrops it.
- **[I]** Error surfacing: plain sentence + stable code + next action ("Output device changed. Click Resume." / "File missing: <name>. Choose replacement."). No stack traces in her face; codes map to a short support doc.
- **[I]** Offline constraints argue against third-party crash telemetry. If remote reporting is ever wanted, make it explicit opt-in and out-of-band.

---

## 5. Ranked recommendation

1. **Native SwiftUI + AppKit (where SwiftUI is weak) + AVFoundation + GRDB/SQLite.**
   Direct audio, one toolchain, native sandbox/TCC/notarization, best a11y, smallest dependency surface, full update control. Put the risky parts (decode/playback) in an XPC helper.
2. **AppKit-first native** if SwiftUI blocks the playlist/waveform/cut editor. Same platform story, more UI code.
3. **Qt 6** only if the maintainer is already strong in C++/Qt; otherwise the SDK + licensing + a11y bridge outweigh the single-binary benefit.
4. **Tauri 2** only if the maintainer is web-first and accepts a system-WebView dependency and a Rust audio bridge.
5. **Flutter** workable with a mature audio plugin, but adds engine/plugin churn and an Intel-exit.
6. **Electron** not recommended: MAS disables crash reporting and updater; accessibility caveats; largest runtime.
7. **React Native macOS** not recommended: fork lag, thin macOS docs, bridge complexity for a 1-user pro tool.

Distribution rank: **Developer ID + notarized + stapled DMG > Mac App Store.** MAS buys discovery (irrelevant at 1 user) at the cost of sandbox mandate, Apple-controlled updates, review latency, and weaker Electron-style tooling. Developer ID keeps offline install working, allows rollback, and matches "never update before class".

---

## 6. Decisions this domain forces

1. **Distribution channel:** Developer ID/notarized vs MAS. (Strong default: Developer ID.)
2. **Update mechanism and authority:** manual Sparkle vs silent; who installs, when; freeze window before class.
3. **Minimum macOS + architectures:** e.g. macOS 14+, arm64-only vs universal.
4. **Audio dependency boundary:** local non-DRM files only vs any Apple Music library/DRM/catalog dependency. (Core playback should not depend on MusicKit.)
5. **Sandbox posture:** sandbox on (MAS or defense-in-depth) vs off (Developer ID); if on, which file entitlements.
6. **Process isolation:** helper process for playback/ingest vs single process.
7. **Persistence:** SQLite/GRDB journal vs files; WAL + fsync policy.
8. **Observability:** local export-only vs opt-in remote telemetry.

---

## 7. Risks

- **Apple churn [F/I]:** annual macOS releases, Tahoe UI overhaul, Intel sunset. Native absorbs this with one vendor; third-party runtimes add their own lag.
- **TCC/bookmark fragility [F]:** moved/deleted files, denied prompts, identity change break access. Copy-on-import is the mitigation.
- **Offline install [F]:** unstapled notarization can be blocked offline; signing/notarization steps are easy to get wrong.
- **Live audio environment [I]:** Bluetooth/AirPlay latency, device switching, sleep/wake, sample-rate mismatch — untestable in CI, must be rehearsed.
- **Bus factor 1 [I]:** one maintainer, one user; burnout or a broken Xcode upgrade can strand the app. Pin versions and keep a known-good build.
- **SwiftUI maturity [I]:** complex drag/drop, waveform, and table editing may need AppKit; bet on escape hatches, not purity.
- **MAS lock-in [I]:** review delays and Apple update timing remove the ability to ship a hotfix the night before class.
- **Wrong maintainer bet [U]:** if the developer is not productive in Swift, native's defect rate may exceed a stack they know, even if native is "more stable" in theory.

---

## 8. Grill-me questions

1. **Maintainer:** who writes and maintains this for the next 5 years? Swift/AppKit fluency? Hours per month? Who is on call when it breaks 30 min before class?
2. **Distribution:** is Mac App Store presence required at all? If not, accept Developer ID + notarized DMG + manual updates?
3. **Update cadence:** who clicks update, on what day, and can updates be frozen for a class season? Is a 2-week soak mandatory?
4. **Minimum macOS + hardware:** exact Mac model, chip (Intel vs Apple silicon), macOS version, RAM, disk. Will she replace it in 2–3 years?
5. **Audio source:** is the library local non-DRM files, Apple Music library, purchased downloads, or streaming? Must the app read the Music library at all, or only imported files?
6. **Recovery tolerance:** after a crash, is auto-resume mid-track acceptable, or must it cold-start to a known state? How many seconds of silence is tolerable?
7. **Live output:** one output or cue/preview? Wired PA, Bluetooth, AirPlay, or USB interface? Mid-class device switching expected?
8. **Feature vs stability:** are BPM/loudness/cuts required at v1, or can v1 be a bulletproof player + playlist and add analysis later?

---

## Sources

Apple primary:
- AVAudioPlayer — https://developer.apple.com/documentation/avfaudio/avaudioplayer
- AVAudioEngine — https://developer.apple.com/documentation/avfaudio/avaudioengine
- AVAudioSession (no macOS) — https://developer.apple.com/documentation/avfaudio/avaudiosession
- NSXPCConnection — https://developer.apple.com/documentation/foundation/nsxpcconnection
- AVAssetExportSession — https://developer.apple.com/documentation/avfoundation/avassetexportsession
- Hardened Runtime — https://developer.apple.com/documentation/security/hardened-runtime
- Audio Input Entitlement — https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.device.audio-input
- Notarizing macOS software — https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution
- Packaging Mac software for distribution — https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution
- Configuring the macOS App Sandbox — https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox
- Accessing files from the macOS App Sandbox — https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- Distributing software on macOS — https://developer.apple.com/macos/distribution
- NSAppleMusicUsageDescription — https://developer.apple.com/documentation/bundleresources/information-property-list/nsapplemusicusagedescription
- MusicKit — https://developer.apple.com/documentation/musickit
- MPMediaLibrary.requestAuthorization — https://developer.apple.com/documentation/mediaplayer/mpmedialibrary/requestauthorization(_:)
- Restoring app state with AppKit — https://developer.apple.com/documentation/appkit/restoring-your-app-s-state-with-appkit
- Logging — https://developer.apple.com/documentation/os/logging
- Message Argument Formatters — https://developer.apple.com/documentation/os/message-argument-formatters
- Diagnosing issues using crash reports — https://developer.apple.com/documentation/xcode/diagnosing-issues-using-crash-reports-and-device-logs
- MetricKit — https://developer.apple.com/documentation/metrickit
- SwiftUI Accessibility fundamentals — https://developer.apple.com/documentation/swiftui/accessibility-fundamentals
- macOS Tahoe 26 compatibility — https://support.apple.com/en-us/122867
- Apple Platform Security: Controlling app access to files — https://support.apple.com/guide/security/controlling-app-access-to-files-secddd1d86a6/web
- Mac User Guide: Files & Folders — https://support.apple.com/guide/mac-help/control-access-to-files-and-folders-on-mac-mchld5a35146/mac

Other primary/vendor:
- Sparkle documentation — https://sparkle-project.org/documentation/
- Sparkle customization — https://sparkle-project.org/documentation/customization/
- Sparkle sandboxing — https://sparkle-project.org/documentation/sandboxing/
- Electron Mac App Store guide — https://www.electronjs.org/docs/latest/tutorial/mac-app-store-submission-guide
- Flutter macOS build — https://docs.flutter.dev/platform-integration/macos/building
- Tauri overview — https://v2.tauri.app/start/
- Qt for macOS — https://doc.qt.io/qt-6.12/macos.html
- react-native-macos — https://github.com/microsoft/react-native-macos
- GRDB.swift — https://github.com/groue/GRDB.swift
- SQLite WAL — https://www.sqlite.org/wal.html
- ITU-R BS.1770 — https://www.itu.int/rec/R-REC-BS.1770
- EBU R128 — https://tech.ebu.ch/publications/r128
