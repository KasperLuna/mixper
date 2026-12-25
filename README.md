# mixper

Fully local macOS app for building and running fitness-class playlists from
DRM-free audio files. The app is organized around a Start Page (Track Library
and Playlists tabs), the Playlist Workspace (Edit Mode preview plus locked Live
playback via preflight), and a local SQLite library with non-destructive Edits
and shared Track Segments. See
`docs/superpowers/specs/2026-12-25-track-library-playlist-workspace-design.md`
and `CONTEXT.md`.

## Build

`project.yml` is the source of truth for the Xcode app target
(`Mixper.xcodeproj` is generated from it on macOS with XcodeGen
2.49.1). SwiftPM can compile-check too:

```bash
xcodegen generate
swift build
swift test
xcodebuild test -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS'
```

Test suites cover storage/foreign keys, repositories, import/analysis/source
folders, Track Library and Track Inspector, Playlist catalog/workspace/waveform
edits, Edit preview, Live traversal/safety, recovery/journal, backup/export,
updater, and `AppShellIntegrationTests` for navigation, Live gating, and
relaunch restore.

The app target is ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`), non-sandboxed,
macOS 14+, arm64, bundle id `com.kasperluna.mixper`.

## Acceptance status

**Not yet achieved.** The automated suite is green via `swift test` and
`xcodebuild test` on macOS 27.0.1 / Xcode 27.3 (2026-12-25); ONNX Runtime 1.24.2
with bundled BeatThis! `small0`/`final0` models is wired. The manual redesign
UX/audio checklist in `docs/acceptance-checklist.md` has **not** been executed;
no manual visual, gesture, or audible verification is claimed. Still pending:
that manual pass, the two instructor calibration sessions (BPM ground truth,
live rehearsal), and the Sparkle-vs-custom-updater spike. The runbooks, session
record tables, and the BPM measurement script (`docs/acceptance/measure-bpm.js`)
are in `docs/acceptance-checklist.md`. **No class-critical use before every box
there passes.**

## Pinned versions

| Component | Pin |
| --- | --- |
| Xcode | 27.3 (27C47) |
| Swift | Apple Swift 6.4.4 (`swiftlang-6.4.4.3.6`); app/tests build in Swift 5 language mode |
| GRDB | 7.12.1 (revision `ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d`; `Package.resolved` committed) |
| SQLite | macOS 27.3 SDK libsqlite3 3.54.0 (≥ 3.51.3, WAL-reset fix present) |
| ONNX Runtime | 1.24.2 via `w20labs/onnxruntime-swift-package-manager` (exact pin; revision `9366a7c8120c9db8d03c645d0737a28cc138d466`) |
| BeatThis! models | `small0` / `final0` + fixed `logmel`, bundled in `Mixper/Resources/Models`; MIT (CPJKU BeatThis!, converted by `nilsbc/beat-this-onnx`); hashes in `Resources/Models/SHA256SUMS` |
| Loudness | BS.1770 Swift (`bs1770-swift-v1`) with Accelerate vDSP true-peak convolution; libebur128 **not vendored** (revisit only if true-peak parity fails at Mac step) |

Model file SHA-256 pins:
- `beat_this_small0.onnx`: `53fda6e96afae7f44d898fa5f020272eda967a92839306bf7a3d0898fb8a0d9a`
- `beat_this_final0.onnx`: `a7e2c68b27f9db6a73416017f784ea8551a01373f4955a98db018827760c4a14`
- `logmel.onnx`: `f5afa499f5a42b05ea89a214561170cd4b76f92d67d3227f7c9833e8d79bbb43`

Analyzer version tokens are recorded per analysis row exactly as the code emits
them: `beatthis-small0+final0-ort-1.24.2+bs1770-swift-v1` (queue composition)
and `bs1770-swift-v1`.

## Persistence

GRDB + SQLite in WAL mode, `synchronous=FULL`, `foreign_keys=ON`. Migrations run
on every open and stamp `library_setting.schema_version`. Backups use `VACUUM INTO`
(never copy a live WAL). Schema is **v6** (v5 destructive workspace cutover
plus incremental v6 curation columns): `track.comment`, `track.play_count`,
and `track.folder_id` join `library_folder`; `playlist_entry` stores
roles/positions/presentation/Join,
`playlist_cue` and `playlist_edit` store Entry-bound Cues and Edits,
`track_segment` stores shared Track Segments, `source_folder` stores configured
Source Folders, and `playback_state` journals logical entry/effective/source
positions. `audio_analysis.bpm_locked` pins a manual BPM lock across
analyzer-version reanalysis, and `track.bpm_tag` stores the file's embedded BPM
tag read at ingest. Schema tables: `track`, `library_folder`, `track_segment`,
`audio_analysis`, `waveform_peaks`, `beat`, `playlist`, `playlist_entry`,
`playlist_cue`, `playlist_edit`, `source_folder`, `library_setting`,
`playback_state`.

## Downloads and appearance

**Download Audio…** in the Track Library downloads audio links from any HTTPS
site yt-dlp supports (for example SoundCloud) as 320 kbps MP3 into a chosen
Source Folder, then scans/imports through the normal pipeline. Spotify links
are rejected (DRM). No terminal or Homebrew is needed: on first download,
Mixper installs pinned `yt-dlp` and FFmpeg (`ffmpeg`/`ffprobe`) into
`~/Library/Application Support/Mixper/Tools/` and verifies each download's
SHA-256 before installing. **Update Tools** in the Download Audio sheet
re-fetches the pinned versions; a failed download job caused by a missing or
broken tool offers **Update Tools…**. See
`docs/superpowers/specs/2026-12-25-in-app-download-tools-design.md`. Download
research and MediaHuman capability notes live in
`docs/research/07-mediahuman-download-curation.md`.

Appearance is System / Light / Dark from the app menu or Start Page; the Live
stage stays dark. See
`docs/superpowers/specs/2026-12-25-library-curation-playback-enhancements-design.md`.

## Gatekeeper (first launch on each Mac)

The app is ad-hoc signed and **not notarized** (free distribution, no paid Apple
Developer ID), delivered as a zip from a public GitHub Release. On a new Mac the
first launch is blocked once:

1. Unzip and move `Mixper.app` to `/Applications` (or wherever it will live).
2. Try to open it once. macOS reports that it cannot verify the app.
3. Open System Settings → Privacy & Security, scroll to the blocked-app notice,
   click **Open Anyway**, authenticate.
4. Confirm **Open** in the follow-up dialog.

This is one-time per Mac. Do not add a Gatekeeper bypass: the app is never
quarantine-stripped for the user.

## Update mechanism

v1 ships the **small custom updater** in `Core/Updates/AppUpdater.swift`: explicit
in-app check only, GitHub Releases feed, mandatory checksum + Ed25519
verification, previous `.app` retained, rollback, persisted freeze toggle.
Nothing is automatic; a frozen app makes zero network calls for prompts, while a
manual check still runs.

Menu commands: **Check for Updates…** (manual check → confirm → install),
**Roll Back to Previous Version…**, and **Export Diagnostics…** (save panel).
Check/Roll Back and the Import menu items are disabled during Live and while a
check/install is in flight. The freeze toggle lives in the app menu; no separate
Settings screen or frozen badge is shown in the redesign.

**Sparkle was not adopted now.** The Mac step must run the deferred spike before
switching, because a wrong choice strands updates. Switch-to-Sparkle criteria:
Sparkle verifies EdDSA signatures across two consecutive ad-hoc-signed updates
with no signature-continuity break, app-delivered updates survive quarantine
without extra user steps beyond the documented one-time Gatekeeper open, and a
Sparkle rollback restores a working bundle. Spike checklist (Mac, expected branch
`spike/updater-mac`, not yet created — the Linux host cannot run it):

- signature continuity under ad-hoc signing across consecutive updates;
- quarantine behaviour of app-delivered updates (downloaded zip/app xattrs,
  first-launch prompts);
- rollback swap of the running bundle.

No Sparkle dependency is added until that spike passes.

**Placeholders to fill at Mac release setup:** `GitHubReleaseFeedProvider.owner` /
`.repo` and `AppUpdater.productionPublicKey` are clearly marked placeholders.
Never guess a real repo. Generate the Ed25519 keypair at release setup, embed only
the base64 public key, and keep the private key outside the repository.

### Feed format (exact)

`appcast.json` is an asset attached to the latest GitHub Release:

```json
{
  "version": "1.2.0",
  "zipURL": "https://github.com/<owner>/<repo>/releases/download/v1.2.0/Mixper-1.2.0.zip",
  "sha256": "<lowercase hex SHA-256 of the zip bytes>",
  "signature": "<base64 Ed25519 signature over the zip bytes>"
}
```

The provider does `GET https://api.github.com/repos/<owner>/<repo>/releases/latest`,
finds the asset named `appcast.json`, fetches its `browser_download_url`, and
decodes the JSON above. The zip is downloaded from `zipURL`. Install proceeds
only when **both** the SHA-256 matches **and** the Ed25519 signature verifies
(CryptoKit `Curve25519.Signing`); a placeholder or wrong-length public key fails
closed with `.unconfiguredKey`. Extraction uses `/usr/bin/ditto -x -k`.

