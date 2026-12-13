# Fitness Playlist App

Fully local macOS app for building and running fitness-class playlists from
DRM-free audio files. See `docs/superpowers/specs/2026-12-13-fitness-playlist-design.md`
and `docs/superpowers/plans/2026-12-13-fitness-playlist-v1.md`.

## Build

The Xcode project (`FitnessPlaylistApp.xcodeproj`) is generated on macOS over the
source tree in `FitnessPlaylistApp/`. Until then, SwiftPM can compile-check:

```bash
swift build
swift test
```

On macOS with the generated project:

```bash
xcodebuild test -scheme FitnessPlaylistApp -destination 'platform=macOS'
```

## Pinned versions (fill at Mac build step)

| Component | Pin |
| --- | --- |
| Xcode | TBD-at-Mac-build-step |
| Swift | TBD-at-Mac-build-step |
| GRDB | TBD-at-Mac-step (≥ current, SQLite pinned ≥3.51.3 per brief) |
| SQLite | ≥3.51.3 (WAL-reset fix) |
| BeatThis! model/runtime | Task 6, pinned per analysis result |

`Package.swift` currently declares GRDB `from: 7.0.0`; commit the exact
`Package.resolved` pin at the Mac build step.

## Persistence

GRDB + SQLite in WAL mode, `synchronous=FULL`, `foreign_keys=ON`. Migrations run
on every open and stamp `library_setting.schema_version`. Backups use `VACUUM INTO`
(never copy a live WAL). Schema tables: `track`, `audio_analysis`, `waveform_peaks`,
`beat`, `playlist`, `playlist_item`, `cut`, `edit_event`, `import_source`, `library_setting`,
`playback_state`.
