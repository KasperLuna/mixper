# 07 — MediaHuman, download intake, and curation (local-first macOS)

Status: research only. Checked 2026-12-25. Scope: MediaHuman's current product lineup, supported sources, Spotify/DRM limits, integration/replication constraints, a practical user-initiated 320 kbps MP3 workflow on macOS, and where download/curation features belong beyond this pass.

Labels: **[F]** verified from a primary source (vendor, project, platform) · **[I]** inference · **[U]** unknown / needs grill.

Companions: `02-audio-engine-playback.md`, `03-bpm-metadata.md`, `04-loudness-normalization.md`, `05-storage-playlists-cuts.md`, `06-macos-stack-stability.md`. Acceptance frame: offline-first; a live class cannot depend on the network, a downloader, or an extractor's current mood.

---

## TL;DR

- MediaHuman's relevant current products are **YouTube to MP3 Converter** (free), **Video Downloader** (paid, $29.99), and **Audio Converter** (free). There is **no current "MediaHuman Music Manager"** on the official product or download pages.
- They cover playlists/channels, new-upload tracking, MP3 up to 320 kbps, original M4A/AAC output, basic tag/cover editing, and export to Music.app. They are acquisition tools, not fitness-class curation tools.
- **Spotify is not a download source.** MediaHuman's own guide says Spotify streams are DRM-protected and that it reads playlist metadata, then searches for matching audio on YouTube or (for "Premium users") Deezer. That is substitution, not Spotify extraction.
- MediaHuman is proprietary, has no documented public API, and its Terms of Use forbid reverse engineering, modification, derivative works, and redistribution without written consent. Treat it as a separate user-installed app, not something to embed or automate as a dependency.
- Best local implementation if this is built: a **pinned, signed subprocess helper** using **yt-dlp + ffmpeg/ffprobe + a JS runtime**, called only on explicit user action, writing to a staging area before normal ingest. It has real costs: GPL/licence review, frequent yt-dlp updates, security isolation, and YouTube/SoundCloud terms risk.
- **320 kbps MP3 is a target bitrate, not a quality upgrade.** Source streams are commonly lower-bitrate lossy audio; re-encoding cannot restore detail. Keep the source when possible, or label MP3 as a compatibility derivative.
- Feature role beyond this pass: optional **Online Intake** staging shelf, not core playback and not a streaming client. Downloads should become normal Track Library items only after probe/validation and user approval; never write directly into a class Playlist.

---

## 1. MediaHuman current lineup

All rows **[F]** from official pages checked 2026-12-25 unless marked.

| Product | Current version / date | Cost | What it actually does | Relevance |
|---|---|---|---|---|
| **YouTube to MP3 Converter** | 3.9.25, Dec 22 2026 | Free | Audio-first downloader; playlists/channels and tracking; MP3 default 192, selectable up to 320; AAC/OGG and original M4A; tag editor with cover art; clipboard and Music.app export | Closest MediaHuman equivalent to a music acquisition front door |
| **Video Downloader** (page/URL also called *YouTube Downloader*) | 3.9.25, Dec 22 2026 | $29.99, free to try, no subscription | Video-first downloader; whole playlists/channels and tracking; 4K/8K; extracts MP3; tag editor; Music.app export | Same channel/playlist mechanics, heavier product, paid |
| **Audio Converter** | 2.4.2, Dec 3 2026 | Free | Batch conversion between MP3/AAC/WMA/OGG and lossless FLAC/ALAC/AIFF/WAV; CUE splitting; extracts audio from video; cover search; Music.app export | Local format conversion, not a downloader or class curator |
| **Waverio** | 1.2, Nov 7 2026 | Free | YouTube Music desktop player; local queue, likes, playlists | Online streaming client, not offline-first and not a downloader |
| **Lyrics Finder / Trackray / mTube / Compressa / Collagerator / iScream / Video Converter** | various | Free or paid | Lyrics lookup, file info/player, YouTube viewing, compression, collage, recording, video conversion | Adjacent utilities; no download/curation role |

