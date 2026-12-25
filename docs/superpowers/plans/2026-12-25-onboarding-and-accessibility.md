# Onboarding & Accessibility Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make mixper understandable without prior knowledge: clear first-run paths, honest drag/drop affordances, visible annotation creation, a clear Go Live/preflight path, plain-language terminology, explicit Live hold controls and exit safety, one primary CTA per surface, and searchable in-app Help including first-launch guidance.

**Architecture:** Keep changes inside the existing SwiftUI/AppKit composition: shared semantic color tokens, pure value models for checklist/Help/exit policy/Inspector drafts/annotation actions, and small view-model/storage seams. `AppShell` owns onboarding/help state and wires Start Page, Live, and import actions. No new persistence layer: onboarding flags are three `UserDefaults` keys; Help is static content.

**Tech Stack:** Swift 5.9 / SwiftUI / AppKit / Combine, macOS 14+, XCTest, GRDB.

**Spec:** `docs/research/08-onboardability-assessment.md` (P0/P1 findings 1–13, P2 findings 14–15, and the recommended onboarding direction).

## Scope

- **In scope:** P0/P1 findings 1–13, P2 findings 14–15, and the plan defects called out in review: annotation creation/panel/workflow labels, Go Live/preflight states, remaining terminology, Add Tracks role choice, Live hold affordances, CTA hierarchy, Source Folder clarity, empty-Library Download prerequisite path, Help First Launch guidance, and the `HelpSelection` declaration.
- **Out of scope:** `docs/superpowers/plans/2026-12-25-in-app-download-tools.md` owns `DownloadSheet`, `DownloadService`, `DownloadQueue`, `ToolInstaller`, `ToolManifest`, `DownloadToolsModel`, `Mixper/Core/Downloads/*`, and README Downloads/release documentation. Do not edit those files. The Download sheet's primary action remains the download plan's `Start Download`; this plan only handles the Track Library's destination prerequisite and documents the boundary.
- **Out of scope (explicit):** the release-page/README quickstart link is owned by the download plan's README/release-docs work. This plan does not edit `README.md`; Task 13 verifies the link/claim remains and records a residual if it is missing.
- **Manual-only correctness:** visual hierarchy, contrast, drag gestures, Live hold behavior, and first-run screenshots are verified in `docs/acceptance-checklist.md`; automated tests cover pure/state logic only.

## Global Constraints

- **No product code duplication with the download plan.** Do not create or edit `DownloadSheet`, `DownloadService`, `DownloadQueue`, `ToolInstaller`, `ToolManifest`, `DownloadToolsModel`, `Mixper/Core/Downloads/*`, or README Downloads copy. `AnalysisQueuePopover` is shared: touch only analysis copy/colors, not its `downloadsSection`. `LibraryView` is shared: our Tasks 3/8/12 may add the empty-state/toolbar `requestDownloadAudio()` helper and its prerequisite alert, but must preserve the download plan's `DownloadSheet(viewModel:autoUpdate:)` call, `autoUpdateTools` state, and `AnalysisQueuePopover` callback wiring. If the download plan lands first, consume its bindings unchanged.
- **Download Audio availability assumption is explicit.** Current `DownloadSheet` requires a destination Source Folder (`startDownload(urlsText:folderID:)`). Our empty-state/toolbar `Download Audio…` path calls `viewModel.requestDownloadAudio()`: when `sourceFolders.isEmpty`, show the prerequisite alert (`Add a Source Folder to download`); otherwise open the existing `showingDownloadSheet`. Do not edit `DownloadSheet`; if the download plan later removes the folder requirement, update only this helper (not download-owned files) and record the change in the manual checklist.
- **Model names stay put.** Copy-only terminology changes do not rename Swift types/identifiers or persisted schema fields. Keep `JoinMode.hardCut`, `PlaylistEditKind.level`, `PlaylistEntryRole`, `isTombstone`, and `StorageModeChoice` unchanged.
- **Keep valid drags.** Library/Track drag remains valid for assigning Library Folders in the Library sidebar. Do not remove `LibraryTrackDragPayload`, the AppKit drag surface, or Library folder drop targets; only remove Playlist/catalog/workspace drop destinations that cannot be reached because the Library is not visible.
- **Do not make playback depend on Help.** Help can open during Live; it must not pause, unlock, or alter playback. Cancel on the exit confirmation must not pause/resume either.
- **Status is never color-only.** Keep icons and text labels with semantic colors. Preserve brand/artwork colors; replace only status semantics.
- **Use fixed vocabulary.** Visible copy uses `CONTEXT.md` terms unless a ruling below gives friendly wording. UI copy may bridge (e.g. `Volume (Level)`, `Cuts & Volume (Edits)`, `No transition (instant)`). Do not introduce “song”, “block”, “trim”, or “tombstone” into normal UI copy.
- **Copy below is exact** where shown in backticks. Shared UI copy strings live in existing view-model enums/extensions where tests can assert them without SwiftUI rendering.
- **Xcode project:** every task that adds Swift files (including test files) must run `xcodegen generate` and include `Mixper.xcodeproj/project.pbxproj` in its commit.
- **One primary per surface:** use `.buttonStyle(.borderedProminent)` for the single primary action defined in D13; do not add custom brand-accent filled buttons (white on `#FE5139` fails contrast).

## Decisions

| # | Decision |
|---|----------|
| D1 | **Drag/drop:** remove Library-to-Playlist/catalog/workspace drop UI. Keep row reorder, Join drops, empty-section role moves, and Library-to-Library Folder drag. |
| D2 | **Onboarding keys:** `onboarding.checklistDismissed`, `onboarding.hasEnteredLive`, `onboarding.hasSeenLiveHint`. |
| D3 | **Checklist:** visible when not dismissed and not all four steps complete; dismissal/all-complete persists through the existing flags/derived state. Actions are Import Audio Files, New Playlist, Open Playlist, and Open Playlist. |
| D4 | **Tokens:** adaptive light/dark warning/error/success/info pairs; Live current row uses solid `#3F2541`, white/secondary text, and a `#FE5139` stripe. |
| D5 | **Help:** searchable in-app Help sheet opened from the Help menu (`⌘?`); covers guides, verified shortcuts, and a glossary. `HelpSelection` is `enum HelpSelection: Hashable { case topic(String), shortcuts, glossary }`. |
| D6 | **Live exit:** confirmation when an entry exists and banner is `.none`, `.paused`, `.interruption`, or `.restoredHold`; no confirmation for `.readyPaused` or `.complete`. Back exits with `.closeWorkspace`; unlock/explicit edit exits use `.returnToEdit`. |
| D7 | **Terminology:** `In cut` → `Inside a Hard Cut`; `Source Time` → `original track time`; `Curation` → `Organization & Notes`; visible Tombstone → `unavailable Playlist entry`; jobs → tracks/analysis; occurrence → previous placement; `Level` → `Volume (Level)`; Join `Hard cut` → `No transition (instant)`; `Edits` panel section → `Cuts & Volume (Edits)`. Keep model names. |
| D8 | **Download boundary:** no overlap with the parallel download plan; `DownloadSheet` primary remains `Start Download`. Empty-Library Download Audio is routed through the local Source Folder prerequisite helper, not through an edited sheet. |
| D9 | **Manual proof:** update `docs/acceptance-checklist.md` and list what was actually run manually in the final report. |
| D10 | **Annotation creation:** persistent waveform caption; inline empty-list actions `Add Cue` (at playhead), `Add Volume` (whole track, or selected range if a range exists), `Add Segment` and `Add Cut` (use selected range, else show inline `Drag across the waveform to select a range first.`); Cues-first selection popover with one-line descriptions; presentation labels/examples visible. |
| D11 | **Go Live/preflight:** `Go Live` is the workspace primary action with `Edit Mode` as a state indicator, not a mode tab. Empty playlist → separate `Add Tracks to Go Live` state with `Add Tracks` action, never the unavailable-tracks dialog. All-unavailable and partial-unavailable have distinct copy and button hierarchy. |
| D12 | **Roles:** Add Tracks picker chooses Walk-in / Main / Walk-out (default Main) with visible class-time explanation; context menu uses direct `Move to Walk-in` / `Move to Main` / `Move to Walk-out` items. |
| D13 | **CTA hierarchy (one prominent primary per surface):** Track Library empty = `Add a Folder of Music…` (secondary `Import Audio Files…`, `Download Audio…`); Track Library toolbar = `Add Music…` menu (Search, Analysis chip, Tempo Filter secondary); Playlists = `New Playlist` (cards have visible `Open` + `⋯`); Workspace Edit = contextual primary: empty playlist → `Add Tracks`, non-empty → `Go Live` (the other is `.bordered`); Track Inspector = `Save Changes` when dirty (`Done` secondary); Source Folders popover = `Add Folder…`; Download sheet = `Start Download` (download-plan owned, untouched); Start Page header = navigation + secondary `Help`, no Appearance duplicate; Live = existing play glyph primary, hold markers added. |
| D14 | **Source Folder copy/reference:** choose folder first, then choose `Copy files into Mixper (recommended)` or `Use files where they are` with visible consequences; removal copy is plain language; scan outcomes remain Task 2. |
| D15 | **Live hold affordance:** persistent `HOLD` micro-label on Restart/Next/Duck and `Hold to jump` on jumpable rows, plus the once-only first-Live hint; exit confirmation preserved from the existing plan. |
| D16 | **Inspector save model:** one explicit `Save Changes` footer action with `Unsaved changes` / `All changes saved` state; metadata, comment, play count, and BPM drafts commit together; no per-section Save/Apply buttons. |

## Copy Contract

| Before | After |
|--------|-------|
| `Move to Role` | Direct items `Move to Walk-in`, `Move to Main`, `Move to Walk-out` |
| `Curation` | `Organization & Notes` |
| `Tombstone(s)` in visible copy | `unavailable Playlist entry/entries` |
| `In cut` | `Inside a Hard Cut` |
| `Source Time` / `(source time)` | `original track time` / `(original track time)` |
| `occurrence` | `previous placement` |
| `jobs` in analysis copy | `tracks` or `analysis` |
| Join `Hard cut` | `No transition (instant)` (picker), `Transition: No transition` (chip) |
| `Level` (Edit) | `Volume (Level)` with description `Changes loudness over a range or the whole track.` |
| `Edits` section | `Cuts & Volume (Edits)` |
| `Brief` | label `Brief — note shown during class` |
| `Subtext` | label `Subtext — e.g. Track 3 · 4 sets` |
| `Auto Normalize` | keep label; visible caption `Even out volume: matches every Track to about −16 LUFS. Adjust with Volume (Level) if needed.` |
| `Octave ambiguous` | `BPM may be double or half` |
| `Detected` / `Tag` | `Measured by Mixper` / `From file tag` |
| `Manual lock` | `Manual BPM (locked)` |

## Review Focus

- Empty Track Library shows `Add a Folder of Music…` (primary), `Import Audio Files…`, and `Download Audio…`; with no Source Folder, Download shows the prerequisite alert and never a disabled dead control; with one, it opens the existing Download sheet without editing download-owned files.
- Add Tracks picker switches role and previews class-time impact; an empty Library offers Import from the picker; no Playlist/catalog/workspace UI advertises Library→Playlist drag, while Library→Library Folder drag still works.
- Empty playlist + Go Live opens `Add Tracks to Go Live` with an `Add Tracks` button and never the unavailable-tracks dialog; partial preflight makes Back clearly primary and Continue explicitly secondary; all-unavailable is distinct.
- Waveform shows a persistent drag caption; empty Cues/Segments/Cuts&Volume lists have inline Add actions whose range behavior matches D10; Cues is first and each first-level option has its one-line description; Subtext/Brief labels stay visible when filled.
- Source Folders chooses a folder first, labels Copy/Reference by outcome, and uses plain removal copy; scan success/empty/failure summaries still render.
- Help contains Gatekeeper Open Anyway and plain-language Download Audio first-use guidance (no Homebrew/terminal instructions), and `HelpSelection` compiles/works with search fallback.
- Live has visible hold markers on Restart/Next/Duck and jumpable rows, the first-Live hint, exit confirmation, and high-contrast current row.
- One `.borderedProminent` primary per surface as listed in D13; Start Page header has no Appearance caption/menu; BPM filter is in a secondary Tempo Filter popover; playlist cards show `Open` and `⋯`.

---

## Task 1: Add adaptive semantic status colors and apply them

