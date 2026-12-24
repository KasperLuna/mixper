# Fitness Playlist App

Fully local macOS app for building and running fitness-class playlists from
DRM-free audio files. The app is organized around a Start Page (Track Library
and Playlists tabs), the Playlist Workspace (Edit Mode preview plus locked Live
playback via preflight), and a local SQLite library with non-destructive Edits
and shared Track Segments. See
`docs/superpowers/specs/2026-12-25-track-library-playlist-workspace-design.md`
and `CONTEXT.md`.

## Build

`project.yml` is the source of truth for the Xcode app target
(`FitnessPlaylistApp.xcodeproj` is generated from it on macOS with XcodeGen
2.49.1). SwiftPM can compile-check too:

```bash
xcodegen generate
swift build
swift test
xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'
```

Test suites cover storage/foreign keys, repositories, import/analysis/source
folders, Track Library and Track Inspector, Playlist catalog/workspace/waveform
edits, Edit preview, Live traversal/safety, recovery/journal, backup/export,
updater, and `AppShellIntegrationTests` for navigation, Live gating, and
relaunch restore.

The app target is ad-hoc signed (`CODE_SIGN_IDENTITY = "-"`), non-sandboxed,
macOS 14+, arm64, bundle id `com.kasperluna.FitnessPlaylistApp`.

## Acceptance status

**Not yet achieved.** The automated suite (304 tests) is green via `swift test`
and `xcodebuild test` on macOS 27.0.1 / Xcode 27.3 (2026-12-25). The manual
redesign UX/audio checklist in `docs/acceptance-checklist.md` has **not** been
executed; no manual visual, gesture, or audible verification is claimed. Still
pending: that manual pass, the two instructor calibration sessions (BPM ground
truth, live rehearsal), the ONNX Runtime / BeatThis! wiring spike, and the
Sparkle-vs-custom-updater spike. The runbooks, session record tables, and the
BPM measurement script (`docs/acceptance/measure-bpm.js`) are in
`docs/acceptance-checklist.md`. **No class-critical use before every box there
passes.**

## Pinned versions

| Component | Pin |
| --- | --- |
| Xcode | 27.3 (27C47) |
| Swift | Apple Swift 6.4.4 (`swiftlang-6.4.4.3.6`); app/tests build in Swift 5 language mode |
| GRDB | 7.12.1 (revision `ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d`; `Package.resolved` committed) |
| SQLite | macOS 27.3 SDK libsqlite3 3.54.0 (≥ 3.51.3, WAL-reset fix present) |
| ONNX Runtime | **not vendored** — arm64 wiring at Mac step (Task 6 spike) |
| BeatThis! models | `small0` / `final0` — weights **not vendored**; wired at Mac step |
| Loudness | pure-Swift BS.1770 (`bs1770-swift-v1`); libebur128 **not vendored** (revisit only if true-peak parity fails at Mac step) |

Analyzer version tokens are recorded per analysis row exactly as the code emits
them: `beatthis-small0-ort-TBD-at-Mac-step` (runtime token is filled at the Mac
step) and `bs1770-swift-v1`. No invented exact versions.

## Persistence

GRDB + SQLite in WAL mode, `synchronous=FULL`, `foreign_keys=ON`. Migrations run
on every open and stamp `library_setting.schema_version`. Backups use `VACUUM INTO`
(never copy a live WAL). Schema is **v5** (a destructive cutover for local
disposable data): `playlist_entry` stores roles/positions/presentation/Join,
`playlist_cue` and `playlist_edit` store Entry-bound Cues and Edits,
`track_segment` stores shared Track Segments, `source_folder` stores configured
Source Folders, and `playback_state` journals logical entry/effective/source
positions. `audio_analysis.bpm_locked` pins a manual BPM lock across
analyzer-version reanalysis, and `track.bpm_tag` stores the file's embedded BPM
tag read at ingest. Schema tables: `track`, `track_segment`, `audio_analysis`,
`waveform_peaks`, `beat`, `playlist`, `playlist_entry`, `playlist_cue`,
`playlist_edit`, `source_folder`, `library_setting`, `playback_state`.

## Gatekeeper (first launch on each Mac)

The app is ad-hoc signed and **not notarized** (free distribution, no paid Apple
Developer ID), delivered as a zip from a public GitHub Release. On a new Mac the
first launch is blocked once:

1. Unzip and move `FitnessPlaylistApp.app` to `/Applications` (or wherever it will live).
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
  "zipURL": "https://github.com/<owner>/<repo>/releases/download/v1.2.0/FitnessPlaylistApp-1.2.0.zip",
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
`.app` moves to `../PreviousVersions/FitnessPlaylistApp-<version>.app` (collision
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
   `codesign --force --deep --sign - FitnessPlaylistApp.app`.
2. Zip the bundle with its parent:
   `ditto -c -k --keepParent FitnessPlaylistApp.app FitnessPlaylistApp-<version>.zip`.
3. Hash the zip: `shasum -a 256 FitnessPlaylistApp-<version>.zip`.
4. Sign the zip bytes with the release Ed25519 private key (held outside the
   repo), base64 the signature, and write `appcast.json` with the four fields.
5. Create the GitHub Release on the public repo tagged `v<version>`; attach the
   zip and `appcast.json`.
6. Previous-version retention: the install move keeps the prior `.app` in
   `PreviousVersions/`; update the version in Xcode for each release.
7. Re-check the Gatekeeper instructions above; they ship with the release.
