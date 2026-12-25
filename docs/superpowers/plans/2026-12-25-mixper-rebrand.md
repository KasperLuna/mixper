# mixper rebrand Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rename the product to lowercase `mixper` across code, Xcode project, runtime identity, app icon/wordmark/palette, docs, GitHub remote, and Paseo project, as a clean break with no migration.

**Architecture:** Mechanical rename of the Swift module/targets/folders first (existing tests carry the verification), then TDD for runtime identity constants and brand palette, then generated brand assets + SwiftUI wiring, then docs and external renames. Paseo internals and the canonical repo directory are left untouched during the live session.

**Tech Stack:** Swift 5 / SwiftUI / AppKit, XcodeGen (`project.yml`), SwiftPM (`Package.swift`), ImageMagick (`magick`), `xcodebuild`, `gh`, `paseo` CLI.

**Spec:** `docs/superpowers/specs/2026-12-25-mixper-rebrand-design.md`

## Global Constraints

- Display/menu name is lowercase `mixper`; product bundle is `Mixper.app`; Swift module/target is `Mixper`; tests target is `MixperTests`.
- Bundle ids: app `com.kasperluna.mixper`, tests `com.kasperluna.mixper.tests`.
- Clean break: no migration code, no compatibility aliases for `FitnessPlaylist*` identifiers.
- Runtime identity values are exact: App Support folder `Mixper`, defaults key `Mixper.updatesFrozen`, UTType `com.kasperluna.mixper.library-track-ids`, export extension `mixperlibrary` (`.mixperlibrary`), diagnostics file `mixper-Diagnostics.log`.
- Brand colors are exact: coral `#FE5139`, navy `#051035`, alarm `#E11D48`; caution stays amber `(1.0, 0.62, 0.04)`.
- Navy is confined to the app icon tile and Live's dark chrome; Light/System appearance and the appearance picker stay system-colored.
- `swift build`, `swift test`, and `xcodebuild test -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS'` must all pass.
- Do not stop the Paseo daemon, edit Paseo/opencode state files, or move the canonical repo directory during this session.

## Review Focus

- Built app launched from Finder shows lowercase `mixper` in the menu bar and the coral/navy icon in Dock/Finder (Info.plist keys + asset catalog settings).
- Wordmark loads in both execution paths: SwiftPM test bundle (`Bundle.module`) and Xcode app bundle (`Bundle.main`).
- Coral wordmark stays legible on both Light and Dark system backgrounds (transparent PNG, no navy plate).
- Live pause/alarm styling is visibly distinct from coral selection accents (alarm `#E11D48` vs accent `#FE5139`).
- `swift build` / `swift test` still work after the asset catalog moves under `Mixper/Resources` (SwiftPM resource declaration + bundle helper).

---

### Task 1: Rename Swift module, targets, folders, and Xcode project

**Files:**
- Move: `FitnessPlaylistApp/` → `Mixper/`, `FitnessPlaylistAppTests/` → `MixperTests/`, `Mixper/App/FitnessPlaylistApp.swift` → `Mixper/App/MixperApp.swift`
- Modify: `project.yml`, `Package.swift`, `.gitignore`, all Swift files/tests containing `FitnessPlaylistApp`
- Delete/replace: `FitnessPlaylistApp.xcodeproj/` → `Mixper.xcodeproj/` (generated)

**Interfaces:**
- Consumes: existing test suite as regression coverage.
- Produces: module `Mixper`, test target `MixperTests`, app bundle `Mixper.app`, scheme `Mixper`, bundle id `com.kasperluna.mixper`; later tasks import `@testable import Mixper`.

- [ ] **Step 1: Move files and preserve the pinned Xcode resolution**

```bash
cp FitnessPlaylistApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved /tmp/mixper-Package.resolved
git mv FitnessPlaylistApp Mixper
git mv FitnessPlaylistAppTests MixperTests
git mv Mixper/App/FitnessPlaylistApp.swift Mixper/App/MixperApp.swift
git rm -r FitnessPlaylistApp.xcodeproj
```

- [ ] **Step 2: Update `project.yml` to the new identity**