**Files:**
- Create: `Mixper/DesignSystem/MixperColors.swift`
- Create: `MixperTests/MixperColorsTests.swift`
- Modify status-colored surfaces only:
  - `Mixper/App/AppShell.swift` (launch banners and root error)
  - `Mixper/Features/Library/LibraryView.swift` (error/info/import banners, low-confidence/BPM match statuses)
  - `Mixper/Features/Library/AnalysisQueuePopover.swift` (analysis counts/icons and analysis empty copy; not `downloadsSection`)
  - `Mixper/Features/Library/SourceFoldersPopover.swift` (warning/error text)
  - `Mixper/Features/Library/TrackInspectorView.swift` (error banner, shared hint, confidence warning, shortfall/peak-limited warning)
  - `Mixper/Features/Playlists/PlaylistCatalogView.swift` (error/info banners)
  - `Mixper/Features/Playlists/PlaylistCardView.swift` (unavailable caution, if status-colored)
  - `Mixper/Features/Playlist/PlaylistWorkspaceView.swift` (error/info/preflight/tombstone banners)
  - `Mixper/Features/Playlist/PlaylistTracklistView.swift` (unavailable caution/labels)
  - `Mixper/Features/Shared/ReAddCopyPromptView.swift` (warning/error surfaces, if any)

**Interfaces (Consumes: AppKit/SwiftUI; Produces: shared semantic colors):**

```swift
struct AdaptiveColor: Equatable {
    let light: UInt32
    let dark: UInt32
    var color: Color { get }              // dynamic NSColor provider
    func hex(for scheme: ColorScheme) -> UInt32
}

struct StatusColors: Equatable {
    let foreground: AdaptiveColor
    let surface: AdaptiveColor
}

enum MixperColors {
    static let warning = StatusColors(
        foreground: AdaptiveColor(light: 0x8A4600, dark: 0xFFB454),
        surface: AdaptiveColor(light: 0xF7F1EC, dark: 0x3B352D)
    )
    static let error = StatusColors(
        foreground: AdaptiveColor(light: 0xB3261E, dark: 0xFF6B7A),
        surface: AdaptiveColor(light: 0xF9EFEF, dark: 0x3B2F30)
    )
    static let success = StatusColors(
        foreground: AdaptiveColor(light: 0x1B6E3C, dark: 0x5CD68D),
        surface: AdaptiveColor(light: 0xEDF4F0, dark: 0x2E3832)
    )
    static let info = StatusColors(
        foreground: AdaptiveColor(light: 0x1E5AA8, dark: 0x6CB6FF),
        surface: AdaptiveColor(light: 0xEDF0F5, dark: 0x2F353B)
    )

    // Live is always dark; these are fixed to the Live sidebar palette.
    static let liveCurrentRowBackground = AdaptiveColor(light: 0x3F2541, dark: 0x3F2541)
    static let liveCurrentRowText = AdaptiveColor(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let liveCurrentRowSecondaryText = AdaptiveColor(light: 0xD5CFD5, dark: 0xD5CFD5)
    static let liveCurrentRowStripe = AdaptiveColor(light: 0xFE5139, dark: 0xFE5139)
}
```

- `AdaptiveColor.color` resolves with `NSAppearance.bestMatch(from: [.darkAqua, .aqua])`; light scheme picks `light`, dark picks `dark`. Do not use asset catalogs for these six pairs.
- Use `token.foreground.color` for icons/labels and `token.surface.color` for banner backgrounds. If a border is needed use `token.foreground.color.opacity(0.35)`; never fade status text with opacity.

**Steps:**
- [ ] **Step 1: Write failing contrast tests.** Add a relative-luminance contrast helper and assert both schemes:
  - warning: at least `6.34` on light / `6.87` on dark
  - error: at least `5.80` / `4.67`
  - success: at least `5.62` / `6.63`
  - info: at least `5.96` / `5.77`
  - Live current row: white on `#3F2541` = `13.53`; `#D5CFD5` = `8.84`; stripe `#FE5139` = `4.16` (non-text ≥ 3).
  Use exact expected values with `accuracy: 0.05` and also `XCTAssertGreaterThanOrEqual` for the 4.5 / 3 thresholds.
- [ ] **Step 2: Run `swift test --filter MixperColorsTests`.** Expect failure because the types do not exist.
- [ ] **Step 3: Implement `MixperColors.swift`** including a private `NSColor` hex initializer. Keep test math independent of `NSColor` by using `hex(for:)`.
- [ ] **Step 4: Replace status colors.** For each site, map:
  - warning/orange/caution semantic states → `MixperColors.warning`
  - failures/destructive errors → `MixperColors.error`
  - completion/success → `MixperColors.success`
  - neutral information/selection hints → `MixperColors.info`
  Preserve brand accent, artwork, Live caution/alarm, and selection fills. Do not edit the download rows in `AnalysisQueuePopover`.
  Add a small local banner helper signature in each banner-heavy view if useful, e.g. `banner(icon:palette:title:lines:)`; avoid a new shared banner abstraction unless two call sites need it.
- [ ] **Step 5: Run tests and inspect `rg -n '\.red|\.green|\.orange|\.blue|Color\.red|Color\.green|Color\.orange|Color\.blue' Mixper/Features Mixper/App`** to confirm remaining occurrences are brand/decorative/download-owned, not status text.
- [ ] **Step 6: Regenerate and commit.** Run `xcodegen generate`, then:
  `git add Mixper/DesignSystem/MixperColors.swift MixperTests/MixperColorsTests.swift Mixper.xcodeproj/project.pbxproj` plus touched views; commit message: `Add adaptive semantic status colors`.

---

## Task 2: Report every import outcome and route scan summaries to the visible banner

**Files:**
- Modify: `Mixper/Core/Ingest/Importer.swift` (`ImportSummary` extension)
- Modify: `Mixper/Features/Library/LibraryViewModel.swift` (`recordImportSummary`)
- Modify: `Mixper/Features/Library/LibraryView.swift` (render any summary)
- Modify: `Mixper/App/AppShell.swift` (scan callback → library summary)
- Create: `MixperTests/ImportFeedbackTests.swift`
- Modify: `MixperTests/AppShellIntegrationTests.swift` (scan callback routing test)

**Interfaces (Consumes: `ImportSummary`; Produces: user-facing outcome lines):**

```swift
extension ImportSummary {
    var hasNewTracks: Bool { get }
    var resultLines: [String] { get }
    var feedbackTitle: String { get }    // "Import finished" / "Import finished with issues"
    var feedbackLines: [String] { get }   // resultLines + "Could not import " + failureLines
}

extension LibraryViewModel {
    func recordImportSummary(_ summary: ImportSummary)
}
```

**Exact copy:**
- Title: `Import finished with issues` when `hasFailures`, otherwise `Import finished`.
- Result lines:
  - `Added {n} Track.` / `Added {n} Tracks.`
  - `Restored {n} deleted Track.` / `Restored {n} deleted Tracks.`
  - `Skipped {n} duplicate file.` / `Skipped {n} duplicate files.`
  - If there are no imported/revived/duplicate results: `No new audio files found.`
- Failure lines: prefix each existing `failureLines` entry with `Could not import `, e.g. `Could not import clip.wav: not a supported audio file.`
- Banner icon/palette: warning for failures; success when `hasNewTracks` and no failures; info when nothing new (empty/duplicates). Do not render a banner only for failures.

**Steps:**
- [ ] **Step 1: Write failing tests** for empty summary, imported+restored+duplicates counts, duplicate-only, and failures combined with successes. Assert `resultLines`, `feedbackTitle`, `feedbackLines`, and that `failureLines` itself stays unchanged for existing callers.
- [ ] **Step 2: Run `swift test --filter ImportFeedbackTests`.** Expect failure.
- [ ] **Step 3: Implement the extension and `LibraryViewModel.recordImportSummary`.** `recordImportSummary` only stores the published summary; `refresh()` already preserves it.
- [ ] **Step 4: Fix scan routing in `AppShell`.** In `coordinator.onImportSummary`, keep setting shell state but also call `library?.recordImportSummary(summary)` before/after refresh. Import File/drop paths already set `LibraryViewModel.lastImportSummary`; leave them.
- [ ] **Step 5: Update `LibraryView.banners`.** Remove `summary.hasFailures` from the condition. Build the title/lines/palette from the extension and use the Task 1 tokens. The Dismiss button calls existing `viewModel.dismissImportSummary()`. `AppShell.dismissImportSummary()` still clears both shell/library copies.
- [ ] **Step 6: Add the scan callback integration test.** Using the existing AppShell harness, invoke `shell.sourceFolderCoordinator?.onImportSummary?(summary)`, yield to the main actor, and assert `shell.library?.lastImportSummary` matches the summary. Do not rely on real filesystem scans.
- [ ] **Step 7: Regenerate, test, commit.** Run `xcodegen generate`, `swift test --filter ImportFeedbackTests`, `swift test --filter AppShellIntegrationTests`; add `Mixper.xcodeproj/project.pbxproj`; commit: `Show every import and scan outcome`.

---

## Task 3: Give the Track Library clear empty, no-results, and Download Audio prerequisite paths

**Files:**
- Modify: `Mixper/Features/Library/LibraryViewModel.swift` (`hasAvailableTracks`, active-filter state, clear, `needsSourceFolderForDownload`)
- Modify: `Mixper/Features/Library/LibraryView.swift` (required `onImportAudio`, empty states, no-results state, download prerequisite alert and `requestDownloadAudio()`)
- Modify: `Mixper/Features/Start/StartPageView.swift` (pass import closure)
- Modify: `Mixper/App/AppShell.swift` (`AppShellView` passes `shell.importAudioFiles(mode: .copyDefault)`)
- Modify: `MixperTests/LibraryViewModelTests.swift`

**Interfaces:**

```swift
extension LibraryViewModel {
    var hasAvailableTracks: Bool { get }       // rows.contains { $0.track.status == .present }
    var hasActiveTrackFilters: Bool { get }    // non-empty trimmed search, bpmFilter != nil, or folderFilter != .all
    var needsSourceFolderForDownload: Bool { get } // sourceFolders.isEmpty
    func clearTrackFilters()                    // searchText = ""; bpmFilter = nil; folderFilter = .all
}

struct LibraryView: View {
    @ObservedObject var viewModel: LibraryViewModel
    let onImportAudio: () -> Void
}
```

**State selection:**
```swift
if viewModel.rows.isEmpty {
    emptyState
} else if viewModel.visibleRows.isEmpty {
    if viewModel.folderFilter == .deleted,
       viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        deletedEmptyState
    } else if viewModel.hasActiveTrackFilters {
        noResultsState
    } else {
        activeEmptyState
    }
} else {
    trackTable
}
```

**Exact copy and actions:**
- `emptyState`:
  - Title: `Start Your Track Library`
  - Body: `Import audio files, add a Source Folder to scan and watch for music, or drop audio files into this window. Mixper analyzes waveform, BPM, and loudness automatically.`
  - Primary button `Add a Folder of Music…` → opens existing `SourceFoldersPopover`, `.buttonStyle(.borderedProminent)`.
  - Secondary `Import Audio Files…` → `onImportAudio()`.
  - Secondary `Download Audio…` → `requestDownloadAudio()`.
- Download prerequisite:
  - `LibraryView` owns `@State private var showingDownloadFolderPrerequisite = false`.
  - `private func requestDownloadAudio()`: if `viewModel.needsSourceFolderForDownload` set `showingDownloadFolderPrerequisite = true`; otherwise set `showingDownloadSheet = true`.
  - Alert title `Add a Source Folder to download`; message `Download Audio saves downloads into a Source Folder. Add a folder first, then download.`; buttons `Add a Folder of Music…` (opens Source Folders popover) and `Cancel`.
  - Do not edit `DownloadSheet`; do not remove or alter the download plan's sheet binding/autoUpdate arguments if present.
- `activeEmptyState`:
  - Title `No Active Tracks`
  - Body `Restore deleted Tracks from the Deleted filter, or import audio files.`
  - When `deletedTrackCount > 0`: primary `Show Deleted Tracks` + secondary `Import Audio Files…`.
  - Otherwise: primary `Import Audio Files…`.
- `deletedEmptyState`:
  - Body `Deleted Tracks stay here with their metadata, Segments, Cues, Cuts & Volume (Edits), and unavailable Playlist entries until restored.`
- `noResultsState`:
  - Query = trimmed search.
  - Title: `No Tracks match “{query}”` when query is non-empty, otherwise `No Tracks in This View`.
  - Body `Try another search or clear the filters.`
  - Button `Clear Search and Filters` → `viewModel.clearTrackFilters()`.

**Steps:**
- [ ] **Step 1: Write tests** that `hasAvailableTracks` is false with only deleted/unavailable rows and true with a present track; `hasActiveTrackFilters` reacts to search, BPM, and folder filter; `clearTrackFilters()` resets all three; `needsSourceFolderForDownload` is true with no Source Folders (and false when a folder is present in an environment that can add one, or use a small pure fixture).
- [ ] **Step 2: Implement the view-model properties/method.**
- [ ] **Step 3: Pass `onImportAudio` through `AppShellView` → `StartPageView` → `LibraryView`.** The closure calls `shell.importAudioFiles(mode: .copyDefault)`. Do not add a second import path inside `LibraryView`.
- [ ] **Step 4: Replace the states and copy above, add `requestDownloadAudio()` and the prerequisite alert.** Keep existing source-folder popover/toolbar paths and existing drop handling for dropping audio files into the Library.
- [ ] **Step 5: Run Library view-model tests and the Start Page build.** Manually verify the three empty-state paths and prerequisite alert (download sheet itself remains download-plan UI). Commit: `Add direct empty-state paths to the Track Library`.

