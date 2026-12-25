# mixper rebrand — design

## Intent

Rename the product from Fitness Playlist / `fitness-playlist-app` to **mixper** (lowercase m), and carry the new logo, wordmark, and coral-on-navy identity through the code, app bundle, runtime identity, docs, GitHub remote, and Paseo project. There are no consumers yet, so this is a clean break: no data migration, no compatibility shims, no aliases for old identifiers.

## Goals

- No old product identifiers remain: `FitnessPlaylistApp`, `FitnessPlaylist`, `Fitness Playlist`, `fitnessplaylist`, `fitness-playlist-app`, `.fitnesslibrary` are gone from code, config, runtime paths, docs, and external names.
- The app ships as `Mixper.app`, shows lowercase `mixper` as its display/menu name, uses bundle id `com.kasperluna.mixper`, and has a real app icon and in-app wordmark.
- Brand palette is wired in: coral `#FE5139` accent and navy `#051035` surfaces, replacing the old blue Live accent.
- Full test suite passes on macOS and the built app's Info.plist carries the new identity.

## Non-goals

- Rewriting git history or existing commits.
- Migrating old Application Support data, UserDefaults, or `.fitnesslibrary` bundles.
- Changing domain vocabulary (Track, Playlist, Cue, Live, etc.) or feature behavior.
- Changing prose that describes the use case (`fitness classes`, `fitness instructor`) in research docs; only product names and technical identifiers change.
- Renaming the physical canonical repo directory or touching Paseo/opencode internal state during this session (see Paseo safety).

## Constraints

- This session runs in a Paseo-managed worktree whose `.git` file points at `~/Documents/GitLab/fitness-playlist-app/.git/worktrees/moving-rat`. Moving that canonical directory or hand-editing Paseo's JSON/DB while the daemon runs would break this session.
- macOS host with `xcodegen`, `xcodebuild`, `swift`, `gh`, and ImageMagick (`magick`) available.
- GitHub repo `KasperLuna/fitness-playlist-app` is public; GitHub redirects old URLs after a rename.
- Logo source: `~/Library/Mobile Documents/com~apple~CloudDocs/Downloads - iCloud/Mixper Coral Play Logo.png` (1254×1254, navy `#051035` background, coral `#FE5139` mark + wordmark).

## Approaches considered

- **A. Full clean-break rename (chosen).** Rename module/target/folders/project/scheme, bundle id, runtime identity, app icon/palette/wordmark, docs, GitHub repo, Paseo project display name. Leaves zero old-name residue. Cost: broad mechanical diff, directory moves, regenerating the Xcode project, full test run.
- **B. Brand-surface only.** User-facing name/bundle/icon/docs change, internal module stays `FitnessPlaylistApp`. Smaller diff but old name lives forever in code and imports. Rejected: contradicts "whole project".
- **C. Identity only.** Repo/bundle/display-name rename, defer icon/palette/wordmark. Rejected: does not incorporate the supplied logo identity.

## Identity map

| Surface | Old | New |
|---|---|---|
| Swift module/target/app dir | `FitnessPlaylistApp` | `Mixper` |
| Test target/dir | `FitnessPlaylistAppTests` | `MixperTests` |
| Xcode project / scheme | `FitnessPlaylistApp` | `Mixper` |
| App source file / App type | `FitnessPlaylistApp.swift` / `FitnessPlaylistApp` | `MixperApp.swift` / `MixperApp` |
| App bundle id | `com.kasperluna.FitnessPlaylistApp` | `com.kasperluna.mixper` |
| Test bundle id | `com.kasperluna.FitnessPlaylistAppTests` | `com.kasperluna.mixper.tests` |
| Product name | `FitnessPlaylistApp` | `Mixper` |
| Display + bundle name | `Fitness Playlist` | `mixper` (both `CFBundleDisplayName` and `CFBundleName`) |
| Application Support dir | `FitnessPlaylist` | `Mixper` |
| Updates defaults key prefix | `FitnessPlaylistApp.updatesFrozen` | `Mixper.updatesFrozen` |
| Drag UTType | `com.kasperluna.fitnessplaylist.library-track-ids` | `com.kasperluna.mixper.library-track-ids` |
| Export bundle extension | `.fitnesslibrary` | `.mixperlibrary` |
| Diagnostics filename | `FitnessPlaylist-Diagnostics.log` / `FitnessPlaylist-Diagnostics-<uuid>.log` | `mixper-Diagnostics.log` / `mixper-Diagnostics-<uuid>.log` |
| Queue/label strings | `FitnessPlaylist.AnalysisQueue`, `FitnessPlaylist.SourceFolderCoordinator.*` | `Mixper.AnalysisQueue`, `Mixper.SourceFolderCoordinator.*` |
| Live sleep reason | `Fitness Live session` | `mixper Live session` |
| Test temp dir prefixes | `FitnessPlaylist*` | `Mixper*` |
| Startup error copy | `Could not start Fitness Playlist:` | `Could not start mixper:` |
| Docs product names/paths | `FitnessPlaylistApp` / `Fitness Playlist` / `fitness playlist` | `Mixper` / `mixper` / `mixper` |