Rewrite `project.yml` so `name: Mixper`, targets `Mixper` (sources `Mixper`) and `MixperTests` (sources `MixperTests`, dependency target `Mixper`), scheme `Mixper`. Exact settings:
- App target: `PRODUCT_BUNDLE_IDENTIFIER: com.kasperluna.mixper`, `PRODUCT_NAME: Mixper`, `INFOPLIST_KEY_CFBundleDisplayName: mixper`, `INFOPLIST_KEY_CFBundleName: mixper`; keep existing version/signing/category settings.
- Test target: `PRODUCT_BUNDLE_IDENTIFIER: com.kasperluna.mixper.tests`, `TEST_HOST: $(BUILT_PRODUCTS_DIR)/Mixper.app/Contents/MacOS/Mixper`, `BUNDLE_LOADER: $(TEST_HOST)`.
- Scheme: `Mixper` builds `Mixper` and tests `MixperTests`; test target list `MixperTests`.

- [ ] **Step 3: Update `Package.swift` and `.gitignore`**

`Package.swift`: package name `Mixper`, executable product `Mixper`, executable target `Mixper` (path `Mixper`, same dependencies and model resources), test target `MixperTests` (path `MixperTests`, dependency `Mixper`). `.gitignore`: replace the xcodeproj xcuserdata line with `Mixper.xcodeproj/project.xcworkspace/xcuserdata/`.

- [ ] **Step 4: Bulk-replace the old module/app name in Swift sources and tests**

```bash
rg -l 'FitnessPlaylistApp' Mixper MixperTests | xargs perl -pi -e 's/FitnessPlaylistApp/Mixper/g'
```

This updates `@testable import Mixper`, `struct MixperApp: App`, updater test fixture names (`Mixper.app`, `Mixper-1.0.0.app`, `Mixper-2.0.0-failed.app`), and any remaining module references. Do not touch runtime strings named `FitnessPlaylist` yet (Task 2).

- [ ] **Step 5: Regenerate the Xcode project and restore the pinned resolution**

```bash
xcodegen generate
mkdir -p Mixper.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp /tmp/mixper-Package.resolved Mixper.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
```

Expected: `Mixper.xcodeproj`, `Mixper.xcodeproj/xcshareddata/xcschemes/Mixper.xcscheme`, and the workspace file exist; no `FitnessPlaylistApp*` paths remain.

- [ ] **Step 6: Verify both toolchains**

Run:
```bash
swift build
swift test
xcodebuild test -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS' -quiet
```
Expected: all three exit 0 with the full suite green.

- [ ] **Step 7: Commit**

```bash
git add -A
git commit -m "refactor: rename project and targets to mixper"
```

---

### Task 2: Runtime identity constants and brand palette (TDD)

**Files:**
- Create: `Mixper/App/BrandPalette.swift`, `MixperTests/BrandIdentityTests.swift`, `MixperTests/BrandPaletteTests.swift`
- Modify: `Mixper/Features/Library/LibraryView.swift`, `Mixper/Core/Backup/ExportBundle.swift`, `Mixper/Core/Updates/AppUpdater.swift`, `Mixper/App/AppShell.swift`, `Mixper/Core/Diagnostics/DiagnosticsExport.swift`, `Mixper/Core/Ingest/SourceFolderCoordinator.swift`, `Mixper/Core/Analysis/AnalysisQueue.swift`, `Mixper/Features/Live/LiveTransport.swift`, `Mixper/Features/Live/LiveView.swift`, test temp-dir/extension strings under `MixperTests/`

**Interfaces:**
- Produces: `enum BrandPalette` with `accent`, `navy`, `alarm`, `liveBackground`, `liveChrome`, `liveSidebar`, `livePanel` (`Color` statics); runtime identity values asserted by `BrandIdentityTests`.

- [ ] **Step 1: Write the failing identity and palette tests**

`MixperTests/BrandIdentityTests.swift`:
```swift
import XCTest
import UniformTypeIdentifiers
@testable import Mixper

final class BrandIdentityTests: XCTestCase {
    func testDragPayloadTypeIdentifier() {
        XCTAssertEqual(UTType.libraryTrackIDs.identifier, "com.kasperluna.mixper.library-track-ids")
    }

    func testExportBundleExtension() {
        XCTAssertEqual(ExportBundle.bundleExtension, "mixperlibrary")
    }

    func testUpdatesFreezeDefaultsKey() {
        XCTAssertEqual(AppUpdater.freezeDefaultsKey, "Mixper.updatesFrozen")
    }

    func testDefaultLibraryRootUsesMixperFolder() {
        XCTAssertEqual(AppShell.defaultLibraryRoot().lastPathComponent, "Mixper")
    }
}
```