---

## Task 4: Clarify Source Folders: folder choice first, Copy/Reference outcomes, removal copy, scan guidance

**Files:**
- Modify: `Mixper/Features/Library/SourceFoldersPopover.swift`
- Modify: `Mixper/Features/Library/LibraryView.swift` (sidebar header `Folders` → `Library Folders`)
- Modify: `MixperTests/SourceFolderTests.swift` (pure copy assertions; existing scan/removal behavior)
- Consumes: Task 2 scan summary feedback and Task 1 status tokens.

**Interfaces (view-local + pure copy):**

```swift
extension StorageModeChoice {
    var settingTitle: String { get }    // "Copy files into Mixper (recommended)" / "Use files where they are"
    var settingSummary: String { get }  // outcome + consequence copy below
    var rowBadge: String { get }        // "Copied" / "Referenced"
}
```

**Exact copy and behavior:**
- Header: `Source Folders`.
- First control: prominent `Add a Folder of Music…` (`.borderedProminent`, systemImage `folder.badge.plus`), opens `NSOpenPanel` with title `Add a Folder of Music` and prompt `Add Folder`. Choose the folder first; mode is selected below before/holding the add action, defaulting to copy.
- Mode section (below folder choice, visible label `How should Mixper use this folder?`):
  - `Copy files into Mixper (recommended)` — `Keeps its own copy of each audio file. Safe if the original folder moves or is deleted. Uses extra disk space.`
  - `Use files where they are` — `Plays files from this folder without copying. If a file moves or is deleted, its track becomes unavailable. Uses no extra space.`
- Scan guidance caption: `Adding a folder scans it now. Mixper watches it for new music and analyzes imported Tracks automatically.`
- Empty state: `No Source Folders yet. Choose how Mixper should use your folder, then add it.`
- Row: mode badge `Copied` / `Referenced`; scan label `Not scanned yet` or `Scanned {date}`; visible `Rescan` button (arrow.clockwise + text, ≥24×24 hit target, accessibility `Scan Source Folder Now`); visible `Remove…` button (minus.circle + text, ≥24×24, accessibility `Remove Source Folder and its Tracks`). Keep the row mode/scan labels.
- Footer helper: `Removing a Source Folder keeps your audio files. Tracks can be restored from Deleted, and Playlist entries show them as unavailable.`
- Removal confirmation:
  - Title `Remove Source Folder “{name}”?`
  - Message `Tracks from this Source Folder are removed from the Track Library. Audio files are kept and can be restored from Deleted. Playlist entries become unavailable.`
  - Destructive `Remove Folder and Tracks`; cancel `Cancel`.
  - Never show `tombstone(s)`.
- Keep Task 2 scan outcome rendering: successful add/scan/empty/duplicate/failure summaries stay in `LibraryView` banners; do not add a second inline success banner that duplicates them.
- Sidebar heading in `LibraryView`: `Folders` → `Library Folders` (Library Folder remains a separate classification concept).

**Steps:**
- [ ] **Step 1: Add failing copy tests** in `SourceFolderTests` for exact `StorageModeChoice.settingTitle` / `settingSummary` / `rowBadge` and that the removal confirmation copy source contains no `tombstone` (define a `SourceFolderCopy` enum or static strings accessible to tests if needed; keep it in `SourceFoldersPopover.swift` or an existing library copy file).
- [ ] **Step 2: Reorder the popover and implement the copy/layout above.** Put folder choice before mode; keep `isReferenceMode` default false; ensure `Add a Folder of Music…` uses the selected mode.
- [ ] **Step 3: Rewrite removal confirmation and footer copy**, and update row buttons to ≥24×24 labeled actions.
- [ ] **Step 4: Rename the sidebar heading** to `Library Folders`.
- [ ] **Step 5: Run `swift test --filter SourceFolderTests` and build Start Page.** Manually verify folder-first flow, Copy/Reference explanation, and scan summary visibility. Commit: `Clarify Source Folder choices and removal`.

---

## Task 5: Make Add Tracks the playlist insertion path with role choice and remove impossible drag targets

**Files:**
- Modify: `Mixper/Features/Library/LibraryView.swift` (drag tooltip/accessibility: folder-only)
- Modify: `Mixper/Features/Playlists/PlaylistCatalogViewModel.swift` (`hasPlayableMainEntry`; remove `handleDrop`)
- Modify: `Mixper/Features/Playlists/PlaylistCatalogView.swift` (remove drop wiring/help; empty copy; `New Playlist` primary)
- Modify: `Mixper/Features/Playlists/PlaylistCardView.swift` (remove `onDropTracks`/drop state/overlay; add visible `Open` + `⋯` menu)
- Modify: `Mixper/Features/Playlist/PlaylistTracklistView.swift` (remove outer Library drop; section empty copy; Add Tracks import action; Add Tracks prominence; role picker; direct section menu)
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceView.swift` (pass import action)
- Modify: `Mixper/Features/Shared/ReAddCopyPromptView.swift` (previous placement copy)
- Modify: `Mixper/App/AppShell.swift` (`AppShellView` passes import action to workspace)
- Modify: `MixperTests/PlaylistCatalogViewModelTests.swift` (replace `handleDrop` call; add playable-card tests)
- Modify: `MixperTests/PlaylistWorkspaceViewModelTests.swift` (role request/copy tests)

**Interfaces:**

```swift
struct PlaylistCatalogCard: Identifiable, Equatable {
    let playlist: Playlist
    let coverTrackIDs: [UUID]
    let duration: Double
    let entryCount: Int
    let hasUnavailable: Bool
    let trackTitles: [String]
    let hasPlayableMainEntry: Bool // true when any ordered .main entry's Track is .present
    var id: UUID { playlist.id }
}

extension PlaylistEntryRole {
    var classTimeExplanation: String { get }
    // walkIn: "Walk-in plays before class and is not counted in class time."
    // main: "Main plays during class and counts toward class time."
    // walkOut: "Walk-out plays after class and is not counted in class time."
}

struct PlaylistTracklistView: View {
    // add:
    var onImportAudio: (() -> Void)? = nil
}

struct PlaylistWorkspaceView: View {
    // add:
    var onImportAudio: (() -> Void)? = nil
}
```

**Role picker and Add Tracks copy:**
- Tracklist header `Add Tracks` button: keep Label `Add Tracks` + `plus`, minHeight 44; style `.borderedProminent` when `viewModel.snapshot.entries.isEmpty`, `.bordered` otherwise (D13 contextual primary). Accessibility label `Add Tracks`; help `Add Tracks from the Track Library`.
- `AddTracksPickerView` header: `Add Tracks`; `Picker("Playlist section", selection: $role)` segmented with `Walk-in`, `Main`, `Walk-out` (default `.main`); visible caption `role.classTimeExplanation`; accessibility label `Playlist section`; selected explanation updates immediately.
- Add button label `Add to {role.displayName}` (e.g. `Add to Main`), `.borderedProminent`; disabled when selection empty; calls `onAdd(ordered, role)`; `PlaylistTracklistView` calls `viewModel.requestAddTracks(trackIDs, role: role)` then closes the popover.
- Empty Library in picker: `No Tracks in the Track Library.` + prominent `Import Audio Files…` when `onImportAudio` exists. Existing behavior: close popover (`onCancel()`), invoke `onImportAudio` on the next main-actor turn so `NSOpenPanel` runs after the popover closes.
- Search no matches: `No Tracks match “{searchText}”.` + `Clear Search`.
- Keep `requestAddTracks` default role `.main` for existing callers/tests; add tests for explicit `.walkIn` and `.walkOut` requests.
- Context menu on tracklist row: remove `Menu("Move to Role")`; show direct buttons `Move to Walk-in`, `Move to Main`, `Move to Walk-out` (disabled for the current role), then separator + existing Remove/Show in Finder/Locate/Track Info.
- `ReAddCopyPromptView` body: `This Track already appears in other Playlists. Choose a previous placement to copy its subtitle, brief, and Cues, or start blank.`

**Drag/drop rules:**
- Keep `PlaylistEntryDrag`, row `.onDrag`/`.onDrop`, empty-section `EmptySectionEntryDropDelegate`, Join chip `.onDrop`, and Library folder sidebar drops/AppKit Library drag. Do not delete `LibraryTrackDragPayload` or its tests.
- Remove `PlaylistCardView` `.onDrop`/`onDropTracks`/`isDropTargeted` and its drop overlay. Add visible footer controls: `Open` button (`.bordered`) and `Menu` labeled `More` (`ellipsis.circle`, accessibility `Playlist actions`) with Rename…, Duplicate, Auto Normalize toggle, Delete…. Make the card's mosaic/title area a plain button that calls `onOpen`; keep the footer buttons outside that button to avoid nested controls. Keep context menu as a secondary path.
- Remove `PlaylistCatalogViewModel.handleDrop(tracks:playlistID:)` and the payload overload. In `testAddTracksAppendsMainInOrder`, replace `vm.handleDrop(...)` with `vm.addTracks(trackIDs: [trackC.id], to: playlist.id)`; keep Main order/positions assertions.
- Remove `TracklistSectionView.isLibraryDropTargeted`, `isDropTargeted`, and the outer `.onDrop(of: [.plainText])` that calls `viewModel.addTracks(trackIDs, role:)`. Keep only `isEntryDropTargeted` for internal entry drags.
- In `LibraryTrackDragSurfaceView`, change tooltip/accessibility help to `Click and drag to a Library Folder`; update `LibraryTrackDragPayload` doc comment to Library Folder assignment, not Playlist drops.

**Exact copy:**
- Catalog empty state: `Create a Playlist, then open it to add Tracks with Add Tracks.` New Playlist button `.borderedProminent` (primary).
- Section empty state:
  - Main: `No Main entries. Use Add Tracks to add from the Track Library.`
  - Walk-in/Walk-out: `No {section.title} entries. Use Add Tracks, then move an entry here.`
  - Keep the internal entry-drop target active when an entry is dragged; never show `Drop Tracks here` or advertise Library drag.
- Catalog card actions visible as above.

**Steps:**
- [ ] **Step 1: Add failing `hasPlayableMainEntry` tests** in `PlaylistCatalogViewModelTests`: walk-in-only false; main present true; main Track deleted/unavailable false. Use existing import/snapshot helpers.
- [ ] **Step 2: Implement `hasPlayableMainEntry` stored on card creation** in both `PlaylistCatalogViewModel.makeCard` and `PlaylistWorkspaceViewModel.catalogSummary`. Do not infer from `hasUnavailable` or `entryCount` alone.
- [ ] **Step 3: Add failing role tests** in `PlaylistWorkspaceViewModelTests`: `PlaylistEntryRole.classTimeExplanation` exact; `requestAddTracks([id], role: .walkIn)` adds to Walk-in and `.walkOut` adds to Walk-out; default call still adds Main.
- [ ] **Step 4: Remove catalog/workspace Library drop UI and dead model methods.** Replace the test call as above. Verify `rg -n "onDropTracks|handleDrop|isLibraryDropTargeted|Drop Tracks here|drag Tracks from the Track Library" Mixper MixperTests` has no Playlist-side matches.
- [ ] **Step 5: Thread `onImportAudio`** through `AppShellView` → `PlaylistWorkspaceView` → `PlaylistTracklistView` → `AddTracksPickerView`. `AppShellView` supplies `{ shell.importAudioFiles(mode: .copyDefault) }`. Importing already refreshes the workspace in `AppShell.importFiles`; do not add another refresh path.
- [ ] **Step 6: Implement the role picker, direct Move menu, Add Tracks prominence, catalog card footer controls, and copy** exactly as above. Keep `Add Tracks` adding through `requestAddTracks(trackIDs, role:)`.
- [ ] **Step 7: Run catalog/workspace tests and inspect internal drag behavior** (row reorder, empty-section role move, Join chip) in the manual pass. Commit: `Make Add Tracks the reliable playlist insertion path`.

---

## Task 6: Make Go Live the primary action and fix empty-playlist preflight

**Files:**
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceViewModel.swift` (`PlaylistPreflight.totalEntryCount`, dialog `kind`/copy, `isAddTracksPickerPresented`, `presentAddTracksPicker()`)
- Modify: `Mixper/Features/Playlist/PlaylistTransportStrip.swift` (`EditTopBand.headerRow`: Edit Mode indicator + Go Live button; remove `ModeSwitch`)
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceView.swift` (preflight sheet `onAddTracks`, `PlaylistPreflightDialogView` hierarchy)
- Modify: `Mixper/Features/Playlist/PlaylistTracklistView.swift` (bind Add Tracks popover to VM state)
- Modify: `MixperTests/PlaylistWorkspaceViewModelTests.swift`

**Interfaces:**

```swift
struct PlaylistPreflight: Equatable {
    let unavailableEntryIDs: [UUID]
    let playableEntryCount: Int
    let totalEntryCount: Int
    var isEmptyPlaylist: Bool { totalEntryCount == 0 }
    var blocksLive: Bool { playableEntryCount == 0 }
    var canContinueSkippingUnavailable: Bool { playableEntryCount > 0 && !unavailableEntryIDs.isEmpty }
}