Swap/rollback: the new bundle is staged beside the running app; the current
`.app` moves to `../PreviousVersions/Mixper-<version>.app` (collision
is a named error, never an overwrite), then the staged bundle moves in. Any
failure before the swap leaves the running bundle untouched. Relaunch activates
the new bundle and terminates the old process after 0.5 s. Rollback swaps the
newest retained previous bundle back in, displacing the current one as
`...-failed.app`. Moving a running `.app` must be verified on the Mac (⚠️
Mac-verify).

## Diagnostics

`DiagnosticsExport.makeRedactedLog()` writes a local file with the app version,
schema version, distinct analyzer versions present in the database, and
track/playlist counts. No paths or usernames, no audio, no telemetry, no network.

## Release checklist

1. Build the app, then ad-hoc sign it:
   `codesign --force --deep --sign - Mixper.app`.
2. Zip the bundle with its parent:
   `ditto -c -k --keepParent Mixper.app Mixper-<version>.zip`.
3. Hash the zip: `shasum -a 256 Mixper-<version>.zip`.
4. Sign the zip bytes with the release Ed25519 private key (held outside the
   repo), base64 the signature, and write `appcast.json` with the four fields.
5. Create the GitHub Release on the public repo tagged `v<version>`; attach the
   zip and `appcast.json`.
6. Previous-version retention: the install move keeps the prior `.app` in
   `PreviousVersions/`; update the version in Xcode for each release.
7. Re-check the Gatekeeper instructions above; they ship with the release.