`MixperTests/BrandPaletteTests.swift`:
```swift
import XCTest
import SwiftUI
import AppKit
@testable import Mixper

final class BrandPaletteTests: XCTestCase {
    func testBrandColorsMatchSpec() {
        assertColor(BrandPalette.accent, red: 254, green: 81, blue: 57)
        assertColor(BrandPalette.navy, red: 5, green: 16, blue: 53)
        assertColor(BrandPalette.alarm, red: 225, green: 29, blue: 72)
    }

    func testLiveBackgroundIsBrandNavy() {
        assertColor(BrandPalette.liveBackground, red: 5, green: 16, blue: 53)
    }

    func testAlarmDiffersFromAccent() {
        let alarm = NSColor(BrandPalette.alarm).usingColorSpace(.sRGB)!
        let accent = NSColor(BrandPalette.accent).usingColorSpace(.sRGB)!
        XCTAssertGreaterThan(abs(alarm.blueComponent - accent.blueComponent), 0.05)
    }

    private func assertColor(
        _ color: Color,
        red: Int,
        green: Int,
        blue: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let ns = NSColor(color).usingColorSpace(.sRGB)!
        XCTAssertEqual(ns.redComponent * 255, Double(red), accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(ns.greenComponent * 255, Double(green), accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(ns.blueComponent * 255, Double(blue), accuracy: 0.5, file: file, line: line)
    }
}
```

- [ ] **Step 2: Run the new tests to verify they fail**

Run: `swift test --filter 'BrandIdentityTests|BrandPaletteTests'`
Expected: compile/test FAIL — `BrandPalette` undefined and old identity values returned.

- [ ] **Step 3: Add `BrandPalette` and implement the identity values**

Create `Mixper/App/BrandPalette.swift`:
```swift
import SwiftUI

enum BrandPalette {
    static let accent = Color(red: 254.0 / 255.0, green: 81.0 / 255.0, blue: 57.0 / 255.0)
    static let navy = Color(red: 5.0 / 255.0, green: 16.0 / 255.0, blue: 53.0 / 255.0)
    static let alarm = Color(red: 225.0 / 255.0, green: 29.0 / 255.0, blue: 72.0 / 255.0)
    static let liveBackground = navy
    static let liveChrome = Color(red: 7.0 / 255.0, green: 20.0 / 255.0, blue: 58.0 / 255.0)
    static let liveSidebar = Color(red: 9.0 / 255.0, green: 24.0 / 255.0, blue: 67.0 / 255.0)
    static let livePanel = Color(red: 11.0 / 255.0, green: 29.0 / 255.0, blue: 78.0 / 255.0)
}
```

Update `LivePalette` in `LiveView.swift` to use `BrandPalette.liveBackground`, `BrandPalette.liveChrome`, `BrandPalette.liveSidebar`, `BrandPalette.livePanel`, `BrandPalette.accent`, and `BrandPalette.alarm`; keep text/muted/caution/divider as they are.