struct PlaylistPreflightDialog: Identifiable, Equatable {
    enum Kind: Equatable { case emptyPlaylist, allUnavailable, partialUnavailable }
    let playlistID: UUID
    let preflight: PlaylistPreflight
    let unavailableEntries: [PlaylistPreflightUnavailableEntry]
    let playableEntryCount: Int
    var id: UUID { playlistID }
    var kind: Kind { get } // empty if totalEntryCount == 0; allUnavailable if playable == 0; else partial
    var title: String { get }
    var message: String { get }
    var backButtonTitle: String { get }
    var addTracksButtonTitle: String? { get }
    var continueButtonTitle: String? { get }
}

extension PlaylistWorkspaceViewModel {
    @Published var isAddTracksPickerPresented: Bool { get set }
    func presentAddTracksPicker()
    // existing requestLiveMode(), continueWithoutUnavailable(), dismissPreflightDialog()
}
```

**Exact preflight copy:**
- `.emptyPlaylist`:
  - Title `Add Tracks to Go Live`
  - Message `This Playlist is empty. Add Tracks, then go Live.`
  - `backButtonTitle` `Back to Edit`; `addTracksButtonTitle` `Add Tracks`; `continueButtonTitle` `nil`.
  - Never uses title `Unavailable Tracks` and never shows unavailable rows (`unavailableEntries` is empty).
- `.allUnavailable`:
  - Title `Tracks Are Unavailable`
  - Message `Every Track in this Playlist is unavailable. Relink or remove them in Edit Mode before going Live.`
  - Back `Back to Edit`; no Add Tracks; no continue.
- `.partialUnavailable`:
  - Title `Some Tracks Are Unavailable`
  - Message `{count} unavailable {entry is/entries are} skipped if you continue. They stay in the Live tracklist marked Unavailable.`
  - Back `Back to Edit`; continue `Continue Without Unavailable Tracks`.

**Button hierarchy in `PlaylistPreflightDialogView`** (add `let onAddTracks: () -> Void`):
- `.emptyPlaylist`: primary `Add Tracks` `.borderedProminent` (calls `onAddTracks`); `Back to Edit` secondary `.bordered` with `.keyboardShortcut(.cancelAction)`.
- `.allUnavailable`: `Back to Edit` primary `.borderedProminent` with `.keyboardShortcut(.cancelAction)`; no second button.
- `.partialUnavailable`: `Back to Edit` primary `.borderedProminent` (safe default) with `.keyboardShortcut(.cancelAction)`; `Continue Without Unavailable Tracks` secondary `.bordered`; update help text to `Go Live skipping unavailable entries; they stay in the Live tracklist marked Unavailable`.
- `PlaylistPreflightUnavailableEntry.cautionText` remains `Unavailable`.

**Edit/Live header (`EditTopBand.headerRow`):**
- Layout: `backButton` (`Back to Playlists`), playlist title, `Spacer`, `Label("Edit Mode", systemImage: "pencil")` `.font(.caption.weight(.semibold))` `.foregroundStyle(.secondary)` with `.accessibilityLabel("Current mode: Edit Mode")`, then `Button`:
  - Label `Label("Go Live", systemImage: "play.circle.fill")`.
  - Action: `viewModel.requestLiveMode(); onModeChange?(viewModel.mode)`.
  - Style: `.buttonStyle(.borderedProminent)` when `!viewModel.snapshot.entries.isEmpty`; `.bordered` when the playlist is empty (so `Add Tracks` is the empty-state primary). Keep it enabled so clicking on an empty playlist reaches the `Add Tracks to Go Live` preflight; help `Check this Playlist and start Live`.
  - Accessibility label `Go Live`.
- Remove `ModeSwitch` and its `Edit | Live` capsule. Live mode remains distinct because `PlaylistWorkspaceView` renders `LiveView` (with hold-to-edit), never the Edit top band.

**Wiring:**
- `PlaylistWorkspaceView` preflight sheet passes `onAddTracks: { viewModel.dismissPreflightDialog(); viewModel.presentAddTracksPicker() }`.
- `PlaylistTracklistView` replaces local `@State private var showingAddTracks` with `.popover(isPresented: $viewModel.isAddTracksPickerPresented, ...)`; Add Tracks button sets `viewModel.presentAddTracksPicker()`; picker cancel/add sets it false.
- `presentAddTracksPicker()` sets `isAddTracksPickerPresented = true`; keep `requestLiveMode()` showing the empty dialog rather than entering Live.
- Preserve Task 11's later exit-confirmation routing; do not add exit confirmation here.

**Tests:**
- Update all-unavailable test expectations: `dialog.kind == .allUnavailable`, title `Tracks Are Unavailable`, back title, no addTracks/continue.
- Update partial test: title `Some Tracks Are Unavailable`, continue title unchanged, back title unchanged.
- Add `testEmptyPlaylistLivePreflightShowsAddTracksState`: empty playlist → `requestLiveMode()` leaves mode `.edit`, `liveViewModel` nil, `preflightDialog?.kind == .emptyPlaylist`, title `Add Tracks to Go Live`, message exact, unavailable entries empty, addTracks title `Add Tracks`, continue nil, `blocksLive` true; `continueWithoutUnavailable()` is a no-op; `presentAddTracksPicker()` sets the flag; `dismissPreflightDialog()` clears the dialog and flag remains under explicit control.
- Add tests for `isAddTracksPickerPresented` default false.

**Steps:**
- [ ] **Step 1: Write failing VM/dialog tests** for empty/all-unavailable/partial kinds and copy/hierarchy fields.
- [ ] **Step 2: Implement `totalEntryCount`, dialog `kind`/computed copy, and picker presentation state.**
- [ ] **Step 3: Replace `ModeSwitch` with the Edit Mode indicator + `Go Live` button** and conditional prominence.
- [ ] **Step 4: Update the preflight sheet/dialog and bind the Add Tracks popover to the VM.** Keep Task 5's role picker intact.
- [ ] **Step 5: Run `swift test --filter PlaylistWorkspaceViewModelTests`; manually verify all three preflight states and Go Live hierarchy.** Commit: `Make Go Live primary and separate empty-playlist preflight`.

---

## Task 7: Add inline Annotation creation, panel workflow, and presentation field labels

**Files:**
- Modify: `Mixper/Features/Playlist/AnnotationListView.swift`
- Modify: `Mixper/Features/Playlist/PlaylistTransportStrip.swift` (waveform caption; Add Cue help)
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceView.swift` (presentation labels; selection/edit popovers; Volume/Hard Cut form copy)
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceViewModel.swift` (inline action outcome, option titles/subtitles, `editRows` Volume title/help)
- Modify: `MixperTests/WaveformAnnotationWorkflowTests.swift`
- Modify: `MixperTests/PlaylistWorkspaceViewModelTests.swift` (`editRows` title expectations)

**Interfaces:**

```swift
enum InlineAnnotationAction: Equatable { case cue, segment, cut, volume }
enum InlineAnnotationOutcome: Equatable { case presented, created, needsRange, rejected, unavailable }

extension PlaylistWorkspaceViewModel {
    @discardableResult
    func performInlineAnnotationAction(_ action: InlineAnnotationAction) -> InlineAnnotationOutcome
}

extension WaveformSelectionOption {
    var subtitle: String { get }
    // cue: "Note/time marker for this playlist"
    // segment: "Reusable range saved to this track"
    // edit: "Cut or volume change"
}

