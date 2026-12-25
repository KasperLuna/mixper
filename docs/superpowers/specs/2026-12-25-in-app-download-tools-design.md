# In-App Download Tool Installation — Design

Date: 2026-12-25
Status: Proposed (awaiting approval)
Related: `CONTEXT.md`, `docs/research/07-mediahuman-download-curation.md`, `docs/superpowers/specs/2026-12-25-library-curation-playback-enhancements-design.md`

## Intent

Make **Download Audio** work on a fresh Mac with no terminal and no Homebrew.
On first use, Mixper fetches pinned `yt-dlp` and `ffmpeg`/`ffprobe` into
app-managed storage, verifies them, and proceeds. The audience is
non-technical, so the Download Audio sheet owns installation, progress,
errors, and updating.

## Goals

- Two tools only: `yt-dlp` plus `ffmpeg` and `ffprobe` from one LGPL build.
- Pinned versions, URLs, and SHA-256 checksums live in app source.
- Install into `~/Library/Application Support/Mixper/Tools/` (same app-support
  root as the Library, `AppShell.defaultLibraryRoot()`).
- Download Audio sheet shows install/update state without terminal
  instructions; Start Download triggers first-time install automatically.
- Explicit **Update Tools** action re-fetches pinned tools.
- Broaden accepted links to any HTTPS host yt-dlp supports; Spotify remains
  rejected.

## Non-goals

- No YouTube JS runtime (Deno/Node/QuickJS) and no YouTube-specific handling.
- No binaries inside the `.app` bundle.
- No remote manifest, no unpinned "latest" fetch, no yt-dlp self-update (`-U`).
- No automatic background network checks or unattended updates.
- No Homebrew requirement; PATH-installed tools remain a silent fallback for
  development.
- No parallel installs, resumable downloads, or partial-file resume.
- No App Store or sandbox migration in this pass.

## Approaches considered

1. **Own pinned FFmpeg build hosted as a release asset (chosen).** yt-dlp from
   its official GitHub release; FFmpeg/ffprobe built LGPL-only as universal
   binaries by this repo's CI and published as a release asset beside a
   checksum. Manifest in app source pins both. Clean licensing and a single
   trusted origin we control.
2. **Pinned third-party static FFmpeg build.** Less work now, but trusts and
   tracks another project's release cadence and build flags; Homebrew builds
   are GPL.
3. **Use system tools when present, else download.** Second unpredictable path
   for non-technical users.

## Decided behavior

### Pinned manifest

- `ToolManifest` in app source lists specs: tool id, version, HTTPS download
  URL, expected SHA-256, archive kind (raw executable or zip), installed file
  names, approximate size.
- `yt-dlp`: official GitHub release asset `yt-dlp_macos` (universal), checksum
  taken from that release's `SHA2-256SUMS`.
- FFmpeg: a release asset in `KasperLuna/mixper` containing universal `ffmpeg`
  and `ffprobe`, published with its SHA-256.
- App fetches only these literal URLs and never executes bytes whose hash does
  not match the manifest.

### FFmpeg build

- A repo CI workflow builds from a pinned FFmpeg source tag for arm64 and
  x86_64 and `lipo`s universal `ffmpeg` and `ffprobe`.
- Configure LGPL-only (`--disable-gpl --disable-nonfree --disable-version3`,
  no GPL external libraries), including what MP3 320 kbps conversion,
  metadata, and thumbnail embedding need (e.g. `libmp3lame`).
- Workflow produces the archive and `SHA256SUMS` and uploads them to the
  release tag. Release tag/asset names are stable and referenced by the app
  manifest.
- The FFmpeg release archive and release body include the LGPL license text
  and corresponding-source link/offer; the sheet's tool info surfaces license
  names and source links for yt-dlp (GPLv3+ artifact) and FFmpeg (LGPL-2.1+).

### Storage and install

- Tools directory: `~/Library/Application Support/Mixper/Tools/` with
  `yt-dlp`, `ffmpeg`, `ffprobe`, and `manifest.json` recording installed
  versions, hashes, and install date.
