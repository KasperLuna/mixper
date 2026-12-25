# Mixper

Mixper is a free macOS app for fitness instructors who build and run classes
from their own music. Import your audio files, arrange a playlist with cues and
clean edits, then follow it live from a locked, distraction-free player built
for teaching.

## Download and install

1. Open the [latest release](https://github.com/KasperLuna/mixper/releases/latest)
   and download `Mixper-<version>.zip`.
2. Unzip the download and move `Mixper.app` into your Applications folder.
3. Open Mixper. The first time, macOS will say it cannot verify the app because
   Mixper is distributed directly, outside the App Store.
4. Open **System Settings → Privacy & Security**, scroll down to the notice
   about Mixper, click **Open Anyway**, authenticate, then click **Open** in the
   follow-up dialog.

That confirmation is needed once per Mac. Mixper requires macOS 14 Sonoma or
later and runs on both Apple silicon and Intel Macs.

## What you can do

- **Keep your music in one place.** Add your Source Folders to the Track
  Library and Mixper analyses each track's waveform, tempo, beat grid, and
  loudness. Search by title, artist, folder, or notes, and keep comments and
  play counts on each track.
- **Build class playlists.** Arrange Main tracks, plus Walk-in and Walk-out
  tracks that do not count toward class time. Mixper keeps the playlist's total
  duration and time remaining up to date.
- **Add coaching cues and highlights.** Place Cues and shared Track Segments on
  the waveform so you can see build-ups, drops, and instructions while you
  teach.
- **Edit without touching your files.** Apply Hard Cuts to skip a section and
  Levels to change gain. Your original audio files are never modified, and every
  edit can be undone.
- **Blend tracks smoothly.** Choose a crossfade, fade out/in, or hard cut between
  consecutive playlist entries.
- **Run the class in Live mode.** Live locks the interface down to large,
  glanceable controls and follows the playlist in real time. Hold-to-confirm
  controls help prevent accidental taps, and Mixper can recover your place if
  playback is interrupted.
- **Download audio from the web.** Use **Download Audio…** in the Track Library
  to paste a link from SoundCloud or another supported site and import it as a
  320 kbps MP3. Mixper installs the helper tools it needs automatically; Spotify
  links are not supported because of their DRM.
- **Back up and move your library.** Export a backup bundle, restore it on
  another Mac, and keep a redacted diagnostics file handy if you need to report
  a problem.
- **Make it yours.** Choose System, Light, or Dark appearance from the app menu
  or the Start Page.

## Updates and rollback

Mixper checks for updates only when you ask it to: choose
**Mixper → Check for Updates…** from the menu. Updates download from GitHub
Releases and are verified before installation. If you ever need to go back,
**Roll Back to Previous Version…** restores the previous app. You can also
turn update prompts off from the app menu while still checking manually.

## Your data stays on your Mac

Your library, playlists, cues, edits, and playback history are stored locally
in a database on your Mac. There is no account to create, no telemetry, and no
background network activity. Mixper connects to the internet only when you
check for updates or use Download Audio.

## Getting help

Open **Help → Mixper Help** for searchable guidance inside the app. To report a
problem, use **Mixper → Export Diagnostics…** and include the exported file,
which contains app and library counts but no paths, usernames, or audio.

## For developers

Build instructions, release steps, architecture notes, and the update feed
format live in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md). Domain terminology
is defined in [CONTEXT.md](CONTEXT.md).