extension WaveformEditOption {
    var title: String { get } // "Hard Cut" / "Volume (Level)"
    var subtitle: String { get }
    // cut: "Remove audio range from playback"
    // level: "Changes loudness over a range or the whole track"
}
```

**Inline action behavior (`performInlineAnnotationAction`):**
- Guard `canAnnotateWaveform` → `.unavailable`.
- `.cue`: call existing `presentCueAtPlayhead()`; return `.presented`. Creates a point Cue at the playhead.
- `.segment`: require `waveformEditor.selection` with `duration > 0`; else `.needsRange` (no popover). With a range, set `selectedAnnotation = nil`, `waveformPopover = .segmentForm(range: range, segmentID: nil)`; return `.presented`.
- `.cut`: require a selection with `duration > 0`; else `.needsRange`. With a range, call `applySelection(.hardCut, to: range)`; on success dismiss popover/clear selection and return `.created`; on failure (overlap/invalid) return `.rejected` (existing `errorMessage` shows).
- `.volume`: use `waveformEditor.selection` if `duration > 0` (scope `.range`), otherwise `range = nil`, scope `.wholeTrack`; set `selectedAnnotation = nil`, `waveformPopover = .levelForm(range: range, editID: nil, scope: scope)`; return `.presented`.
- Keep existing `chooseSelectionOption`/`chooseEditOption`/forms working; UI tests remain pure state tests.

**Persistent waveform caption (`EditTopBand.waveformBox`):**
- When a present Track is selected and mode is `.edit`:
  - ready: visible caption pinned bottom-leading inside the waveform area: `Drag across the waveform to select a range for a Cue, Segment, Hard Cut, or Volume change.` `.font(.caption)` `.foregroundStyle(.secondary)` with a subtle material/capsule background, `.allowsHitTesting(false)`, accessibility label equal to the text.
  - pending: `Waiting for analysis — waveform range actions unlock when analysis finishes.`
- Not tooltip-only; do not show this caption in Live.

**Annotation panel (`AnnotationListView`):**
- Section order: Cues → Cuts & Volume (Edits) → Segments (Cues first).
- Cues section:
  - Heading `Cues` + count.
  - Visible caption: `Notes at a point or range, shown in Live for this Playlist.`
  - Empty: `No cues on this track yet.` + `Add Cue` button (`.bordered`, calls `.cue`). Disabled when `!viewModel.canAnnotateWaveform`.
- Cuts & Volume (Edits) section (renamed from `Edits`):
  - Heading `Cuts & Volume (Edits)` + count.
  - Visible caption: `Audio changes for this track only; the file stays untouched.`
  - Empty: `No cuts or volume changes on this track yet.` + `Add Cut` and `Add Volume` buttons (`.bordered`, actions `.cut` / `.volume`), disabled when `!viewModel.canAnnotateWaveform`.
  - Row titles/detail from `editRows`: `.hardCut` title `Hard Cut`; `.level` title `Volume (Level)`; help `Delete Volume (Level)`; `Restore cut audio` help for Hard Cut.
- Segments section:
  - Heading `Segments` + count; visible caption `Track-wide · shared by every Playlist using this Track.`
  - Empty: `No Segments on this track yet.` + `Add Segment` button (`.bordered`, action `.segment`), disabled when `!viewModel.canAnnotateWaveform`.
  - Keep delete help `Delete Segment from every Playlist using this Track`.
- Inline range guidance:
  - `AnnotationListView` owns `@State private var rangeHint: String?`.
  - When an action returns `.needsRange`, set `rangeHint = "Drag across the waveform to select a range first."` and show it as a visible caption below the relevant inline row (with `MixperColors.info` foreground or secondary; accessibility label equal to text). Clear it on any successful `.presented`/`.created`.
  - `.rejected` leaves the existing workspace error banner; `.unavailable` relies on the persistent pending caption.
- Accessibility labels include action names, e.g. `Add Cue`, `Add Segment`, `Add Cut`, `Add Volume`.

**First-level selection/edit popovers & forms (`WorkspaceWaveformPopoverView`):**
- `selectionActions`:
  - Heading `Apply to range`; range line `\(rangeLabel(request.range)) · original track time` (Task 8 sweep will catch remaining Source Time strings).
  - Vertical stack of all `WaveformSelectionOption.allCases` in order Cue → Segment → Edit. Each row is a button showing title + one-line `option.subtitle`. Cue is first and `.borderedProminent` (the default/first action); Segment/Edit `.bordered`. Accessibility label `\(option.title) — \(option.subtitle)`.
  - Top-right `xmark` button labeled `Close`; remove the bottom `Cancel` link (one close affordance).
- `editChoice`:
  - Heading `Audio change`; range line `original track time`.
  - Vertical stack of options with title + subtitle: `Hard Cut` / `Volume (Level)`. Both `.bordered`.
  - Footer: single `Back` button (`.bordered`, `Label("Back", systemImage: "chevron.left")`, accessibility `Back to annotation choices`); top-right `Close` xmark. Remove the duplicate `Cancel` link.
- Forms:
  - `cueForm`: range line `original track time`; visible helper `Tag (optional)`; keep `Cue text` field.
  - `segmentForm`: range line `original track time`; visible caption `Track-level Segment — shared by every Playlist using this Track.` (use existing `sharedSegmentHint` or this exact text; keep scope clear).
  - `levelForm`: heading `New Volume (Level)` / `Edit Volume (Level)`; visible description `Changes loudness over a range or the whole track.`; picker label `Apply Volume to`; buttons `Add Volume` / `Update Volume`; keep gain range caption.
  - `cutForm`: heading `Edit Hard Cut`; visible description `Removes this audio range from playback; the waveform stays in place under a gray mark.`; buttons `Restore` (hard cut) / `Close` / `Apply Hard Cut`; accessibility labels updated accordingly.

**Presentation fields (`PlaylistWorkspaceView.presentationHeader`):**
- Visible labels above each field, with examples:
  - `Title` / placeholder `Track title`
  - `Subtext — e.g. Track 3 · 4 sets` / placeholder `e.g. Track 3 · 4 sets`
  - `Brief — note shown during class` / placeholder `Note shown during class`
- Give all three fields a visible editable treatment: keep the title large type but add a subtle rounded field background/stroke and horizontal padding so filled values still read as editable. Keep accessibility labels matching the visible labels and existing help text.
- `emptySelection` copy: `Choose a Track in the Tracklist to edit its title, subtext, brief, cues, cuts, and volume.`

**Tests:**
- Add/extend `WaveformAnnotationWorkflowTests`:
  - `testInlineCuePresentsPointFormAtPlayhead`
  - `testInlineVolumeUsesWholeTrackWithoutRangeAndSelectionRangeWhenPresent`
  - `testInlineSegmentNeedsRangeThenPresentsForSelection`
  - `testInlineCutNeedsRangeThenCreatesHardCutFromSelectionAndRejectsOverlap`
  - `testInlineActionsUnavailableWhileWaveformPendingOrReadOnly`
  - `testSelectionOptionsAreCuesFirstWithExactSubtitles`
  - `testEditOptionsUseHardCutAndVolumeLevelTitlesAndSubtitles`
- Update `PlaylistWorkspaceViewModelTests` `editRows` assertion to `"Volume (Level)"` and detail help if applicable; update any title/string expectations affected by form heading changes.
- Do not add SwiftUI snapshot tests; add visual checks to Task 13.

**Steps:**
- [ ] **Step 1: Write failing unit/state tests** for inline actions, option order/subtitles/titles, and `editRows` Volume title.
- [ ] **Step 2: Implement the pure enums/extensions and `performInlineAnnotationAction` in the workspace VM.**
- [ ] **Step 3: Update `AnnotationListView` sections, captions, empty copy, inline buttons, and range hint.**
- [ ] **Step 4: Add the persistent waveform caption in `EditTopBand.waveformBox`.**
- [ ] **Step 5: Update selection/edit popovers, forms, and presentation header labels/chrome** in `PlaylistWorkspaceView`.
- [ ] **Step 6: Run `swift test --filter WaveformAnnotationWorkflowTests` and `PlaylistWorkspaceViewModelTests`; manually verify the annotation flow without a drag.** Commit: `Add visible annotation creation and labelled presentation fields`.

---

## Task 8: Replace remaining jargon, relabel BPM/Inspector, and unify Inspector save state

**Files:**
- Create: `Mixper/Features/Library/TrackInspectorDraft.swift`
- Create: `MixperTests/TrackInspectorDraftTests.swift`
- Modify: `Mixper/Features/Library/TrackInspectorView.swift`
- Modify: `Mixper/Features/Library/TrackInspectorViewModel.swift` (only if a small reload/draft hook is needed)
- Modify: `Mixper/Features/Library/AnalysisQueuePopover.swift` (analysis copy only; not downloads)
- Modify: `Mixper/Features/Library/LibraryViewModel.swift` (`PendingTrackDeletion` copy)
- Modify: `Mixper/Features/Library/LibraryView.swift` (failed-analysis help; BPM badge help and low-confidence text; `Tempo` copy is Task 12)
- Modify: `Mixper/Features/Playlist/JoinEditorPopover.swift` (Join copy)
- Modify: `Mixper/Features/Playlist/PlaylistTracklistView.swift` (Join chip label; Auto Normalize caption)
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceViewModel.swift` (`AutoNormalizeCopy`, `Inside a Hard Cut` text; any remaining Source Time copy)
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceView.swift` (remaining range labels `original track time`)
- Modify: `Mixper/Features/Playlist/PlaylistTransportStrip.swift` (Cue help text)
- Modify: `Mixper/Core/Domain/PlaylistTiming.swift` (`Inside a Hard Cut`)
- Modify tests with exact copy assertions:
  - `MixperTests/PlaylistTimingTests.swift`
  - `MixperTests/PlaylistWorkspaceViewModelTests.swift`
  - `MixperTests/WaveformAnnotationWorkflowTests.swift`
  - `MixperTests/LibraryViewModelTests.swift` (only if PendingTrackDeletion copy is asserted; otherwise no change)

**Interfaces:**

```swift
struct TrackInspectorDraft: Equatable {
    var title: String
    var artist: String
    var genre: String
    var comment: String
    var playCountText: String
    var bpmText: String

    init(track: Track?, analysis: AudioAnalysis?)
    func hasUnsavedChanges(comparedTo saved: TrackInspectorDraft) -> Bool
    var parsedPlayCount: Int? { get }   // trimmed non-negative whole number
    var parsedBPM: Double? { get }      // trimmed finite value > 0; empty is nil
}

enum AutoNormalizeCopy {
    static let title = "Auto Normalize"
    static let explanation = "Even out volume: matches every Track to about −16 LUFS. Adjust with Volume (Level) if needed."
}

extension JoinMode {
    var pickerTitle: String { get } // Crossfade / Fade out / in / No transition (instant)
    var transitionHint: String { get }
}
```

**Terminology/copy exact:**
- `JoinEditorPopover`:
  - Heading `Transition (Join)`.
  - Picker `Join type` options: `Crossfade`, `Fade out / in`, `No transition (instant)` (still tags `JoinMode.crossfade`, `.fadeOutIn`, `.hardCut`).
  - `.hardCut` visible text: `Starts the next entry immediately with no fade or overlap.` Hint: `No fade or overlap between the two entries.`
  - Toggle `Snap timing to the beat` with visible caption `Optional: moves the Join to the nearest beat when a beat grid is available.` Keep fade/crossfade hints visible.
- `PlaylistTracklistView` Join chip:
  - `labelText`: `Transition: Crossfade {x} s`, `Transition: Fade out {x} s / in {y} s`, `Transition: No transition`.
  - `accessibleText` uses `snap to beat on` when `join.beatSnap`.
  - Help `Edit Transition after Track: ...`.
- Auto Normalize in workspace (`PlaylistTracklistView.header`):
  - Toggle keeps visible label `Auto Normalize`.
  - Below the toggle row, visible caption using `AutoNormalizeCopy.explanation` (single line or wrapping caption, `.caption`, `.secondary`); this surfaces the target and directs users to `Volume (Level)` in the workspace, not only the card context menu. Keep `On`/`Off` and accessibility value.
  - Tracklist row gain label `Auto +x dB` keeps formatting but accessibility label `Auto Normalize +x dB`.
- `AnalysisQueuePopover`: `No analysis jobs yet.` → `Nothing is waiting for analysis.` Do not rename download jobs or the downloads section.
- `LibraryView` toolbar analysis help: replace `failed analysis job(s)` with `Failed analysis: {n} Track(s)`.
- `PendingTrackDeletion`:
  - `The Track is removed from the Track Library and Playlist entries become unavailable. Audio files are kept and can be restored from Deleted.`
  - Header prefix `Affected Playlists (entries become unavailable): `
- `SourceFoldersPopover` tombstone copy is owned by Task 4; do not duplicate.
- `In cut` → `Inside a Hard Cut` everywhere user-visible: `PlaylistTiming` labels (`editText`, `liveText`) and `PlaylistWorkspaceViewModel` editRows status/detail; update exact test expectations:
  - e.g. `"0:35 · Inside a Hard Cut"`, `"0:32–0:38 · Inside a Hard Cut"`, `"Inside a Hard Cut"`, `"0:02–0:04 · Inside a Hard Cut"`.
- `Source Time` → `original track time` in remaining range/context labels; `(source time)` → `(original track time)`; `Add a point Cue at the Source Time playhead` → `Add a point Cue at the playhead’s original track time`.
- `Tombstone` visible copy only: Task 3 deleted empty copy, Task 4 Source Folders, this task PendingTrackDeletion; never rename `isTombstone` or test names.
- `occurrence` copy is handled by Task 5 `ReAddCopyPromptView`; this task does not touch it.

**Track Inspector layout and BPM labels:**
- Section order: Metadata → Organization & Notes → BPM → Advanced audio details (collapsed) → Waveform → Segments.
- `Curation` → `Organization & Notes`.
- BPM section:
  - Heading `BPM`.
  - Lock badge `Manual BPM (locked)` with help `This BPM was entered by you and stays fixed during re-analysis.` accessibility `Manual BPM lock`.
  - `Octave ambiguous` → `BPM may be double or half` with help `Mixper found a tempo that could be half or double. Enter the BPM you want under Set BPM.` (warning token).
  - `Low confidence — verify or correct` keep.
  - `Manual correction` caption → `Set BPM`; remove per-section `Apply BPM` button (saved by footer `Save Changes`); field label `BPM`; show a small caption `Saved with Save Changes.` if helpful.
  - `Detected {bpm}` → `Measured by Mixper {bpm}`; `Tag {bpm}` → `From file tag {bpm}`.
  - `bpmStateLabel`: `.unmeasured` → `Not analyzed yet`; `.noBPM` → `BPM: none found`; measured confidence labels `High confidence`, `Medium confidence`, `Low confidence` unchanged.
- Advanced audio details disclosure:
  - Label `Advanced audio details` (`.subheadline.weight(.semibold)`), collapsed by default (`@State private var showsAdvancedAudio = false`).
  - Intro caption: `Mixper sets playback level automatically to keep Tracks consistent. Open Advanced audio details to see the measured numbers.`
  - Inside: existing Integrated loudness / True peak / Applied gain grid plus captions:
    - `Integrated loudness: overall volume (LUFS).`
    - `True peak: loudest moment (dBTP).`
    - `Applied gain: Auto Normalize adjustment.`
    - `Loudness shortfall: how much louder it would need to be to match the target.`
    - `Peak limited: capped to prevent clipping.`
  - Absent analysis message inside disclosure: `No analysis yet. It appears after the Analysis Queue finishes.` BPM remains outside the disclosure.
- Save model (D16):
  - Replace separate `titleDraft/artistDraft/genreDraft/commentDraft/playCountDraft/bpmDraft` states with `@State private var draft = TrackInspectorDraft(track: nil, analysis: nil)` and `@State private var savedDraft = TrackInspectorDraft(track: nil, analysis: nil)`; sync both on `track`/`analysis` changes and after save.
  - Remove per-section `Save Metadata`, `Save Comment`, `Apply` (play count), and `Apply BPM` buttons. Keep a secondary `Reset` that sets `draft.playCountText = "0"` (committed by Save Changes).
  - Footer below fields (visible in ScrollView): when `draft.hasUnsavedChanges(comparedTo: savedDraft)`, show `Unsaved changes` (warning token) and `Button("Save Changes")` `.borderedProminent`; disabled when `draft.parsedPlayCount == nil` or `(!draft.bpmText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.parsedBPM == nil)`. When clean show `All changes saved` (secondary caption).
  - Validation captions next to fields: `Play count must be a whole number.` when parse fails; `BPM must be a number above 0.` when non-empty BPM fails.
  - `Save Changes` commits only changed valid fields using existing VM methods (`saveMetadata(title:artist:genre:)`, `updateComment`, `setPlayCount`, `setManualBPM`), then sets `savedDraft` from the reloaded track/analysis. Header `Done` remains secondary `.bordered` and closes inspector.
  - Fields keep existing submit behavior via a single local `saveAllChanges()` helper; do not create new persistence.
- `TrackInspectorView` error/shared hint colors use Task 1 tokens; keep shared Segment hint behavior.

**Tests:**
- `TrackInspectorDraftTests`: init from track/analysis; effective BPM chooses `bpmEffective ?? bpmDetected` only when measured; dirty detection for each field; parse play count valid/negative/non-numeric; parse BPM valid/zero/negative/non-numeric/empty.
- Update exact copy tests for `Inside a Hard Cut`; add exact `AutoNormalizeCopy` assertion and JoinMode picker title/hint assertions in an existing playlist VM/join test or `PlaylistWorkspaceViewModelTests` (pure extension).
- Do not add SwiftUI snapshots; visual checks go to Task 13.

**Steps:**
- [ ] **Step 1: Write failing tests** for `TrackInspectorDraft`, `Inside a Hard Cut`, `AutoNormalizeCopy`, Join labels.
- [ ] **Step 2: Implement `TrackInspectorDraft.swift`** and the pure copy extensions.
- [ ] **Step 3: Apply the terminology/copy sweeps** with `rg` for visible strings only (`In cut`, `Source Time`, `source time`, `Tombstone`, `tombstone`, `job(s)`, `Curation`, `Hard cut`, `Detected `, `Tag `). Leave model identifiers and persisted keys unchanged.
- [ ] **Step 4: Rework Track Inspector sections, Advanced audio details disclosure, labels, and single Save Changes footer.** Keep BPM prominent and existing VM side effects.
- [ ] **Step 5: Update Join popover/chip and Auto Normalize workspace caption.**
- [ ] **Step 6: Run affected tests; regenerate with `xcodegen generate` and include `Mixper.xcodeproj/project.pbxproj`.** Commit: `Use plain-language Inspector, timeline, and transition copy`.

---

## Task 9: Add a durable first-run checklist

**Files:**
- Create: `Mixper/Core/Onboarding/OnboardingStore.swift`
- Create: `Mixper/Core/Onboarding/OnboardingChecklist.swift`
- Create: `Mixper/Features/Start/OnboardingChecklistView.swift`
- Modify: `Mixper/Features/Start/StartPageView.swift` (checklist + actions)
- Modify: `Mixper/Features/Playlists/PlaylistCatalogView.swift` (consume one-shot create request)
- Modify: `Mixper/App/AppShell.swift` (`onboarding` store, dependency injection, record Live entry)
- Modify: `Mixper/App/AppShell.swift` (`AppShellView` passes store/actions, `StartPageView` init)
- Create: `MixperTests/OnboardingStoreTests.swift`
- Create: `MixperTests/OnboardingChecklistTests.swift`

**Interfaces:**

```swift
@MainActor
final class OnboardingStore: ObservableObject {
    enum Key {
        static let checklistDismissed = "onboarding.checklistDismissed"
        static let hasEnteredLive = "onboarding.hasEnteredLive"
        static let hasSeenLiveHint = "onboarding.hasSeenLiveHint"
    }