Apply exact replacements:
- `LibraryView.swift`: `exportedAs: "com.kasperluna.mixper.library-track-ids"`
- `ExportBundle.swift`: `static let bundleExtension = "mixperlibrary"`
- `AppUpdater.swift`: `static let freezeDefaultsKey = "Mixper.updatesFrozen"`
- `AppShell.swift`: `"Could not start mixper: \(error)"`, `panel.nameFieldStringValue = "mixper-Diagnostics.log"`, App Support component `"Mixper"`
- `DiagnosticsExport.swift`: `"mixper-Diagnostics-\(UUID().uuidString).log"`
- `SourceFolderCoordinator.swift`: labels `"Mixper.SourceFolderCoordinator.scan"` and `"Mixper.SourceFolderCoordinator.timer"`
- `AnalysisQueue.swift`: `queue.name = "Mixper.AnalysisQueue"`
- `LiveTransport.swift`: `reason: "mixper Live session"`
- Tests: replace remaining `FitnessPlaylist` temp-dir prefixes with `Mixper` and `"fitnesslibrary"` with `"mixperlibrary"`:
  ```bash
  rg -l 'FitnessPlaylist|fitnesslibrary' MixperTests | xargs perl -pi -e 's/FitnessPlaylist/Mixper/g; s/fitnesslibrary/mixperlibrary/g'
  ```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter 'BrandIdentityTests|BrandPaletteTests'`
Expected: PASS.

- [ ] **Step 5: Run the full suite and commit**

```bash
swift test
git add -A
git commit -m "feat: adopt mixper runtime identity and brand palette"
```

---

### Task 3: Brand assets (icon, lockup, accent) and Start page wordmark

**Files:**
- Create: `Mixper/Resources/Assets.xcassets/` (`Contents.json`, `AppIcon.appiconset/`, `AccentColor.colorset/`, `BrandLockup.imageset/`), `Mixper/App/BrandAssets.swift`, `MixperTests/BrandAssetsTests.swift`
- Modify: `project.yml`, `Package.swift`, `Mixper/Features/Start/StartPageView.swift`

**Interfaces:**
- Produces: `enum BrandAssets { static var bundle: Bundle; static func image(_ name: String) -> Image }`; asset names `AppIcon`, `AccentColor`, `BrandLockup`.
- Consumes: `BrandPalette` from Task 2.

Source logo: `/Users/kasperluna/Library/Mobile Documents/com~apple~CloudDocs/Downloads - iCloud/Mixper Coral Play Logo.png` (1254×1254; navy `#051035`, coral `#FE5139`). Measured coral bounds: mark `476x451+393+245`; wordmark including the i-dot `863x250+201+733`.

- [ ] **Step 1: Write the failing asset test**

`MixperTests/BrandAssetsTests.swift`:
```swift
import XCTest
import SwiftUI
import AppKit
@testable import Mixper

final class BrandAssetsTests: XCTestCase {
    func testCompiledAssetCatalogIsInBrandBundle() {
        XCTAssertNotNil(BrandAssets.bundle.url(forResource: "Assets", withExtension: "car"))
    }

    func testAccentColorAssetIsBrandCoral() {
        let color = NSColor(named: "AccentColor", bundle: BrandAssets.bundle)?.usingColorSpace(.sRGB)
        XCTAssertNotNil(color)
        XCTAssertEqual(color!.redComponent * 255, 254, accuracy: 1)
        XCTAssertEqual(color!.greenComponent * 255, 81, accuracy: 1)
        XCTAssertEqual(color!.blueComponent * 255, 57, accuracy: 1)
    }
}
```

- [ ] **Step 2: Run it to verify it fails**

Run: `swift test --filter BrandAssetsTests`
Expected: FAIL — `BrandAssets` undefined / no asset catalog.

- [ ] **Step 3: Generate the brand assets from the PNG**

Extract transparent coral shapes:
```bash
SRC="/Users/kasperluna/Library/Mobile Documents/com~apple~CloudDocs/Downloads - iCloud/Mixper Coral Play Logo.png"
mkdir -p Mixper/Resources/Assets.xcassets/AppIcon.appiconset \
  Mixper/Resources/Assets.xcassets/AccentColor.colorset \
  Mixper/Resources/Assets.xcassets/BrandLockup.imageset
magick "$SRC" -crop 476x451+393+245 +repage -fuzz 20% -transparent '#051035' /tmp/mixper-mark.png
magick "$SRC" -crop 863x250+201+733 +repage -fuzz 20% -transparent '#051035' /tmp/mixper-wordmark.png
magick /tmp/mixper-mark.png -resize x250 /tmp/mixper-mark-250.png
magick -background none /tmp/mixper-mark-250.png \( -size 36x250 xc:none \) /tmp/mixper-wordmark.png +append /tmp/mixper-lockup.png
```

Write the lockup imageset: `/tmp/mixper-lockup.png` (~1163×250) → `brand-lockup@2x.png`; `magick /tmp/mixper-lockup.png -resize 50%` → `brand-lockup.png`; `Contents.json` maps `brand-lockup.png` at `1x` and `brand-lockup@2x.png` at `2x` (universal, preserve vector representation not needed). Also write `BrandWordmark.imageset` from `/tmp/mixper-wordmark.png` at `1x`/`2x` the same way.

