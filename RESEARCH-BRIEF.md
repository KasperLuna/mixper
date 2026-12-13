# Research brief — fitness playlist app (macOS, local-first)

Status: RESEARCH ONLY. No product code, no scaffolding, no dependencies installed.
Output per agent: one Markdown file under `docs/research/` + short return summary.

## User / problem
- Primary user: fitness instructor (sister of requester), uses Apple Music on macOS to build playlists for classes she facilitates.
- Recent Apple Music updates made her workflow unstable. Build a tailor-made replacement.
- Professional / high-demand live use: tolerance for instability or bugs is EXTREMELY LOW.
  Stability, reliability, consistency are acceptance criteria, ahead of feature breadth.

## Functional requirements (initial, not exhaustive)
1. Runs on macOS, completely locally, no internet requirement.
2. Accepts and plays any standard form of audio file.
3. Can build and maintain playlists (used for workouts/classes).
4. Can display metadata on ingest; BPM detection even on non-BPM-tagged songs is important.
5. Can create in-line (in-playlist) cuts into each song to accommodate audio transitions simply.
6. Reliable audio normalization to keep all songs within a certain range of loudness.

## Known unknowns (flag, do not invent answers)
- Source files: local files only? Apple Music library / DRM / MusicKit constraints? Purchased vs streamed?
- Library size, formats/codecs in practice (MP3/AAC/WAV/FLAC/AIFF/ALAC...), file locations.
- Live class workflow: one output or cue/preview? Mid-class edits, skip/reorder, timing cues?
- Hardware: Mac model/macOS versions to support, speakers/PA, Bluetooth/AirPlay latency?
- Exact loudness target range, BPM accuracy needs (for choreography?), cut semantics (trim/fade/crossfade).

## Cross-cutting constraints for every report
- Offline-first: every recommended feature must work with no network.
- Cite primary sources (Apple Developer docs, IETF/RFC, ITU, library docs/repos) with URLs.
- Separate: verified fact / inference / unknown-needs-grill.
- Honey: terse prose, no filler, exact identifiers/versions/commands. Code blocks only if a
  command/API signature is the evidence.
- End with: decisions this domain forces + risks + open questions for grill-me.