    @Published private(set) var checklistDismissed: Bool
    @Published private(set) var hasEnteredLive: Bool
    @Published private(set) var hasSeenLiveHint: Bool
    init(defaults: UserDefaults = .standard)
    func dismissChecklist()
    func recordLiveEntry()
    func markLiveHintSeen()
}

enum OnboardingChecklistAction: Equatable {
    case importAudio
    case createPlaylist
    case openPlaylist(UUID)
}

struct OnboardingChecklistItem: Identifiable, Equatable {
    enum Step: String, CaseIterable { case addMusic, createPlaylist, addTrack, tryLive }
    let step: Step
    let title: String
    let detail: String
    let isCompleted: Bool
    let action: OnboardingChecklistAction?
    var id: String { step.rawValue }
}

struct OnboardingChecklistState: Equatable {
    let hasAvailableTrack: Bool
    let hasPlaylist: Bool
    let firstPlaylistID: UUID?
    let playablePlaylistID: UUID?
    let hasEnteredLive: Bool
    let isDismissed: Bool

    init(hasAvailableTrack: Bool, playlistIDs: [UUID], playablePlaylistIDs: [UUID],
         hasEnteredLive: Bool, isDismissed: Bool)
    var items: [OnboardingChecklistItem] { get }
    var completedCount: Int { get }
    var allCompleted: Bool { get }
    var isVisible: Bool { get }   // !isDismissed && !allCompleted
}

struct PlaylistCatalogView: View {
    @ObservedObject var viewModel: PlaylistCatalogViewModel
    @Binding var createPlaylistRequest: Bool // consumed/reset on appear or change
}
```

**Checklist content:**

| Step | Title | Detail | Completed when | Action when incomplete |
|------|-------|--------|----------------|------------------------|
| addMusic | `Add music` | `Import audio files or add a Source Folder.` | `hasAvailableTrack` | `.importAudio` |
| createPlaylist | `Create a playlist` | `Give your class a name.` | `hasPlaylist` | `.createPlaylist` |
| addTrack | `Add a track to a playlist` | `Open a Playlist, choose Add Tracks, and pick Walk-in, Main, or Walk-out.` | `playablePlaylistID != nil` | `.openPlaylist(firstPlaylistID)` if a playlist exists, else `nil` |
| tryLive | `Try Live` | `Open a playable Playlist, then choose Go Live.` | `hasEnteredLive` | `.openPlaylist(playablePlaylistID)` if playable, else `nil` |

- `playablePlaylistID` is the first `PlaylistCatalogCard` with `hasPlayableMainEntry`.
- `OnboardingChecklistView` copy:
  - Header `Set up your first class`
  - Progress `{completedCount} of 4 complete`
  - Dismiss button `Dismiss Setup`
  - Completed rows use a filled checkmark with accessibility label `Completed`; incomplete rows use an empty circle with `Not completed`.
  - Row actions: `Import Audio Files…`, `New Playlist`, `Open Playlist`.
  - Title is `.headline`; compact card, `.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))`, padding, not an overlay that covers tabs.
- Start Page placement: between header and tab content, above the Divider, only when `state.isVisible`. Dismiss calls `onboarding.dismissChecklist()`.
- `StartPageView` final wiring:
  ```swift
  @ObservedObject var onboarding: OnboardingStore
  let onImportAudio: () -> Void
  let onOpenPlaylist: (UUID) -> Void
  @State private var pendingCreatePlaylist = false

  private var checklistState: OnboardingChecklistState {
      OnboardingChecklistState(
          hasAvailableTrack: library.hasAvailableTracks,
          playlistIDs: catalog.cards.map(\.id),
          playablePlaylistIDs: catalog.cards.filter(\.hasPlayableMainEntry).map(\.id),
          hasEnteredLive: onboarding.hasEnteredLive,
          isDismissed: onboarding.checklistDismissed
      )
  }
  ```
  Actions:
  - `.importAudio` → `onImportAudio()`
  - `.createPlaylist` → `tab = .playlists; pendingCreatePlaylist = true`
  - `.openPlaylist(id)` → `onOpenPlaylist(id)`
  Call `catalog.reload()` on Start Page appear so checklist playable state is current when starting on the Library tab.
- One-shot catalog create: `PlaylistCatalogView` consumes `createPlaylistRequest` on appear/change, resets it to `false`, then calls existing `createPlaylistInPlace(proxy:)`. Do not bypass inline rename or create a duplicate playlist when the tab is revisited.
- `AppShell`:
  - Add optional dependency `var onboardingStore: OnboardingStore? = nil` to `AppShellDependencies`.
  - `AppShell` owns `let onboarding: OnboardingStore` (create via `OnboardingStore()` on the main actor when dependency is nil).
  - In `workspaceModeDidChange(.live)`, call `onboarding.recordLiveEntry()` after switching mode state. It is idempotent; Live restoration also counts as entered.
  - Pass `onboarding` into `StartPageView`/`PlaylistWorkspaceView` from `AppShellView`. Pass `{ shell.openPlaylist(id: $0) }` for Open Playlist.
- Preserve Task 3's `onImportAudio` wiring and Task 5/6 signatures; add new arguments without deleting existing ones. Task 12/11 will later add `onShowHelp`/exit wiring.

**Steps:**
- [ ] **Step 1: Write failing tests** for `OnboardingStore` defaults and persistence with an ephemeral `UserDefaults(suiteName:)`; each method writes its exact key and a new store reads it. `recordLiveEntry`/`markLiveHintSeen` remain true once set.
- [ ] **Step 2: Write failing checklist tests** for zero progress, partial progress, playable-only-third-step, all complete hides even when not dismissed, dismissed hides even when incomplete, actions map to correct UUIDs, and no action when prerequisites are missing.
- [ ] **Step 3: Implement the store and pure state model**, then the compact checklist view.
- [ ] **Step 4: Wire AppShell, Start Page, and catalog create request.** Add `OnboardingStore` injection to the existing AppShell integration harness where needed; keep tests isolated from the real defaults.
- [ ] **Step 5: Run `swift test --filter Onboarding` plus catalog tests. Regenerate and commit.** Run `xcodegen generate`; include `Mixper.xcodeproj/project.pbxproj`; commit: `Add a persistent first-class setup checklist`.

---

## Task 10: Add searchable in-app Help with First Launch guidance

**Files:**
- Create: `Mixper/Features/Help/HelpContent.swift`
- Create: `Mixper/Features/Help/HelpSheetView.swift`
- Modify: `Mixper/App/AppShell.swift` (`isHelpPresented`, `showHelp()`, `closeHelp()`, root sheet wiring)
- Modify: `Mixper/App/MixperApp.swift` (Help menu command)
- Create: `MixperTests/HelpContentTests.swift`

**Interfaces:**

```swift
struct HelpTopic: Identifiable, Equatable {
    let id: String
    let title: String
    let summary: String
    let body: [String]
    let keywords: [String]
}

struct HelpShortcut: Identifiable, Equatable {
    let id: String          // stable key, e.g. "space"
    let keys: String        // "⌘O", "Space", "↑", "↓", "←", "→", "⌘?"
    let action: String
    let context: String
}

struct HelpGlossaryEntry: Identifiable, Equatable {
    let term: String
    let definition: String
    let keywords: [String]
    var id: String { term }
}

struct HelpSearchResults: Equatable {
    let topics: [HelpTopic]
    let shortcuts: [HelpShortcut]
    let glossary: [HelpGlossaryEntry]
    var isEmpty: Bool { topics.isEmpty && shortcuts.isEmpty && glossary.isEmpty }
}

enum HelpSelection: Hashable {
    case topic(String)
    case shortcuts
    case glossary
}