- Install stages downloads in a temp directory inside Tools, verifies each
  SHA-256 before `chmod 0755` and atomic move into place, then writes
  `manifest.json` last.
- Updating replaces only components whose pinned version or hash differs from
  installed state. A failed or cancelled update leaves the previous working
  install intact; staging is removed.
- Installed executables are trusted via the manifest and executable presence;
  no per-launch re-hash.
- One install/update at a time. Tool install and download jobs are serialized:
  Start Download whose tools are missing installs tools first, then enqueues
  the pasted URLs.

### Locating

- Locator checks the Tools directory first, then the existing PATH directories
  as a development fallback. Tools found on PATH count as Ready (versions are
  shown only when they come from the managed manifest); once managed tools
  exist they take precedence.
- `--ffmpeg-location` points at the directory holding `ffmpeg`/`ffprobe` so
  yt-dlp finds both.
- Update Tools always installs the pinned managed set into the Tools directory,
  even when PATH tools were providing Ready state.

### Download Audio sheet

- Copy updated: no Homebrew/install-it-yourself wording. Links: SoundCloud and
  other sites yt-dlp supports, one per line; Spotify still rejected.
- Tools status area:
  - Missing: states tools will be downloaded on first use, with approximate
    total size.
  - Ready: shows installed versions and an **Update Tools** button.
  - Installing/updating: determinate progress per component when the response
    gives a size, otherwise indeterminate; then "Installing…"; Start Download
    disabled; install can be cancelled, leaving the sheet open and no jobs
    queued.
  - Failed: plain-language message with Retry; previous working tools remain
    usable for failures during update.
- **Update Tools** works whether or not URLs are entered. If installed
  versions already match the manifest, it reports tools are up to date. It is
  disabled while any download job is queued or running; failed jobs are never
  auto-retried after an update.
- Download jobs keep their structured error (not just message text). A failed
  job caused by running a tool (`processFailed`) or missing tools shows an
  **Update Tools…** button in the Downloads section that opens the Download
  Audio sheet to run the update. Failed jobs never tell the user to install
  anything manually.

### Link validation

- Accept `https` only (no `http`), any host except Spotify hosts, which remain
  rejected as unsupported.
- Arguments still passed as an argument vector, never through a shell.

### Errors and components

- Replace `DownloadError.missingTool` copy with installer errors:
  download failed, checksum mismatch, install failed, cancelled; keep
  Spotify/unsupported/invalid URL, process, and output errors.
- New seams: `ToolManifest`/`ToolSpec`, a `DownloadToolInstalling` service
  with injectable downloader, hash verifier, and file operations, plus
  progress reporting; a small observable model for sheet tool state; locator
  checks app-managed Tools first.
- Existing `DownloadService`, `DownloadQueue`, and process runner keep their
  roles; only tool location and pre-download tool readiness change.

## Constraints

- Swift 5 language mode, macOS 14 minimum, SwiftUI.
- App is currently unsandboxed and ad-hoc signed; spawning downloaded
  executables from Application Support works there. Developer ID/notarized
  distribution may need its own review of runtime-downloaded helpers; the
  app should still launch and play local Tracks when tools are absent.
- Tests via `swift test`; no network or real tool binaries in tests.

## Testing

- Checksum verification: matching fixture installs; mismatch fails and leaves
  no executable or prior install changed.
- Atomic update: failed update preserves previous tools; unchanged components
  are not re-downloaded.
- Manifest parsing/validation and URL validation (`https` only, Spotify
  rejected, other hosts accepted).
- Locator prefers Tools directory over PATH; `--ffmpeg-location` is the tools
  directory.
- Sheet model transitions: missing → installing → ready, cancel, failure with
  retry, up-to-date update message, update-available state, Start Download
  gating.
- Download flow: missing tools install then enqueue; update offered on tool
  process failure.

## Left to the builder

- Exact pinned yt-dlp and FFmpeg versions, source tag, and FFmpeg configure
  flags beyond the LGPL-only and MP3/metadata requirements.
- CI trigger shape, release tag naming, archive format and asset names.
- Sheet visual layout details and progress typography.