Generate the icon from the mark on a navy rounded tile:
```bash
magick -size 2048x2048 xc:none -fill '#051035' -draw 'roundrectangle 200,200 1847,1847 370,370' /tmp/mixper-tile.png
magick "$SRC" -crop 476x451+393+245 +repage -fuzz 20% -transparent '#051035' -resize 860x /tmp/mixper-icon-mark.png
magick /tmp/mixper-tile.png /tmp/mixper-icon-mark.png -gravity center -composite /tmp/mixper-icon-2048.png
for spec in 16:icon_16x16.png 32:icon_16x16@2x.png 32:icon_32x32.png 64:icon_32x32@2x.png \
  128:icon_128x128.png 256:icon_128x128@2x.png 256:icon_256x256.png 512:icon_256x256@2x.png \
  512:icon_512x512.png 1024:icon_512x512@2x.png; do
  px="${spec%%:*}"; name="${spec#*:}"
  magick /tmp/mixper-icon-2048.png -resize "${px}x${px}" "PNG32:Mixper/Resources/Assets.xcassets/AppIcon.appiconset/$name"
done
```

Write `Contents.json` files:
- Catalog root: `{"info":{"author":"xcode","version":1}}`.
- `AccentColor.colorset`: one universal color with sRGB components `red: "0.9960784314"`, `green: "0.3176470588"`, `blue: "0.2235294118"`, `alpha: "1.000"`.
- `AppIcon.appiconset`: standard macOS 10-slot list matching the ten filenames above with `idiom: "mac"`, `scale` `1x`/`2x`, and sizes 16/32/128/256/512.
- `BrandLockup.imageset`: universal `1x` (`brand-lockup.png`) and `2x` (`brand-lockup@2x.png`), scale `1x`/`2x`.

- [ ] **Step 4: Add the bundle helper and wire the app**

Create `Mixper/App/BrandAssets.swift`:
```swift
import SwiftUI

enum BrandAssets {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        return .module
        #else
        return .main
        #endif
    }

    static func image(_ name: String) -> Image {
        Image(name, bundle: bundle)
    }
}
```

`Package.swift`: add `.process("Resources/Assets.xcassets")` to the `Mixper` target `resources` alongside the existing `.copy` model entries.

`project.yml` app target settings additions:
```yaml
ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME: AccentColor
```

`StartPageView.swift`: in the header `HStack`, add at the leading edge before the segmented `Picker`:
```swift
BrandAssets.image("BrandLockup")
    .resizable()
    .scaledToFit()
    .frame(height: 22)
    .accessibilityLabel("mixper")
```
Keep the existing `Spacer()` and appearance controls; no other layout changes.

- [ ] **Step 5: Run tests and regenerate the Xcode project**

```bash
xcodegen generate
swift test
xcodebuild test -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS' -quiet
```
Expected: both suites green, including the two new asset tests.

- [ ] **Step 6: Verify the built app identity and icon**

Build and inspect (paths under DerivedData or a temporary `-derivedDataPath /tmp/mixper-dd`):
```bash
xcodebuild build -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS' -derivedDataPath /tmp/mixper-dd -quiet
APP=$(find /tmp/mixper-dd/Build/Products -maxdepth 2 -name 'Mixper.app' -type d | head -1)
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' -c 'Print :CFBundleDisplayName' -c 'Print :CFBundleName' -c 'Print :CFBundleIconName' "$APP/Contents/Info.plist"
ls "$APP/Contents/Resources/AppIcon.icns" "$APP/Contents/Resources/Assets.car"
```
Expected: `com.kasperluna.mixper`, `mixper`, `mixper`, icon name present (`AppIcon`), both resource files exist. Launch the app briefly and toggle Light/Dark for a manual visual check of the Start page lockup, coral accent, and Live palette.

- [ ] **Step 7: Commit**

```bash
git add -A
git commit -m "feat: add mixper icon, wordmark, and coral brand palette"
```

---

### Task 4: Update docs and rename dated fitness-playlist files