enum HelpContent {
    static let topics: [HelpTopic]
    static let shortcuts: [HelpShortcut]
    static let glossary: [HelpGlossaryEntry]
    static func search(_ query: String) -> HelpSearchResults
}
```

**Search:** trim whitespace; empty query returns all. Otherwise case- and diacritic-insensitive substring match across topic title/summary/body/keywords, shortcut keys/action/context, and glossary term/definition/keywords.

**Help topics (six guides; shortcuts and glossary are separate reference sections):**
1. `How Mixper Works` — summary: `Mixper has three places: the Track Library, Playlists, and Live. Prepare music in Edit Mode, then follow the Playlist in Live.`
   - Body: Track Library holds audio and analysis; a Playlist arranges entries into Walk-in, Main, and Walk-out; open a Playlist for Edit Mode; Live follows the Playlist in order, is locked against stray clicks, and Hold to edit returns to Edit Mode.
2. `Track Library` — summary: `Add music, organize it, and let Mixper prepare it for playback.`
   - Body: use Import Audio Files (copies or references) or a Source Folder (choose folder first, then Copy files into Mixper or Use files where they are; scans and watches); Mixper analyzes waveform, BPM, beat grid, and loudness in the Analysis Queue; Library Folder classifies a Track; Track Comment is searchable; drag a Track to a Library Folder to assign it; deleting keeps audio and leaves unavailable Playlist entries that can be restored or relinked.
3. `Playlists` — summary: `A Playlist is an ordered class: Walk-in, Main, and Walk-out.`
   - Body: open a Playlist and use Add Tracks; choose Walk-in, Main, or Walk-out in the picker (Walk-in plays before class and Walk-out after; only Main counts toward Playlist duration and class time); drag entries to reorder or use Move to Walk-in / Main / Walk-out; Joins shape transitions; Auto Normalize evens out volume to about −16 LUFS.
4. `Edits & Cues` — summary: `Cues are notes on a Playlist Entry. Cuts & Volume (Edits) change playback without changing the audio file.`
   - Body: Cues sit at a point or range with text and optional tag; a Hard Cut removes a source range from playback while the waveform stays visible; a Volume (Level) change adjusts loudness over a range or the whole track; Cue, Segment, Edit, and waveform positions use original track time, while playback and Live clocks use Effective Time after Hard Cuts; Segments belong to the Track and are shared by every Playlist using it; Joins connect consecutive entries — No transition (instant) starts the next entry immediately. Drag across the waveform to select a range, or use the inline Add actions in the annotation panel.
5. `Live` — summary: `Live plays a Playlist in order with large glyph controls and protection against accidental changes.`
   - Body: entering Live starts paused on the first playable entry; press Play to start; Restart, Next, Duck, and tracklist jumps use hold (look for the visible HOLD / Hold to jump labels); the waveform scrubber stays locked until unlocked; Hold to edit returns to Edit Mode; after playback has begun, Back or unlock asks before leaving; Help does not interrupt playback.
6. `First Launch Guide` — summary: `The setup checklist on the Start Page is a short path to your first Live class.`
   - Body:
     - `The setup checklist on the Start Page is a short path to your first Live class: Add music, create a Playlist, add a Track with Add Tracks, then try Go Live. Dismiss the checklist if you prefer to explore; Help is always in the Help menu.`
     - `If macOS warns that the app cannot be opened because it is from an unidentified developer, open System Settings → Privacy & Security, find the message about Mixper, click Open Anyway, and confirm. This is needed once per Mac for this non-notarized build.`
     - `Download Audio installs the free audio tools Mixper needs on first use, with no extra setup. If a download tool fails to install, check your internet connection and retry from the Download Audio sheet.`

**Keyboard Shortcuts (only verified commands):**

| Keys | Action | Context |
|------|--------|---------|
| `⌘O` | `Import Audio Files…` | `Outside Live` |
| `Space` | `Play or pause the selected Track` | `Edit Mode, when no text field is focused` |
| `↑` | `Select the previous Playlist Entry` | `Edit Mode, when no text field is focused` |
| `↓` | `Select the next Playlist Entry` | `Edit Mode, when no text field is focused` |
| `←` | `Move the playhead back 5 seconds` | `Edit Mode, when no text field is focused` |
| `→` | `Move the playhead forward 5 seconds` | `Edit Mode, when no text field is focused` |
| `⌘?` | `Open Mixper Help` | `Anywhere, including Live` |

**Glossary terms (include `keywords` for hidden legacy search terms):**
`Track`, `Track Library`, `Source Folder`, `Library Folder`, `Segment`, `Track Comment`, `Play Count`, `Analysis Queue`, `Playlist`, `Playlist Entry`, `Main`, `Walk-in`, `Walk-out`, `Unavailable Playlist entry` (keywords `tombstone`), `Cue`, `Edit`, `Hard Cut`, `Level` (term `Volume (Level)`, keywords `level`, `volume`), `Join` (mention `No transition (instant)`), `Source Time` (keywords `original track time`, definition: time from the start of the Track’s full audio file, used by Cues/Segments/Edits/waveform), `Effective Time`, `Effective Duration`, `Edit Mode`, `Live`, `Auto Normalize`, `Brief`, `Subtext`.
Use the `CONTEXT.md` definitions where they exist, e.g. `Unavailable Playlist entry`: `An entry whose Track was deleted or whose audio file is missing. It keeps its position, title snapshot, Cues, and Edits until removed or relinked.` Define `Brief`: `A short note shown during class for a Playlist Entry.` Define `Subtext`: `A secondary line under a Playlist Entry title, e.g. Track 3 · 4 sets.`

**Help sheet behavior:**
- `HelpSheetView` is a sheet at the `AppShellView` root, so it opens over Start Page or Live. `AppShell` exposes `@Published var isHelpPresented = false`, `showHelp()`, `closeHelp()`. `MixperApp` replaces the Help command group:
  ```swift
  CommandGroup(replacing: .help) {
      Button("Mixper Help") { shell.showHelp() }
          .keyboardShortcut("?", modifiers: .command)
  }
  ```
  Do not disable the command during Live.
- Sheet: top bar `Mixper Help` + `Close` (`.keyboardShortcut(.cancelAction)`), search field labeled `Search Help`, sidebar `Guides` (six topics) and `Reference` (`Keyboard Shortcuts`, `Glossary`), right detail area. Use `@State private var selection: HelpSelection = .topic("how-it-works")`; select the first available result when search hides the current selection. Sidebar button selection states use exact `HelpSelection` cases.
- Search empty state: `No Help topics match “{query}”.` + `Clear Search`. Clear button resets query.
- Opening Help must not call any Live playback methods. `WorkspaceHotkeyMonitor` already ignores key events while a sheet is attached, so shortcuts do not leak through.
- Accessibility: every sidebar item is a labeled Button; search has an accessibility label; shortcut rows expose keys/action/context as combined text.
- Release-page/README quickstart link is out of scope here (download-plan docs own README/release notes); do not add a guessed URL. Help carries Gatekeeper and Download Audio guidance in-app.

**Steps:**
- [ ] **Step 1: Write failing content tests**: six exact topic titles; all topics/shortcuts/glossary entries non-empty; required glossary terms present; search finds `Hard Cut` via topic body, `Space` via shortcuts, `tombstone` via glossary keyword, and returns empty for nonsense; query trimming/case/diacritics; first-launch topic contains `Open Anyway`, `Privacy & Security`, `Download Audio`, `first use`, and no `brew`/`Homebrew`/terminal instructions.
- [ ] **Step 2: Implement `HelpContent`** with the copy above. Keep identifiers stable (`how-it-works`, `track-library`, `playlists`, `edits-and-cues`, `live`, `first-launch`).
- [ ] **Step 3: Implement `HelpSheetView`** with the frame, sidebar, detail views, `HelpSelection` search fallback, and empty state. Use a scroll view for long topics and tables/lists for shortcut/glossary rows.
- [ ] **Step 4: Wire `AppShell` + `MixperApp` + root sheet.** Do not alter the Live sheet or playback path except presentation.
- [ ] **Step 5: Run `xcodegen generate` and `swift test --filter HelpContentTests`; include `Mixper.xcodeproj/project.pbxproj`.** Manually open Help from Start Page and Live; verify playback continues behind the sheet. Commit: `Add searchable in-app Help`.

---

## Task 11: Explain Live hold controls, confirm risky exits, and fix current-row contrast

**Files:**
- Create: `Mixper/Features/Live/LiveExitPolicy.swift`
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceViewModel.swift` (pending exit action + request/confirm/cancel; route unlock/edit)
- Modify: `Mixper/Features/Playlist/PlaylistWorkspaceView.swift` (confirmation dialog; Live Back route; pass onboarding to Live; consume Task 4 `onImportAudio` signature)
- Modify: `Mixper/Features/Live/LiveView.swift` (first hint; hold micro-labels; current row colors/stripe)
- Modify: `Mixper/App/AppShell.swift` (`onRequestCloseWorkspace` wiring; `AppShellView` passes onboarding)
- Create: `MixperTests/LiveExitPolicyTests.swift`
- Modify: `MixperTests/PlaylistWorkspaceViewModelTests.swift` (pending exit behavior)

**Interfaces:**

```swift
enum LiveExitAction: Equatable {
    case returnToEdit
    case closeWorkspace
}

enum LiveExitPolicy {
    static func requiresConfirmation(currentEntryID: UUID?, bannerKind: LiveBannerKind) -> Bool
}

extension PlaylistWorkspaceViewModel {
    var onRequestCloseWorkspace: (() -> Void)? { get set } // stored property
    @Published private(set) var pendingLiveExitConfirmation: LiveExitAction?
    func requestLiveExit(_ action: LiveExitAction)
    func confirmLiveExitConfirmation()
    func cancelLiveExitConfirmation()
}
```

**Exit predicate:** `currentEntryID != nil` and `bannerKind` in `.none`, `.paused`, `.interruption`, `.restoredHold` → true. `.readyPaused`, `.complete`, and `currentEntryID == nil` → false. This means an untouched Live session exits immediately; after playback, manual pause, interruption, or restored hold asks first; completion exits immediately.

**Workspace behavior:**
- `requestLiveExit(_:)` stores the action when confirmation is required; otherwise executes it immediately. If not in Live / no Live session, no-op.
- `.returnToEdit` executes existing `returnToEditFromLive()`. `.closeWorkspace` calls `onRequestCloseWorkspace?()`. AppShell sets `workspace.onRequestCloseWorkspace = { [weak self] in self?.closeWorkspace() }` in `makeWorkspace` and clears it in `teardownWorkspace`.
- `live.onUnlock` at both assignment sites becomes `self?.requestLiveExit(.returnToEdit)`.
- `requestEditMode()` must route through `requestLiveExit(.returnToEdit)` instead of directly calling `returnToEditFromLive()`.
- `PlaylistWorkspaceView` Live branch passes `onBack: { viewModel.requestLiveExit(.closeWorkspace) }`; Edit branch keeps the existing direct `onBack` (no confirmation when leaving Edit). Clear pending in `returnToEditFromLive()`, `enterLive()`, `requestEditMode` cleanup, and preflight dismissal paths as appropriate.
- Confirmation dialog at `PlaylistWorkspaceView` root:
  - Title `.returnToEdit` → `Exit Live and edit this Playlist?`
  - Title `.closeWorkspace` → `Exit Live and return to Playlists?`
  - Destructive button `Exit Live` → `confirmLiveExitConfirmation()`
  - Cancel button `Stay in Live` → `cancelLiveExitConfirmation()`
  - Message `Playback stops. Your Playlist and Edits stay saved.`
  - Cancel performs no pause, resume, deactivate, or mode change.
- `AppShellView` passes `shell.onboarding` into `PlaylistWorkspaceView`, which passes it to `LiveView` only when Live is shown. Preserve Task 9's Start Page onboarding wiring and Task 6's Go Live/header wiring.

**First-Live hint and hold affordances:**
- `OnboardingStore` from Task 9. `LiveView` owns local `@State private var showsFirstLiveHint = false` and an `@ObservedObject var onboarding: OnboardingStore`.
- On appear, if `!onboarding.hasSeenLiveHint`, set `showsFirstLiveHint = true` and call `onboarding.markLiveHintSeen()`. Local state keeps it visible for the rest of that view session even though the flag is now persisted. A `Got it` button sets local state false.
- Place it as an inline strip below the existing banner region, not an overlay: title `First time in Live?`, body `Playback starts paused. Hold Restart/Next. Hold Duck to lower the music while you talk. Hold the lock to edit. Unlock the waveform before scrubbing.` Use `MixperColors.info` foreground/surface and an info icon. It must not cover Play/transport controls.
- Persistent hold markers (not tooltip-only):
  - `LiveHoldGlyphButton` (Restart, Next): when enabled, render a bottom-trailing micro-label `HOLD` inside the 44×44 control: `.font(.system(size: 9, weight: .heavy))`, `.tracking(0.4)`, white 0.9 text on `Color.black.opacity(0.55)` capsule, padding horizontal 3 / vertical 1, `.allowsHitTesting(false)`. Keep existing help/accessibility hint (`Hold to…`).
  - `LiveDuckButton`: same `HOLD` micro-label when `isEnabled`; keep help `Hold to duck — release to restore volume` and accessibility `Hold to Duck`.
  - `LiveHoldToJumpRow`: when `canJump`, render a visible trailing/bottom-trailing micro-label `Hold to jump` (`.font(.system(size: 9, weight: .bold))`, `LivePalette.muted`, capsule `Color.white.opacity(0.08)`, padding horizontal 5 / vertical 2, `.allowsHitTesting(false)`), hidden while the hold progress overlay is active if it obscures text; keep existing accessibility hint `Press and hold to jump to this Track`. Unavailable rows get no label.
- `Try Live` checklist step completes on entering Live (`workspaceModeDidChange(.live)`), not on first completion.

**Live current row colors (replace accent-opacity fill):**
- Current row background `MixperColors.liveCurrentRowBackground.color` (solid `#3F2541`).
- Current row primary text `MixperColors.liveCurrentRowText.color`.
- Current row secondary text (subtitle, role/duration, auto gain) `MixperColors.liveCurrentRowSecondaryText.color`; do not rely on opacity over the row.
- Leading 3pt stripe `MixperColors.liveCurrentRowStripe.color` (`#FE5139`), vertically inset, drawn in an overlay; keep background clip rounded to 8.
- Keep the “Now playing” text pill and play icon. Keep unavailable row caution/stroke unchanged for non-current rows. Remove the stale border on the current row if it competes with the stripe.
- `LiveView` already sets `.preferredColorScheme(.dark)`; keep that and `LivePalette` for brand/chrome colors. Do not globally change Live’s dark appearance.

**Steps:**
- [ ] **Step 1: Write failing policy tests** for nil ID and all six banner kinds, including `.readyPaused` false / `.complete` false / `.paused` true.
- [ ] **Step 2: Implement `LiveExitPolicy` and VM pending action methods.** Ensure `requestEditMode` routes through confirmation.
- [ ] **Step 3: Wire AppShell close callback, Playlist Back, and both `onUnlock` sites.** Add VM tests using the existing Live fixture/fake engine: request while playing sets pending and does not stop playback; cancel clears pending and preserves playback; confirm invokes the right side effect; a ready/complete state exits without pending.
- [ ] **Step 4: Add the hint, hold micro-labels, and row styling.** Pass onboarding through `AppShellView` both to Start Page and workspace. Use Task 1 token names; no duplicate hexes.
- [ ] **Step 5: Run `xcodegen generate`, `swift test --filter LiveExitPolicyTests`, Live-related tests, and PlaylistWorkspaceViewModel tests; include `Mixper.xcodeproj/project.pbxproj`.** Manually verify Start Page and Live flows; commit: `Confirm risky Live exits and explain hold controls and the first Live session`.

---

## Task 12: Finish CTA hierarchy and Start Page header