Sources: [official products page](https://www.mediahuman.com/products7.html), [download center](https://www.mediahuman.com/download3.html), [YouTube to MP3](https://www.mediahuman.com/youtube-to-mp3/32/), [YouTube to MP3 guide](https://www.mediahuman.com/howto/getting-started-youtube-to-mp3.html), [Video Downloader](https://www.mediahuman.com/youtube-video-downloader/32/), [Audio Converter](https://www.mediahuman.com/audio-converter/), [Waverio](https://www.mediahuman.com/waverio/).

Naming and scope notes:

- **[F]** The paid product's page title and Terms call it *YouTube Downloader*, while the page heading and products/download lists call it *Video Downloader*. Treat these as the same current product; the URL is `youtube-video-downloader/32/`.
- **[F]** **No "Music Manager" product** appears on the official products page or download center. **[U]** Whether a legacy/renamed MediaHuman product used that name.
- **[F]** Audio Converter also ships through the Mac App Store (macOS 14.4+); the downloader apps are offered as direct DMGs for Apple silicon, Intel, and older macOS builds. [Download center](https://www.mediahuman.com/download3.html)
- **[I]** Waverio is not a substitute for local playback: its own feature list describes searching the YouTube Music catalog and needing an internet connection. It does not convert or own local files.

---

## 2. Capability map against this app's needs

Capability cells are **[F]** from the vendor pages below; "Constraint" cells mix vendor facts and **[I]** implications as worded.

| Need | MediaHuman capability | Constraint |
|---|---|---|
| Download a YouTube track/audio | Yes, MP3 up to 320 or original M4A/AAC | Permission/terms limit; source stream quality still caps output |
| Download from SoundCloud | Listed as supported; official SoundCloud guide exists | MediaHuman advertises downloading even where the owner prohibits it; SoundCloud terms do not allow that |
| Playlist / channel download | Yes, entire playlists/channels; tracking new uploads | Public/authorized content still subject to site changes and rate limits |
| Spotify playlist "download" | No direct download. Reads public/“anyone with link” playlist metadata and searches matching audio on YouTube, or Deezer for "Premium users" | Matching can pick a different version; private playlists blocked; "Premium" plan unspecified on the page |
| Apple Music library import/download | Not offered. Music.app is an export target only | Apple Music subscription audio is DRM-protected; see `03-bpm-metadata.md` |
| 320 kbps MP3 output | Yes; default 192, up to 320 | Re-encode target, not source-quality guarantee |
| Metadata | Detects artist/title for audio downloads; simple editable tag editor; cover-art support | Auto-detected tags are a draft, not authoritative canonical metadata |
| Artwork | Cover-art display/edit for YouTube to MP3; cover search in Audio Converter | May be missing/wrong; online lookup is optional |
| Playlist/channel update monitoring | Built-in Tracking / subscription | Background network behavior and site breakage; not an offline feature |
| Fitness curation (BPM, class role, Cues, Cuts, Levels, Joins) | None advertised | MediaHuman stops at acquisition; this app's value starts after import |

Evidence: [YouTube to MP3 product page](https://www.mediahuman.com/youtube-to-mp3/32/), [Spotify playlist guide](https://www.mediahuman.com/howto/spotify-playlist-to-mp3.html), [YouTube to MP3 changelog](https://www.mediahuman.com/youtube-to-mp3-converter/changelog.html), [SoundCloud how-to](https://www.mediahuman.com/howto/download-mp3-from-soundcloud.html), [Audio Converter](https://www.mediahuman.com/audio-converter/).

---

## 3. Spotify, DRM, and source terms

### 3.1 Spotify is not downloadable

- **[F]** MediaHuman's own guide says Spotify "streamed tracks are DRM-protected, so there is no built-in way to save them as MP3 files"; the app reads title/artist metadata and finds a matching version on YouTube (free users) or Deezer ("Premium users"), and only public or "Anyone with the link" playlists can be read. [Source](https://www.mediahuman.com/howto/spotify-playlist-to-mp3.html)
- **[F]** Spotify's official offline help describes downloads inside Spotify's apps: Premium music downloads, limits of 10,000 tracks across up to 5 devices, and a required connection at least every 30 days. It does not describe exportable audio files. [Spotify: Listen offline](https://support.spotify.com/us/article/listen-offline/)
- **[F]** The documented Spotify Web API surface covers catalog metadata, playlist management, search, and playback control; no audio-file download endpoint is documented. [Spotify Web API overview](https://developer.spotify.com/documentation/web-api)
- **[F]** Spotify's web player help refers to protected-content/Widevine playback requirements. [Spotify web player help](https://support.spotify.com/us/article/web-player-help/)
- **[U]** Which "Premium" plan MediaHuman's Spotify guide means. The page does not identify it. This does not change the audio outcome: Spotify audio is not extracted.
- **[I]** Do not implement "Spotify playlist import" as a download feature. It would either fail, substitute different recordings from another service, or require prohibited DRM circumvention. Metadata-only import from Spotify would still be an online API dependency and is out of scope for a local-first core.

### 3.2 YouTube and SoundCloud terms bound the feature

- **[F]** YouTube's Terms of Service prohibit, among other things, accessing, reproducing, downloading, or distributing any part of the Service or Content except as expressly authorised by the Service or with prior written permission from YouTube and the applicable rights holders; they also restrict automated access without permission. [YouTube Terms of Service](https://www.youtube.com/t/terms)
- **[F]** SoundCloud's Terms of Use allow copying/capturing Content only via download or offline storage where the uploader has enabled that feature; otherwise they prohibit ripping/capturing. [SoundCloud Terms of Use](https://soundcloud.com/terms-of-use)
- **[F]** SoundCloud's API Terms separately say an app must not include file-save functionality or persistently store user content, and must not offer offline access. [SoundCloud API Terms](https://developers.soundcloud.com/docs/api/terms-of-use)
- **[F]** MediaHuman's SoundCloud guide nevertheless advertises saving "any composition you like" even when the owner prohibits downloading. [MediaHuman guide](https://www.mediahuman.com/howto/download-mp3-from-soundcloud.html)
- **[I]** A product should not copy that claim. Downloads must be explicit user actions, limited to content the user is entitled to save; no DRM bypass, no bulk scraping, no automatic channel mirroring as a default. Make the rights/permission responsibility visible in the UI and keep the legal copy reviewed.

---

## 4. Integrating MediaHuman vs building a downloader

Options are **[I]** engineering assessments; the licence and deep-link facts below are **[F]**.

| Option | How it works | Pros | Costs / constraints |
|---|---|---|---|
| **A. Separate MediaHuman install, manual handoff** | User pastes URL into MediaHuman and saves to a folder; this app imports the folder | No extractor code, no redistribution, maintained by vendor; free MP3 tool | Separate app and update; manual; no job/progress/result contract; paid for video features; user must handle errors |
| **B. Send URL to MediaHuman via `yt2mp3://`** | Official browser bookmarklet opens MediaHuman with the current page; an app could call `open "yt2mp3://..."` | Small convenience if MediaHuman is already installed | Documented for browser bookmarklet, not as a public automation API; opens/downloads in another UI; no callback, batch or result status; deep-link support may change |
| **C. GUI automation of MediaHuman** | Accessibility/UI scripting clicks and reads MediaHuman windows | No extraction code | Accessibility permissions; breaks on layout/localization/updates; no stable contract; not acceptable for a low-tolerance live tool |
| **D. Managed helper: yt-dlp + ffmpeg** | App spawns pinned helper binaries with explicit flags, captures output, imports from staging | Controlled UX, progress, batch, deterministic output paths, testable; can be isolated from playback | GPL/licence work, yt-dlp update cadence, JS runtime, security/process isolation, sandbox/notarization, site-terms risk |
| **E. Write a native extractor** | Own YouTube/SoundCloud client inside the app | No third-party binary | Extractor arms race; YouTube client/JS challenges change constantly; terms/automation risk; enormous maintenance for a single-user app |

Evidence for A/B: [MediaHuman browser integration](https://www.mediahuman.com/youtube-to-mp3-converter/browser-integration6.html) shows the `yt2mp3://` bookmarklet; [MediaHuman Terms of Use](https://www.mediahuman.com/tos.html) govern use of the Products.

### 4.1 MediaHuman licence limits integration **[F]**

The Terms of Use grant a non-exclusive, non-transferable, revocable licence for personal/commercial use, then prohibit:

- modifying, translating, adapting, or creating derivative works of the Products;
- reverse engineering, disassembling, decompiling, decoding, or attempting to derive source code;
- renting, leasing, lending, selling, sublicensing, assigning, distributing, publishing, transferring, or otherwise making the Products or their features/functionality available to a third party without prior written consent.

Implications **[I]**:

- Do not bundle MediaHuman, redistribute it, or make its downloader a hidden dependency of this app.
- A user-installed MediaHuman copy can be a manual fallback for acquisition, but not a supported API or a guaranteed workflow.
- The documented `yt2mp3://` hook is a URL handoff, not a job API. There is no documented AppleScript/Shortcuts/CLI contract on the official site; **[U]** whether an undocumented automation interface exists or whether external deep-link use is acceptable under the Terms. Get written confirmation if this becomes a product workflow.
- Native extractor option E is not viable as a side feature: the extractor itself is the product, and its failure mode is the live-use app's problem.

---

## 5. Practical local macOS implementation: yt-dlp + ffmpeg

### 5.1 Toolchain availability and licences

| Component | Verified status | Licence / note |
|---|---|---|
| **yt-dlp** | Latest release at check: **2026.12.12**; macOS standalone `yt-dlp_macos` is universal and advertised for macOS 10.15+ | Repo/package is Unlicense, but upstream states **PyInstaller-bundled executables include GPLv3+ code and the combined work is GPLv3+**. Treat `yt-dlp_macos` as GPLv3+ unless the specific artifact's bundled notices say otherwise **[F/I]** |
| **yt-dlp-ejs + JS runtime** | Required for YouTube. EJS scripts are bundled in official PyInstaller executables; a JS runtime is still required (Deno recommended and default; Node/QuickJS alternatives) | EJS scripts Unlicense; runtime licences vary. Homebrew's yt-dlp formula depends on `deno`, Python 3.15, and curl-impersonate |
| **ffmpeg + ffprobe** | Required for `-x`, MP3 conversion, merging, thumbnail/metadata post-processing. yt-dlp's own FFmpeg-Builds provide Windows/Linux only; macOS needs Homebrew, a third-party build, or your own build | FFmpeg base is LGPL-2.1-or-later, but builds with GPL components become GPL; Homebrew `ffmpeg` is GPL-3.0-or-later. Distribution licence depends on the exact build |
| **Homebrew path** | `brew install yt-dlp ffmpeg` is practical for development or a single maintainer-managed Mac | Pulls a Python/Deno dependency tree; not a reasonable requirement for a non-technical user. Package licences still apply |

Sources: [yt-dlp releases](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12), [yt-dlp README](https://github.com/yt-dlp/yt-dlp#readme), [yt-dlp EJS wiki](https://github.com/yt-dlp/yt-dlp/wiki/EJS), [yt-dlp FFmpeg-Builds](https://github.com/yt-dlp/FFmpeg-Builds), [FFmpeg legal](https://www.ffmpeg.org/legal.html), [Homebrew yt-dlp](https://formulae.brew.sh/formula/yt-dlp), [Homebrew ffmpeg](https://formulae.brew.sh/formula/ffmpeg).

Update reality **[F]/[I]**:

- yt-dlp upstream says stable releases are "often stale and prone to external breakage" and recommends nightly for regular users; releases are roughly monthly. [yt-dlp README: Update](https://github.com/yt-dlp/yt-dlp#update)
- A shipped helper will eventually stop working when YouTube/SoundCloud change. Shipping an app with a frozen helper and no update plan creates a feature that fails silently months later.
- Do not let the helper self-update in place inside a signed app bundle; that invalidates signatures and turns an app update into an unverified remote code update. Pin versions, verify hashes, and ship updates through the app's normal signed/notarized path, or keep a clearly versioned helper in app-managed storage. **[I]**

### 5.2 Explicit 320 kbps MP3 invocation

`URL` below is the user-supplied HTTPS URL. This forces an MP3 transcode at 320 kbps and embeds available tags/artwork:

```bash
yt-dlp \
  --no-playlist \
  --format 'bestaudio/best' \
  --extract-audio \
  --audio-format mp3 \
  --audio-quality 320K \
  --embed-metadata \
  --embed-thumbnail \
  --output '/path/to/staging/%(title)s [%(id)s].%(ext)s' \
  "$URL"
```

Flag facts:

- **[F]** `-x/--extract-audio` requires `ffmpeg` and `ffprobe`; `--audio-format mp3` converts to MP3; `--audio-quality` accepts VBR 0–10 or a specific bitrate such as `320K`, default 5. [yt-dlp README: Post-Processing Options](https://github.com/yt-dlp/yt-dlp#post-processing-options)
- **[F]** `--embed-metadata` writes available metadata; `--embed-thumbnail` embeds the thumbnail as cover art. Metadata fields prefer `track`/`title`, `artist`/`creators`/`uploader`, album, genre, etc., falling back to uploader data. Formats may not support every field. [yt-dlp README: Modifying Metadata](https://github.com/yt-dlp/yt-dlp#modifying-metadata)
- **[F]** `-t mp3` is a preset expanding to `-f 'ba[acodec^=mp3]/ba/b' -x --audio-format mp3`. It prefers an existing MP3 stream; if the requirement is "MP3 at 320 kbps", use the explicit flags above instead of relying on the preset. [yt-dlp README: Preset Aliases](https://github.com/yt-dlp/yt-dlp#preset-aliases)
- **[F]** `--no-playlist` downloads only the video if a URL refers to both a video and a playlist; `--yes-playlist`, `--playlist-items`, and `--download-archive FILE` handle playlists/channels and skip already-recorded IDs. Re-running the same source with an archive is the closest simple equivalent to MediaHuman's "new uploads only" tracking. [yt-dlp README: Video Selection](https://github.com/yt-dlp/yt-dlp#video-selection) For single-track intake, reject playlist-only URLs rather than assuming `--no-playlist` turns every collection URL into one track.
- **[F]** Authentication is possible through `--cookies`, `--cookies-from-browser`, or credentials. Cookies can be sensitive; the README's `--write-info-json` also warns that metadata files may contain personal information. Neither should be enabled by default. [yt-dlp README: Authentication](https://github.com/yt-dlp/yt-dlp#authentication-options)
- **[F]** `--parse-metadata` can split a title such as "Artist - Title" into fields, but this is heuristic and can mis-tag uploads. [yt-dlp README: Modifying Metadata](https://github.com/yt-dlp/yt-dlp#modifying-metadata)
- **[F]** `--enable-file-urls` is disabled by default for security; the README warns that unsafe-extension compatibility options can enable remote code execution. Do not enable either. [yt-dlp README](https://github.com/yt-dlp/yt-dlp#network-options)

Quality reality **[F]/[I]**:

- **[F]** MediaHuman's own explainer says YouTube normally streams compressed audio around 160 kbps Opus or 128 kbps AAC (up to ~256 kbps AAC with Premium), and that converting that to 320 kbps MP3 or FLAC cannot add detail; it is re-compression that grows the file. [MediaHuman: 320 kbps/FLAC myth](https://www.mediahuman.com/blog/youtube-to-mp3-320kbps-flac-quality-myth/)
- **[I]** Offer the target 320 kbps MP3 because the user asked for MP3 compatibility, but call it a **transcoded derivative**, not "higher quality". If the Track Library can retain the original stream and AVFoundation can play it, preserve the original M4A/AAC where available; do not force a lossy-to-lossy transcode unless MP3 is actually required. SoundCloud's original may already be lower-bitrate MP3 or another codec; re-encoding cannot improve it.
- **[I]** Artwork and tags embedded by yt-dlp are untrusted draft metadata. Display them, allow correction, and store source fields separately; do not overwrite an existing Track's curated metadata from a download match.

### 5.3 Architecture constraints on macOS

- **[I]** Use the normal ingest pipeline after download: write to an app-owned staging directory, probe duration/codec with ffprobe/AVFoundation, reject malformed files, compute a hash, then import as a Track. A partial/failed download is not a Track, a Playlist Entry, or a Tombstone.
- **[I]** Keep the downloader outside the playback path and in a separate helper process (same isolation principle as `06-macos-stack-stability.md`). Run it only on explicit user action, expose progress/cancel, kill and clean up partial files, and never run it from the live playback helper.
- **[I]** Pass arguments to the helper as an argument vector, never through a shell with an interpolated URL/title. Restrict input to `https` and expected domains unless a broader source list is deliberately approved. Use an absolute staging path and an output template ending in `%(ext)s`; yt-dlp's README notes its output-template security checks depend on this.
- **[I]** If sandboxed, the app/helper needs network-client entitlement and a writable staging location (container or security-scoped user-selected folder). [Apple: network client entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client). All nested helper executables must be signed, hardened, and notarized with the app; the live app should still launch and function without ever invoking them. Test the sandboxed helper path early.
- **[I]** Do not monitor the clipboard continuously. MediaHuman offers clipboard tracking, but an explicit Paste Link action avoids capturing unrelated secrets and is sufficient for a single operator.
- **[I]** Cookies/browser sign-in should be opt-in, stored in Keychain if persisted at all, redacted from logs, and excluded from crash/diagnostic exports. If cookie access under the sandbox is awkward, leave it out of the first version rather than weakening the app.
- **[I]** GPLv3+ helper binaries can impose source/notice obligations on distribution. Get licensing review before shipping; App Store distribution adds uncertainty for GPLv3 code. The Developer ID/notarized DMG path in `06-macos-stack-stability.md` is the cleaner fit, but this is not legal advice. **[U]** final distribution + licence plan.

---

## 6. What curation/download could mean beyond this pass

MediaHuman is an acquisition utility; it does not know about Main/Walk-in/Walk-out, Cues, Hard Cuts, Levels, Joins, BPM, or loudness. The differentiator of this app is the editable class arrangement and reliable Live playback, not having the largest downloader. **[I]**

Ranked feature candidates:

1. **Online Intake shelf (the only strong next-pass candidate).** User explicitly pastes one URL (or later an authorized playlist/channel URL), chooses "Get track", and a download job writes into a staging shelf. The app probes the file, runs the normal BPM/loudness/waveform analysis, presents source quality, editable title/artist/artwork, and provenance, then the user explicitly adds it to the **Track Library**. It is not a Playlist and cannot reach Live until the user arranges it. Value: one-step acquisition with the same ingest guarantees as local files.
2. **Preserve source + explicit derivative.** Record source URL/provider ID, fetch date, original format/bitrate, and whether the previewed artifact is the source or a 320 kbps MP3 transcode. If disk cost is acceptable, keep the source and make the MP3 derivative optional. This is a data-model decision more than a downloader feature.
3. **Metadata/artwork repair for local Tracks.** Optional online cover/title lookup with preview and explicit apply, similar to MediaHuman Audio Converter's cover search but subordinate to the app's curated metadata. Must not overwrite existing fields automatically, must work with no network, and cannot become a prerequisite for import.
4. **Manual "check source for new items" for a channel/playlist.** A button that checks and places new candidates on the intake shelf; no unattended auto-download, no background polling. Defer until the user asks for it; YouTube availability, rate limits, and playlist membership changes make this the least reliable part of MediaHuman's feature set.
5. **Out of scope / reject:** Spotify or Apple Music playlist import, in-app streaming or discovery, automatic bulk scraping, background clipboard monitoring, and auto-sync of streaming playlists into class Playlists. They add online dependencies and legal/maintenance surface without improving live-class reliability.

---

## 7. Decisions this domain forces

1. **Core boundary:** downloading is optional online preparation, never part of live playback or the offline acceptance path. The app must remain fully usable with no network and no downloaded content.
2. **Source boundary:** explicit user-initiated URLs only; no Spotify/Apple Music audio; no DRM bypass; no "any SoundCloud track" claim. The user must confirm they are entitled to save the content.
3. **MediaHuman boundary:** do not embed, redistribute, or depend on MediaHuman. Its app can be a manual fallback on the user's Mac only. `yt2mp3://` is a URL handoff, not an API; do not treat it as a product interface without testing and legal confirmation.
4. **Implementation choice if built:** a replaceable subprocess helper (yt-dlp + ffmpeg/ffprobe + JS runtime) behind a narrow app-owned interface, with pinned versions, signature/hash verification, explicit staging, validation, and update policy. Do not write a native extractor or put extraction in the playback process.
5. **Audio policy:** decide whether 320 kbps MP3 is a hard compatibility requirement or just a preference. If hard, keep the source where feasible and mark the MP3 as transcoded; never present 320 kbps as an upgrade.
6. **Curation boundary:** downloads land on an Online Intake shelf; only validated files become Tracks; only users place Tracks into Playlists and add Cues/Edits/Joins. Metadata and artwork from a URL are drafts until approved.
7. **Distribution/licensing:** resolve GPLv3+ (yt-dlp standalone), ffmpeg build licence, and App Store vs Developer ID before shipping any helper. The current report's recommendation is Developer ID DMG, but legal sign-off is still required.

---

## 8. Risks

- **External breakage [F/I]:** site changes break extractors; yt-dlp itself warns stable can be stale. A frozen helper becomes a dead feature. Mitigation: versioned helper, visible health/error states, update with app, never live-class dependency.
- **Terms/copyright [F/I]:** YouTube prohibits unauthorised downloads and automated access; SoundCloud permits capture only where uploader enables it; Spotify is DRM-protected. Legal exposure is real even if MediaHuman advertises the capability. Mitigation: explicit user action and rights acknowledgement, no DRM, no scraping/automation defaults.
- **Licence/supply chain [F/I]:** GPLv3+ yt-dlp artifact, GPL/LGPL ffmpeg build, Deno/runtime licences; binaries fetched at runtime are an RCE supply-chain risk. Mitigation: pin/verify/sign, legal review, avoid self-update into the bundle.
- **Security [I]:** untrusted URLs, cookies, output filenames/templates, and media parsing. Mitigation: argv-only invocation, https-only, isolated helper, no unsafe yt-dlp compat flags, staging + probe, cookie opt-in, redact logs.
- **Quality expectation [F/I]:** 320 kbps MP3 from a lossy stream is larger, not better; users may blame the app for source-limited audio. Mitigation: show source bitrate/codec and derivative status.
- **Metadata/artwork errors [I]:** auto-detected artist/title and cover art can be wrong or for a different recording. Mitigation: draft/review step, provenance, manual edit, no automatic overwrite.
- **Operational drag [I]:** MediaHuman and helper tools become another update treadmill for a single maintainer. Every new network feature competes with reliability work for the one operator.
- **Privacy [I]:** clipboard tracking and browser cookies expose unrelated data. Mitigation: explicit paste only, cookies off by default; no diagnostic export of them.

---

## 9. Open questions for grill-me

1. **Need:** does she actually need in-app downloading, or is a manually populated folder enough? Which sources and how often: YouTube, SoundCloud, Bandcamp, something else?
2. **Rights/use:** what content does she plan to download, and is it her own, licensed, or otherwise permitted? Does SoundCloud uploader-enabled download cover her use case?
3. **MP3 requirement:** is 320 kbps MP3 a hard requirement (e.g. a specific player/PA), or would original M4A/AAC or another local format be acceptable? Is retaining the source acceptable storage-wise?
4. **Scope of URLs:** single tracks only first, or are playlists/channels required? Is "new upload" tracking actually needed, or is it a nice-to-have?
5. **Online prep:** is an occasional online prep workflow acceptable for a feature that is off during class? Who updates the app/helper, and on what schedule?
6. **Authentication:** does she need private, age-restricted, or YouTube Premium audio? Would she sign in through cookies, and who accepts the credential-handling risk?
7. **Curation:** does "curation" mean only URL intake + metadata repair, or is she expecting discovery/recommendations/streaming? Confirm the latter is out of scope.
8. **Distribution:** is this only for her Mac, or might it be shared/sold? That determines whether GPLv3/ToS/App Store constraints are practical or blocking.
9. **MediaHuman:** is it already installed/licensed on her Mac? Would a manual "open MediaHuman, then import the folder" workflow be acceptable as a trial before building anything?
10. **Target hardware/macOS:** Apple silicon/Intel and minimum macOS for any helper binaries? The same question as report 06, but it directly affects which yt-dlp/ffmpeg/Deno artifacts are supportable.

---

## Sources

### MediaHuman (vendor primary)

- Products: https://www.mediahuman.com/products7.html
- Download center: https://www.mediahuman.com/download3.html
- YouTube to MP3 Converter: https://www.mediahuman.com/youtube-to-mp3/32/
- Getting started (default 192 kbps, up to 320): https://www.mediahuman.com/howto/getting-started-youtube-to-mp3.html
- Video Downloader: https://www.mediahuman.com/youtube-video-downloader/32/
- Audio Converter: https://www.mediahuman.com/audio-converter/
- Waverio: https://www.mediahuman.com/waverio/
- Spotify playlist guide: https://www.mediahuman.com/howto/spotify-playlist-to-mp3.html
- SoundCloud guide: https://www.mediahuman.com/howto/download-mp3-from-soundcloud.html
- 320 kbps/FLAC explanation: https://www.mediahuman.com/blog/youtube-to-mp3-320kbps-flac-quality-myth/
- Browser integration (`yt2mp3://`): https://www.mediahuman.com/youtube-to-mp3-converter/browser-integration6.html
- Terms of Use: https://www.mediahuman.com/tos.html

### yt-dlp / ffmpeg / Homebrew

- yt-dlp repository and README: https://github.com/yt-dlp/yt-dlp
- yt-dlp release 2026.12.12: https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12
- yt-dlp EJS wiki: https://github.com/yt-dlp/yt-dlp/wiki/EJS
- yt-dlp FFmpeg-Builds (no macOS builds): https://github.com/yt-dlp/FFmpeg-Builds
- FFmpeg legal/licensing: https://www.ffmpeg.org/legal.html
- Homebrew yt-dlp formula: https://formulae.brew.sh/formula/yt-dlp
- Homebrew ffmpeg formula: https://formulae.brew.sh/formula/ffmpeg

### Platform and service terms

- YouTube Terms of Service: https://www.youtube.com/t/terms
- SoundCloud Terms of Use: https://soundcloud.com/terms-of-use
- SoundCloud API Terms of Use: https://developers.soundcloud.com/docs/api/terms-of-use
- Spotify: Listen offline: https://support.spotify.com/us/article/listen-offline/
- Spotify Web API overview: https://developer.spotify.com/documentation/web-api
- Spotify web player help (protected content): https://support.spotify.com/us/article/web-player-help/
- Apple network client entitlement: https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client
- Apple sandbox/file access and notarization: see `06-macos-stack-stability.md` sources.