**Files:**
- Modify: `README.md`, `CONTEXT.md`, `RESEARCH-BRIEF.md`, `docs/SYNTHESIS.md`, `docs/acceptance-checklist.md`, all `docs/superpowers/{specs,plans}/*.md` references
- Rename: `docs/superpowers/specs/2026-12-13-fitness-playlist-design.md` → `2026-12-13-mixper-design.md`; `docs/superpowers/plans/2026-12-13-fitness-playlist-v1.md` → `2026-12-13-mixper-v1.md`

- [ ] **Step 1: Rename the dated files**

```bash
git mv docs/superpowers/specs/2026-12-13-fitness-playlist-design.md docs/superpowers/specs/2026-12-13-mixper-design.md
git mv docs/superpowers/plans/2026-12-13-fitness-playlist-v1.md docs/superpowers/plans/2026-12-13-mixper-v1.md
```

- [ ] **Step 2: Bulk-replace old names in documentation (longest token first)**

```bash
rg -l 'FitnessPlaylistApp|FitnessPlaylist|Fitness Playlist|fitness-playlist' --glob '*.md' | xargs perl -pi -e '
  s/FitnessPlaylistAppTests/MixperTests/g;
  s/FitnessPlaylistApp/Mixper/g;
  s/Fitness Playlist App/mixper/g;
  s/Fitness Playlist/mixper/g;
  s/FitnessPlaylist/Mixper/g;
  s/fitness-playlist/mixper/g;
  s/fitnesslibrary/mixperlibrary/g;
'
```

Also rename section titles as needed in `README.md` (`# mixper`), `CONTEXT.md` (`# mixper`), `RESEARCH-BRIEF.md` and `docs/SYNTHESIS.md` titles, and update the README bundle id to `com.kasperluna.mixper` and app artifact names to `Mixper.app` / `Mixper-<version>.zip`. Keep domain prose (`fitness classes`, `fitness instructor`) and `docs/research/*` content intact.

- [ ] **Step 3: Verify no old product identifiers remain**

```bash
rg -ni 'fitnessplaylist|fitness playlist|fitnesslibrary|fitness-playlist' --hidden -g '!.git'
```
Expected: no matches. `rg -ni 'fitness'` may still match domain prose in README/CONTEXT/research docs, which is intentional.

- [ ] **Step 4: Commit**

```bash
git add -A
git commit -m "docs: rebrand project references to mixper"
```

---

### Task 5: Rename GitHub remote and Paseo project/workspace

**Files:** none in repo (external services + git remote config).

**Interfaces:**
- Consumes: all prior tasks green; repo on branch `rebrand-project-to-mixper`.
- Produces: GitHub repo `KasperLuna/mixper`; origin URL updated; Paseo project renamed to `mixper`; current workspace title `mixper`.

- [ ] **Step 1: Rename the GitHub repository and update origin**

```bash
gh repo rename mixper --repo KasperLuna/fitness-playlist-app --yes
git remote set-url origin https://github.com/KasperLuna/mixper
git remote -v
gh repo view KasperLuna/mixper --json name,url
```
Expected: remote points at `https://github.com/KasperLuna/mixper`, and `gh` reports `name: "mixper"`.

- [ ] **Step 2: Rename Paseo project and workspace title via supported interfaces**

```bash
paseo project rename prj_5f28f017cb97f0bb mixper
paseo project ls | grep -i mixper
```
Then call `paseo_update_workspace` with `title: "mixper"` for the current workspace, and verify with `paseo_list_workspaces` (or `paseo inspect`).

Do not stop the daemon, edit `~/.paseo/projects/*.json` or `~/.paseo/paseo.db`, or move the canonical repo directory.

- [ ] **Step 3: Confirm no repo changes and report deferred step**

`git status --short` should be clean. Report to the user that renaming `~/Documents/GitLab/fitness-playlist-app` → `~/Documents/GitLab/mixper` (so Paseo's root path and opencode's directory-derived project name show `mixper`) is deferred until after this session ends, because the live worktree's `.git` file points at the canonical repo and the move would break it mid-session.

---

## Deferred (do not run during this session)

After the session ends (no active worktree agent): rename `~/Documents/GitLab/fitness-playlist-app` → `~/Documents/GitLab/mixper`, run `git worktree repair` from the renamed repo for the Paseo worktrees, and let Paseo/opencode re-register the project path. The supported `paseo project rename` already sets the user-visible name to `mixper` regardless of path.