**Files:**
- Modify: `Mixper/Features/Start/StartPageView.swift` (remove Appearance caption/menu; add Help button; consume Task 9/10 interfaces)
- Modify: `Mixper/Features/Library/LibraryView.swift` (primary `Add Music…` menu; secondary `Tempo Filter` popover; remove inline BPM band controls from toolbar; use Task 3 `requestDownloadAudio()`)
- Modify: `Mixper/App/AppShell.swift` (`AppShellView` passes `onShowHelp` to Start Page)
- Modify: `MixperTests/` only if a pure filter-copy helper is added (no new Swift files expected)

**Interfaces:**

```swift
struct StartPageView: View {
    @ObservedObject var library: LibraryViewModel
    @ObservedObject var catalog: PlaylistCatalogViewModel
    @ObservedObject var onboarding: OnboardingStore
    @Binding var tab: StartTab
    let onImportAudio: () -> Void
    let onOpenPlaylist: (UUID) -> Void
    let onShowHelp: () -> Void
}
```

**Start Page header:**
- Remove `@AppStorage(AppAppearance.storageKey)`, `appearanceSelection`, `appearanceName`, `Text("Appearance: ...")`, and `Picker("Appearance", ...)` from `StartPageView`. Appearance remains in the app menu command (`MixperApp`).
- Header remains brand lockup + segmented `Track Library` / `Playlists` tabs + `Spacer` + secondary `Button` `Label("Help", systemImage: "questionmark.circle")` `.buttonStyle(.bordered)` calling `onShowHelp()`, accessibility label `Mixper Help`. Keep the checklist between header and Divider from Task 9.
- `AppShellView` passes `onShowHelp: { shell.showHelp() }` (Task 10 exposed `showHelp()`); preserve Task 9's `onboarding`/`onOpenPlaylist` and Task 3's `onImportAudio` arguments.

**Track Library toolbar (`LibraryView.toolbar`):**
- Keep search field and Divider; keep `Restore Selected` contextual button in Deleted.
- One primary CTA: `Menu` labeled `Add Music…` with systemImage `plus`, `.buttonStyle(.borderedProminent)`:
  - `Button("Import Audio Files…") { onImportAudio() }`
  - `Button("Source Folders…") { showingSourceFolders = true }` (opens the Task 4 popover; folder choice first)
  - `Button("Download Audio…") { requestDownloadAudio() }` (Task 3 helper; no disabled button)
- Keep `analysisQueueButton` as a status chip (not prominent); keep its badge and existing help; do not touch its download section.
- Move BPM filtering out of the toolbar into a secondary `Button` labeled `Tempo Filter` (systemImage `metronome`), `.buttonStyle(.bordered)`, accessibility `Tempo filter`; when active show `Tempo {target} ±{tolerance} BPM` in the label. Attach `.popover(isPresented: $showingTempoFilter, arrowEdge: .bottom)` containing:
  - Heading `Filter by tempo`
  - Toggle `Filter by tempo` bound to existing `bpmBandEnabled`
  - Fields with visible labels `Target BPM` and `± BPM` (accessibility `Target BPM`, `BPM tolerance`)
  - Caption `Shows Tracks within ±2 BPM of 128 by default. Adjust the target or range.`
  - Help on toggle `Show Tracks within ± {tolerance} BPM of {target}.`
- Remove the old inline `Toggle("BPM band")`, target/tolerance text fields, and standalone toolbar `Source Folders` / `Download Audio…` buttons. Do not edit `DownloadSheet`; keep its presentation untouched (including any download-plan `autoUpdate` wiring). Update `LibraryView` tests/manual copy only; no new persistence.
- Confirm D13 primary styling on other surfaces remains from their tasks: Playlists `New Playlist` and card `Open`/`⋯` (Task 5), Workspace contextual Add Tracks/Go Live (Tasks 5/6), Inspector `Save Changes` (Task 8), Source Folders `Add Folder…` (Task 4), Download sheet untouched (download plan).

**Steps:**
- [ ] **Step 1: Remove the Start Page Appearance caption/menu and add the Help button/wiring.**
- [ ] **Step 2: Replace the Library toolbar with the `Add Music…` primary menu and the secondary `Tempo Filter` popover; remove inline BPM controls.** Keep all existing filter state in `LibraryViewModel` (`bpmFilter`, bindings, `hasActiveTrackFilters`).
- [ ] **Step 3: Verify `rg` for duplicated `Appearance` in `StartPageView`, `BPM band` in `LibraryView`, and `.borderedProminent` occurrences per D13.** Build Start Page and Library.
- [ ] **Step 4: Commit:** `Unify primary actions and simplify the Start Page header`.

---

## Task 13: Document manual acceptance and run final verification

**Files:**
- Modify: `docs/acceptance-checklist.md`
- No README changes unless a link/claim becomes stale; README/release copy is owned by the download plan. Do not edit `README.md`.

**Steps:**
- [ ] **Step 1: Add a concise manual section to `docs/acceptance-checklist.md`** covering:
  1. Empty Track Library: `Add a Folder of Music…` (primary), `Import Audio Files…`, `Download Audio…`; no Source Folder → prerequisite alert (`Add a Source Folder to download`), Add action opens Source Folders; after adding a folder, Download Audio opens the download-plan sheet (do not edit it); automatic analysis sentence visible; scan summary for success, duplicate, mixed success/failure, and scan-found-nothing.
  2. Source Folders: folder chosen before mode; `Copy files into Mixper (recommended)` vs `Use files where they are` outcome explanations visible; removal confirmation says audio files are kept and Playlist entries become unavailable; Rescan visible with adequate hit area; sidebar heading `Library Folders`.
  3. Library plus filters: search/folder/BPM filters with no results show contextual message + `Clear Search and Filters`; Deleted filter empty message uses `Cuts & Volume (Edits)` and `unavailable Playlist entries`; Library→Library Folder drag still assigns folders with tooltip `Click and drag to a Library Folder`; no Playlist/catalog/workspace UI advertises Library drag.
  4. Add Tracks: primary when playlist empty, secondary bordered when non-empty; role picker Walk-in/Main/Walk-out with one-line class-time explanation; add to each role; direct context menu `Move to Walk-in/Main/Walk-out`; empty-Library picker offers `Import Audio Files…`; catalog cards show visible `Open` and `⋯`; Playlists empty copy does not mention drag; internal row reorder, empty-section role drop, and Join drops still work.
  5. Go Live: Edit top band shows `Edit Mode` state + `Go Live` (prominent when tracks exist, bordered when empty); clicking empty playlist Go Live opens `Add Tracks to Go Live` with prominent `Add Tracks` and Back secondary, never `Unavailable Tracks`; all-unavailable shows `Tracks Are Unavailable` with Back primary; partial unavailable shows `Some Tracks Are Unavailable` with Back primary and `Continue Without Unavailable Tracks` secondary; Add Tracks from the empty preflight closes the dialog and opens the picker.
  6. Annotation: persistent waveform caption visible in Edit Mode (and pending waiting copy); empty Cues/Segments/Cuts&Volume lists show inline buttons; Add Cue opens point form at playhead without drag; Add Volume opens whole-track form without drag and range form when a range is selected; Add Segment/Add Cut without selection show `Drag across the waveform to select a range first.`; with selection they open/add; selection popover shows Cue first with three descriptions; edit choice shows Hard Cut / Volume (Level) descriptions and single Back/Close; title/subtext/brief labels with examples stay visible for filled values; panel section order Cues → Cuts & Volume (Edits) → Segments and shared Segment scope caption.
  7. Terms/Inspector: Join picker `No transition (instant)` and chip `Transition: No transition`; `Volume (Level)` in menus/forms/rows; Auto Normalize workspace caption names −16 LUFS and Volume (Level); Inspector `Organization & Notes`, collapsed `Advanced audio details` with plain definitions, `Manual BPM (locked)`, `BPM may be double or half`, `Measured by Mixper`, `From file tag`, BPM `Not analyzed yet`/`BPM: none found`; single `Save Changes` footer with `Unsaved changes`/`All changes saved`, validation for play count/BPM, and no per-section save buttons; no visible Tombstone/job/occurrence/Curation strings.
  8. Help: `⌘?` / Help menu open from Start Page and Live; search topics/shortcuts/glossary; `HelpSelection` sidebar selection and search fallback; first-launch guide shows Gatekeeper `System Settings → Privacy & Security` → `Open Anyway` and `Download Audio` first-use tools guidance without Homebrew/terminal steps; close during playback without pausing; `⌘O` and Edit shortcuts behave as documented. Verify release-page/README quickstart link exists (owned by download plan docs); if absent record as residual.
  9. Live: persistent `HOLD` labels on Restart/Next/Duck and `Hold to jump` on jumpable rows; first-Live hint appears once with exact copy, `Got it` hides locally, flag persists; exiting is immediate when ready or complete and asks while playing/paused/interrupted/restored; Cancel keeps playback exactly as it was; Confirm exits safely; current row has high-contrast text and a leading accent stripe in Live.
  10. CTA: Start Page has no Appearance caption/menu; header Help button opens Help; Library toolbar has one prominent `Add Music…` menu and secondary `Tempo Filter` popover; no inline BPM fields; one prominent primary per surface per D13; Download sheet still opens and its own `Start Download` primary is unchanged (manual only; no download-owned edits).
  11. Verify the download plan’s screens still open and behave independently (do not edit its owned files).
- [ ] **Step 2: Regenerate the Xcode project after new files:** `xcodegen generate`.
- [ ] **Step 3: Run the automated suite and build:**
  ```bash
  swift test
  xcodebuild test -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS'
  xcodebuild build -project Mixper.xcodeproj -scheme Mixper -destination 'platform=macOS'
  ```
  If the standard destination is unavailable, use the existing README destination/known-good macOS setup; record the exact command and result.
- [ ] **Step 4: Check scope and status:**
  ```bash
  git status --short
  git diff --stat
  git diff --name-only -- Mixper/Core/Downloads Mixper/Features/Library/DownloadSheet.swift Mixper/Features/Library/DownloadToolsModel.swift docs/superpowers/plans/2026-12-25-in-app-download-tools.md README.md
  ```
  Confirm no download-owned files changed, no README changes, no UI copy still advertises Library→Playlist drag, and no status banners rely on fixed semantic `.orange/.red/.blue/.green` text.
- [ ] **Step 5: Commit docs and any fixes:** `Update manual acceptance results for onboarding and accessibility`.

## Plan Self-Review

- **Spec coverage:** Finding 1 empty Library/Import/Source Folder/Download + scan outcomes (Tasks 2/3/12); Finding 2 impossible drag targets (Task 5); Finding 3 annotation creation/panel labels (Task 7); Finding 4 Go Live/empty preflight/partial hierarchy (Task 6); Finding 5 terminology/Auto Normalize/Join/Volume/descriptions (Tasks 7/8/12); Finding 6 Live current-row contrast (Task 11); Finding 7 adaptive status colors (Task 1); Finding 8 Segment shared scope caption/badge (Tasks 7/8); Finding 9 roles/Add Tracks prominence/empty picker (Task 5); Finding 10 Live hold affordances/hint/exit (Task 11); Finding 11 First Launch Help Gatekeeper/tools (Task 10); Finding 12 CTA hierarchy/Start Page/BPM popover/card actions (Tasks 3/4/5/6/8/11/12); Finding 13 Source Folder clarity (Task 4); Finding 14 presentation/panel labels/workflow (Task 7); Finding 15 Inspector labels/collapsed audio/save model (Task 8).
- **Plan defects fixed:** `HelpSelection` is declared in Task 10 with exact cases; every task adding Swift files (Tasks 1, 2, 8, 9, 10, 11) runs `xcodegen generate` and includes `Mixper.xcodeproj/project.pbxproj`; task order lets later tasks consume earlier interfaces (Task 5 role picker consumed by Task 6 preflight Add Tracks; Task 9 onboarding consumed by Tasks 10/11/12; Task 10 Help consumed by Task 12 header button; Task 4 import action preserved by Task 11). Shared files `AppShell.swift`/`PlaylistWorkspaceView.swift` are touched in explicit sequential tasks with instructions to preserve prior arguments.
- **No download-plan overlap:** no download files in task lists; `AnalysisQueuePopover` only analysis copy/colors; `LibraryView` only adds `requestDownloadAudio()`/prerequisite alert and preserves download sheet bindings; README/release link left to download plan docs.
- **Testing honesty:** automated tests cover pure copy/state logic, color ratios, checklist derivation/store, Help search/content, import summaries, exit predicate, draft parsing, inline annotation actions, and card playability. Visual contrast, layout hierarchy, real drag gestures, Live hold behavior, Help over Live, first-run persistence screenshots, and Download sheet integration require Task 13's manual checklist because the repo has no UI automation suite.
- **Residual concerns:** Download Audio availability may change in the parallel download plan; if it drops the Source Folder requirement, the Task 3 prerequisite helper and Task 13 manual check must be reconciled without editing download-owned files. Release-page/README quickstart link is not edited here and is verified/recorded in Task 13. Realistic content/copy review with an instructor remains a manual follow-up.