## Brand integration

- **Palette.** Add `AccentColor.colorset` with coral `#FE5139` (sRGB 0.996, 0.318, 0.224) so SwiftUI `Color.accentColor` picks it up. In `LivePalette`, replace blue `accent` with coral and retune `alarm` to a distinct crimson/rose (e.g. `#E11D48`) so pause/alarm states are not confused with coral selection accents. Keep caution amber. Navy is confined to the app icon tile and Live's dark chrome: retint `LivePalette` background/chrome/sidebar/panel from neutral near-black to navy-tinted darks derived from `#051035`. Light/System appearance and the appearance picker stay system-colored; the app is not restyled app-wide to navy.
- **App icon.** Generate a macOS `AppIcon.appiconset` (16, 32, 128, 256, 512 @1x/@2x) from the mark-only portion of the source PNG: coral mark centered on a navy rounded-square tile with standard macOS padding. Render at 2048 and downscale for clean edges.
- **Wordmark.** Extract transparent-background coral assets from the source PNG (`magick` color-key on navy): `BrandWordmark` and full `BrandLockup` imagesets. Place a compact lockup/wordmark at the left of the Start page header (accessible label `mixper`). The About panel inherits the new app name and icon from the bundle; no custom About window.
- **Asset catalog.** New `Mixper/Resources/Assets.xcassets`; `project.yml` sets `ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon`. Source files remain compiled by path so XcodeGen picks up the catalog.
- **SwiftPM compatibility (my call).** `swift build` / `swift test` stay supported per README, so brand images load through a small helper: under `#if SWIFT_PACKAGE` use `Bundle.module` (with the catalog/raw assets declared as SwiftPM resources), otherwise the main bundle. `AppIcon` is Xcode-catalog-only. Wordmark assets are transparent coral PNGs, so they read on both Light and Dark system backgrounds without a backing plate.

## Paseo / opencode / GitHub (safe order)

- **GitHub:** `gh repo rename mixper` (repo becomes `KasperLuna/mixper`), then update the shared `origin` URL via the canonical repo config so all worktrees point at the new URL. Old URLs redirect.
- **Paseo project:** `paseo project rename prj_5f28f017cb97f0bb mixper` — supported CLI, display-name only, no path/state churn. Rename this workspace title to `mixper` via `paseo_update_workspace` (supported live update).
- **Paseo internals:** do not stop the daemon, do not edit `projects.json` / `workspaces*.json` / `paseo.db` by hand, do not move worktree or canonical directories during this session.
- **opencode:** do not edit `opencode.db`. Its project display name follows the canonical directory path; that path rename is deferred.
- **Deferred post-session step (documented, not executed):** rename `~/Documents/GitLab/fitness-playlist-app` → `~/Documents/GitLab/mixper`, repair worktree gitdir links with `git worktree repair`, and re-register/reopen the project so Paseo/opencode pick up the new path. Left to the user after this session ends so the live worktree is not broken.

## Execution outline

1. Move/rename source dirs and project files with `git mv`: `FitnessPlaylistApp/` → `Mixper/`, `FitnessPlaylistAppTests/` → `MixperTests/`, `FitnessPlaylistApp.swift` → `MixperApp.swift`; remove old `.xcodeproj`, regenerate `Mixper.xcodeproj` with `xcodegen generate` after updating `project.yml`; preserve the pinned `Package.resolved`.
2. Bulk-replace identifiers across Swift sources, tests, `Package.swift`, `project.yml`, `.gitignore`.
3. Update docs: `README.md`, `CONTEXT.md`, `RESEARCH-BRIEF.md`, `docs/SYNTHESIS.md`, `docs/acceptance-checklist.md`, and all `docs/superpowers/{specs,plans}` references to paths, bundle ids, extensions, and commands. Rename the two dated `fitness-playlist` design/plan files to `mixper` and fix links.
4. Build brand assets from the PNG and wire palette + wordmark into the app.
5. Verify, then do GitHub remote + Paseo project/workspace renames.

## Verification

- `rg -i "fitnessplaylist|fitness playlist|fitnesslibrary|fitness-playlist"` returns no product identifiers (only intentional domain prose in research docs, if any).
- `xcodegen generate` succeeds; `xcodebuild test -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS'` is green.
- Built `Mixper.app/Contents/Info.plist`: `CFBundleIdentifier=com.kasperluna.mixper`, `CFBundleDisplayName=mixper`, `CFBundleName=mixper`, icon key present; app icon renders.
- Visual check of Start page wordmark and coral accent in Edit + Live.
- `gh repo view KasperLuna/mixper` resolves; `paseo project ls` shows `mixper`; current workspace title reflects mixper.

## Left to the builder

- Exact crop boxes and anti-alias treatment when extracting mark/wordmark from the PNG.
- Exact alarm color value (distinct from coral) within the stated constraint.
- Whether to keep both root `Package.resolved` and the new xcodeproj workspace resolution file so dependency pins survive regeneration.
- Any incidental `fitness`-named symbols discovered outside the listed files, judged case by case.
