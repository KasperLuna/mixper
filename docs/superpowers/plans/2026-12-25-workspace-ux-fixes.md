# Workspace UX Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix Playlists creation-in-place, shared Edit/Live workspace proportions and resizable persisted panels, shared top waveform, Live row hold traversal, Edit hotkeys, tracklist drag reorder, and waveform popovers.

**Architecture:** One shared top band and `SharedWaveformPanel` span Edit and Live; layout sizes come from a UserDefaults-backed `WorkspaceLayoutStore`. Catalog creates and renames inline without navigating. Live row hold and Edit keys are deliberate, focus-guarded interactions. Waveform forms move to native `.popover`.

**Tech Stack:** Swift 5, SwiftUI + AppKit, macOS 14+, XCTest via SwiftPM/Xcode.

**Spec:** `docs/superpowers/specs/2026-12-25-workspace-ux-fixes-design.md`

## Global Constraints

- Deployment target macOS 14.0; Swift 5 language mode; SwiftUI + AppKit.
- Live safety contract stays: no autoplay, hold-to-edit unlock, preflight dialog, Duck, auto-follow pause, output handling, class-time math.
- No timeline scrubber above the waveform; the vertical playhead line on the waveform is the only position indicator.
- Controls never overlay the waveform; waveform stays inside its own bounded box.
- Local data is disposable; no schema migration.
- Tests: `swift test`, or `xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'`.

## Review Focus

- Pressing arrow keys or Space while a text field/editor has focus must type normally, never traverse, seek, or toggle preview.
- Live hold-to-jump on tombstone, complete, and paused states must never autoplay or shift to a dead entry; early release must cancel.
- Persisted layout values that are missing, NaN, or out of range must clamp to sane defaults on load.
- Drag reorder at row boundaries (first/last), empty sections, cross-role drops, and source==target must land at the expected index without corrupting undo history.
- New Playlist rename commit/cancel: Escape or blank commit restores the name the field opened with; new card stays first after reload.

## File Structure

- Modify `FitnessPlaylistApp/Features/Playlists/PlaylistCatalogViewModel.swift` — newest-first cards, create without open.
- Modify `FitnessPlaylistApp/Features/Playlists/PlaylistCatalogView.swift` / `PlaylistCardView.swift` — inline title editor, top-left new card.
- Create `FitnessPlaylistApp/Features/Playlist/WorkspaceLayoutStore.swift` — persisted clamped sizes.
- Create `FitnessPlaylistApp/Features/Playlist/WorkspaceChrome.swift` — top band container, resize handles, output badge.
- Create `FitnessPlaylistApp/Features/Playlist/SharedWaveformPanel.swift` — shared Edit/Live waveform box.
- Modify `FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift` — becomes Edit top band; remove scrubber.
- Modify `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift` — Edit top band, remove main waveform panel, native popovers, keyboard monitor.
- Create `FitnessPlaylistApp/Features/Playlist/WorkspaceHotkeys.swift` — Edit key resolution + local key monitor.
- Modify `FitnessPlaylistApp/Features/Live/LiveView.swift` / `LiveTransport.swift` — shared top band, compact unlock, row hold-to-jump.
- Modify `FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift` — whole-row drag reorder with insertion line.
- Modify `FitnessPlaylistApp/Features/Playlist/JoinEditorPopover.swift`, `Features/Library/SourceFoldersPopover.swift`, `Features/Library/AnalysisQueuePopover.swift` — wrapping audit.
- Tests: `WorkspaceLayoutStoreTests.swift`, `WorkspaceHotkeysTests.swift`, plus additions to `PlaylistCatalogViewModelTests.swift`, `AppShellIntegrationTests.swift`, `PlaylistWorkspaceViewModelTests.swift`, `LiveTests.swift`.

---

### Task 1: Catalog create-in-place, newest-first, inline rename

**Files:**
- Modify: `FitnessPlaylistApp/Features/Playlists/PlaylistCatalogViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlists/PlaylistCatalogView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlists/PlaylistCardView.swift`
- Test: `FitnessPlaylistAppTests/PlaylistCatalogViewModelTests.swift`
- Test: `FitnessPlaylistAppTests/AppShellIntegrationTests.swift`

**Interfaces:**
- Consumes: existing `PlaylistCatalogViewModel.createPlaylist() -> UUID`, `rename(playlistID:to:)`, `onOpenPlaylist`.
- Produces: `createPlaylist()` no longer calls `onOpenPlaylist`; `cards` ordered newest-first; inline editor state lives in `PlaylistCatalogView`.

- [ ] **Step 1: Write failing tests**

In `PlaylistCatalogViewModelTests.swift`, replace `testNewPlaylistEmptyOpensEditAndDefaultsAutoNormalizeOn` with:

```swift
func testCreatePlaylistStaysInPlaceAndNewestFirst() throws {
    let env = try makeEnvironment()
    let older = try env.playlistRepository.createPlaylist(name: "Older")
    Thread.sleep(forTimeInterval: 0.01)
    let vm = makeViewModel(env)
    var opened: [UUID] = []
    vm.onOpenPlaylist = { opened.append($0) }

    let newest = vm.createPlaylist()

    XCTAssertEqual(opened, [], "creating a Playlist must not navigate")
    XCTAssertEqual(vm.cards.first?.id, newest)
    XCTAssertTrue(vm.cards.map(\.id).contains(older.id))
    XCTAssertEqual(vm.cards.first?.playlist.name, "New Playlist")
    let snapshot = try env.playlistRepository.loadSnapshot(playlistID: newest)
    XCTAssertTrue(snapshot.playlist.autoNormalize)
    XCTAssertTrue(snapshot.entries.isEmpty)
}

func testRenameIgnoresBlankNameAndKeepsExisting() throws {
    let env = try makeEnvironment()
    let playlist = try env.playlistRepository.createPlaylist(name: "Class")
    let vm = makeViewModel(env)
    vm.rename(playlistID: playlist.id, to: "  ")
    XCTAssertEqual(try env.playlistRepository.loadPlaylist(id: playlist.id)?.name, "Class")
}
```

In `AppShellIntegrationTests.swift`, replace `testCatalogCreateThenOpenEdit` with `testCatalogCreateStaysOnPlaylistsTab`:

```swift
func testCatalogCreateStaysOnPlaylistsTab() throws {
    let environment = try makeEnvironment()
    let playlistID = try XCTUnwrap(environment.shell.catalog?.createPlaylist())
    XCTAssertNil(environment.shell.workspace)
    XCTAssertEqual(environment.shell.startTab, .playlists)
    XCTAssertEqual(environment.shell.catalog?.cards.first?.id, playlistID)
    XCTAssertEqual(environment.liveEngine.playCount, 0)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter PlaylistCatalogViewModelTests` and `swift test --filter AppShellIntegrationTests`
Expected: create test fails because `opened` contains the ID / workspace is not nil.

- [ ] **Step 3: Implement view model changes**

- In `createPlaylist()` remove `onOpenPlaylist?(playlist.id)`; keep reload and `onPlaylistsChanged?()`.
- In `reload()`, sort `snapshots` newest-first: `createdAt` descending, tie-break `id.uuidString` ascending, then map to cards.
- `open(playlistID:)` still invokes `onOpenPlaylist`.

- [ ] **Step 4: Implement inline name editor in catalog**

In `PlaylistCatalogView`, add `@State private var inlineEdit: InlineNameEdit?` with `id`, `draftName`, `openedName`. Toolbar/empty-state New Playlist calls `viewModel.createPlaylist()`, then finds the new card's name and sets `inlineEdit` with `draftName = openedName = card.playlist.name`. Context-menu Rename sets `inlineEdit` with the current name.

`PlaylistCardView`: when `isEditingName`, show the card content without wrapping in the open `Button`; replace the title `Text` with a `TextField` focused on appear (`@FocusState`) with text selected. Return/blur commits via `onCommitName`; `.onExitCommand` calls `onCancelName`. Commit calls `viewModel.rename` with trimmed draft; blank draft or cancel restores `openedName` without renaming. Non-editing cards keep current open behavior.

- [ ] **Step 5: Run catalog tests**

Run: `swift test --filter PlaylistCatalogViewModelTests` and `swift test --filter AppShellIntegrationTests`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add FitnessPlaylistApp/Features/Playlists/PlaylistCatalogViewModel.swift FitnessPlaylistApp/Features/Playlists/PlaylistCatalogView.swift FitnessPlaylistApp/Features/Playlists/PlaylistCardView.swift FitnessPlaylistAppTests/PlaylistCatalogViewModelTests.swift FitnessPlaylistAppTests/AppShellIntegrationTests.swift
git commit -m "fix: create playlists in place with inline naming"
```

---

### Task 2: Persisted layout store and resize chrome

**Files:**
- Create: `FitnessPlaylistApp/Features/Playlist/WorkspaceLayoutStore.swift`
- Create: `FitnessPlaylistApp/Features/Playlist/WorkspaceChrome.swift`
- Test: `FitnessPlaylistAppTests/WorkspaceLayoutStoreTests.swift`

**Interfaces:**
- Produces:
  - `@MainActor final class WorkspaceLayoutStore: ObservableObject`
    - `static let defaultSidebarWidth: CGFloat = 300`, `sidebarWidthRange = 200...520`, key `"workspace.sidebarWidth"`
    - `static let defaultTopBandHeight: CGFloat = 120`, `topBandHeightRange = 104...280`, key `"workspace.topBandHeight"`
    - `@Published var sidebarWidth: CGFloat`, `@Published var topBandHeight: CGFloat`
    - `init(defaults: UserDefaults = .standard)`
    - `static func clampSidebarWidth(_:) -> CGFloat`, `clampTopBandHeight(_:) -> CGFloat`
  - `WorkspaceResizeHandle(axis: WorkspaceResizeAxis, value: CGFloat, range: ClosedRange<CGFloat>, onChanged: (CGFloat) -> Void)`
  - `WorkspaceTopBand<Content: View>(height: Binding<CGFloat>, range: ClosedRange<CGFloat>, background: Color, content: () -> Content)`

- [ ] **Step 1: Write failing tests**

`WorkspaceLayoutStoreTests.swift`:

```swift
@MainActor
final class WorkspaceLayoutStoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "WorkspaceLayoutStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testDefaultsWhenEmpty() {
        let store = WorkspaceLayoutStore(defaults: makeDefaults())
        XCTAssertEqual(store.sidebarWidth, 300)
        XCTAssertEqual(store.topBandHeight, 120)
    }

    func testPersistsAcrossInstances() {
        let defaults = makeDefaults()
        let store = WorkspaceLayoutStore(defaults: defaults)
        store.sidebarWidth = 420
        store.topBandHeight = 180
        let second = WorkspaceLayoutStore(defaults: defaults)
        XCTAssertEqual(second.sidebarWidth, 420)
        XCTAssertEqual(second.topBandHeight, 180)
    }

    func testClampsOutOfRangeAndNaN() {
        let defaults = makeDefaults()
        defaults.set(9999.0, forKey: WorkspaceLayoutStore.sidebarWidthKey)
        defaults.set(1.0, forKey: WorkspaceLayoutStore.topBandHeightKey)
        let clamped = WorkspaceLayoutStore(defaults: defaults)
        XCTAssertEqual(clamped.sidebarWidth, 520)
        XCTAssertEqual(clamped.topBandHeight, 104)
        clamped.sidebarWidth = .nan
        clamped.topBandHeight = 10_000
        XCTAssertEqual(clamped.sidebarWidth, 300)
        XCTAssertEqual(clamped.topBandHeight, 280)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkspaceLayoutStoreTests`
Expected: FAIL — `WorkspaceLayoutStore` not defined.

- [ ] **Step 3: Implement store**

Implement `WorkspaceLayoutStore` with clamping on load and on set (NaN/non-finite → default), persisting `Double` under the keys. `WorkspaceChrome.swift` implements `WorkspaceResizeHandle` (drag gesture starting from current value; cursor changes on hover; accessibility adjust actions ±10) and `WorkspaceTopBand` (content fills, fixed height, bottom-edge horizontal handle). Handle axis naming: top band uses vertical drag (height), sidebar uses horizontal drag (width); choose clear enum cases and keep calls consistent.

- [ ] **Step 4: Run store tests**

Run: `swift test --filter WorkspaceLayoutStoreTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FitnessPlaylistApp/Features/Playlist/WorkspaceLayoutStore.swift FitnessPlaylistApp/Features/Playlist/WorkspaceChrome.swift FitnessPlaylistAppTests/WorkspaceLayoutStoreTests.swift
git commit -m "feat: add persisted resizable workspace layout store"
```

---

### Task 3: Shared waveform + Edit top band

**Files:**
- Create: `FitnessPlaylistApp/Features/Playlist/SharedWaveformPanel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Test: `FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift`

**Interfaces:**
- `struct SharedWaveformPanel: View { @ObservedObject var editor: WaveformEditorViewModel; var isInteractive: Bool; var placeholderText: String? = nil; var unavailableMessage: String? = nil; var onSelectHit: ((WaveformHit) -> Void)? = nil }`
- `PlaylistWorkspaceViewModel` init gains `outputProvider: LiveOutputProviding = SystemOutputDeviceProvider()`; adds `@Published private(set) var output: LiveOutputInfo` and `func refreshOutput()`.
- `PlaylistWorkspaceView` owns `@StateObject private var layout = WorkspaceLayoutStore()` and passes it to Edit top band and LiveView.
- Replace `PlaylistTransportStrip` with Edit top band (keep `WorkspaceGlyphButton` and `ModeSwitch` names in that file; no `TransportScrubber`).

- [ ] **Step 1: Write failing output test**

In `PlaylistWorkspaceViewModelTests.swift` add:

```swift
func testWorkspacePublishesCurrentOutputDevice() throws {
    let env = try makeEnvironment()
    let provider = FakeOutputProvider(info: LiveOutputInfo(name: "Test Speakers", kind: .wired))
    let vm = makeViewModel(
        playlistID: try env.playlistRepository.createPlaylist(name: "Class").id,
        environment: env,
        outputProvider: provider
    )
    XCTAssertEqual(vm.output.name, "Test Speakers")
}
```

Add a small `FakeOutputProvider` conforming to `LiveOutputProviding` in the test file; update `makeViewModel` helper to accept `outputProvider: LiveOutputProviding = SystemOutputDeviceProvider()` and pass it to the view model init.

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PlaylistWorkspaceViewModelTests/testWorkspacePublishesCurrentOutputDevice`
Expected: FAIL — initializer has no `outputProvider` / `output`.

- [ ] **Step 3: Implement SharedWaveformPanel**

Bounded rounded box; shows `unavailableMessage` if present, else `placeholderText` if `editor.track == nil`, else `WaveformEditorView` (`onSelectHit` only when `isInteractive`); show pending overlay when `isInteractive && !editor.isWaveformReady`. Frame uses container size; no unbounded height.

- [ ] **Step 4: Implement Edit top band**

`PlaylistTransportStrip.swift` becomes `EditTopBand` using `WorkspaceTopBand(height: $layout.topBandHeight, background: Color(nsColor: .controlBackgroundColor))`:

- Header row: `Back to Playlists` + Playlist title left, `Spacer`, `ModeSwitch` right.
- Main row: control column left (Undo, Redo, Previous, Play/Pause, Next as `WorkspaceGlyphButton`); center `SharedWaveformPanel(editor: viewModel.waveformEditor, isInteractive: viewModel.mode == .edit, placeholderText: "Select a Track", onSelectHit: { viewModel.handleWaveformHit($0) })` wrapped with current popover overlay (Task 8 replaces with native popover); right `Add cue at playhead` and `Clear selection` when selection exists.
- Meta short row: class remaining (`viewModel.classRemaining(for:effectivePosition:)`) and `Spacer` + compact output badge from `viewModel.output`.
- Keep the 0.05s ticker ticking `editPreview.tickPosition()` while playing. Remove `TransportScrubber`, `onScrub`, progress props.

`PlaylistWorkspaceView.editWorkspace`: `VStack { EditTopBand; Divider; errorBanner?; HStack { PlaylistTracklistView.frame(width: layout.sidebarWidth); WorkspaceResizeHandle(sidebar); mainArea } }`. Main area keeps presentation header, tombstone banner, `AnnotationListView`, empty selection text; remove `WorkspaceWaveformPanel` and `waveformSlot` from main.

- [ ] **Step 5: Run tests and build**

Run: `swift test --filter PlaylistWorkspaceViewModelTests` and `swift build`
Expected: PASS and app compiles. If `PlaylistWorkspaceView` is not compiled by `swift build`? It is part of target, so compile errors surface.

- [ ] **Step 6: Commit**

```bash
git add FitnessPlaylistApp/Features/Playlist/SharedWaveformPanel.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift
git commit -m "refactor: share waveform in resizable edit top band"
```

---

### Task 4: Live top band, compact unlock, shared waveform, sidebar resize

**Files:**
- Modify: `FitnessPlaylistApp/Features/Live/LiveView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift` (pass layout to LiveView)
- Test: build + existing Live tests

**Interfaces:**
- `LiveView` init gains `layout: WorkspaceLayoutStore` (`@ObservedObject var layout`).
- Live uses `SharedWaveformPanel(editor: waveform.editor, isInteractive: false, unavailableMessage: waveform.unavailableMessage)` and `WorkspaceTopBand`, `WorkspaceResizeHandle`.

- [ ] **Step 1: Replace Live top strip and waveform strip**

`LiveView.body` = `VStack(spacing: 0) { WorkspaceTopBand(height: $layout.topBandHeight, background: LivePalette.chrome) { ... } ; bannerRegion(state:); Divider; HStack { tracklist.frame(width: layout.sidebarWidth); WorkspaceResizeHandle(...); cueSheet } }`.

Top band content:

- Main row: left controls column (Play/Pause, Duck, held Restart, held Next); center `SharedWaveformPanel` in its own bounded box; right `LiveUnlockButton`.
- Meta short row: class remaining (effective-style text) + `Spacer` + existing `outputBadge(state:)`.
- No Edit/Live switch and no Back in Live.
- Remove old `waveformStrip(state:)` and old `topStrip(state:)` bodies; keep `bannerRegion` below the band (fixed, outside persisted height).

- [ ] **Step 2: Fix LiveUnlockButton stretch**

Give `LiveUnlockButton` a fixed intrinsic frame (`width: 136, height: 44` or taller only via maxHeight 44) and make the progress `GeometryReader` live inside that fixed frame (no `minHeight` on an unbounded ZStack child). It must stay a compact right-of-waveform control.

- [ ] **Step 3: Verify build and Live tests**

Run: `swift build` and `swift test --filter LiveTests`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add FitnessPlaylistApp/Features/Live/LiveView.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift
git commit -m "refactor: share top band and waveform in live view"
```

---

### Task 5: Live row hold-to-jump traversal

**Files:**
- Modify: `FitnessPlaylistApp/Features/Live/LiveTransport.swift`
- Modify: `FitnessPlaylistApp/Features/Live/LiveView.swift`
- Test: `FitnessPlaylistAppTests/LiveTests.swift`

**Interfaces:**
- `LiveViewModel`:
  - `func canJump(to entryID: UUID) -> Bool`
  - `func jump(to entryID: UUID)`
- Rules: playable entry (not tombstone, has program chunks); allowed playing or paused; preserves playing vs paused (playing continues; paused stays paused at entry start and never autoplays); inert when `.complete`; resets `requiresRestoreBeforeResume` when jumping from relaunch-restored hold.

- [ ] **Step 1: Write failing tests**

In `LiveTests.swift` add:

```swift
func testJumpToEntryWhilePlayingAndPaused() throws {
    let engine = FakeEngine()
    let journal = try makeJournal()
    let trackA = makeTrack(title: "A", durationSeconds: 30)
    let trackB = makeTrack(title: "B", durationSeconds: 30)
    let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
    let entryB = makeEntry(playlistID: playlistID, trackID: trackB.id, position: 1,
        join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false))
    let program = buildProgram(entries: [entryA, entryB], tracks: [trackA, trackB])
    let vm = makeViewModel(program: program, engine: engine, journal: journal)

    vm.beginLive() // paused at A
    XCTAssertEqual(vm.currentProgramEntryID, entryA.id)
    XCTAssertTrue(vm.canJump(to: entryB.id))
    vm.jump(to: entryB.id)
    XCTAssertEqual(vm.currentProgramEntryID, entryB.id)
    XCTAssertEqual(vm.currentEffectivePosition, 0, accuracy: 0.001)
    XCTAssertEqual(engine.playCount, 0, "jump while paused must not autoplay")

    vm.resume()
    XCTAssertEqual(vm.state, .playing)
    vm.jump(to: entryA.id)
    XCTAssertEqual(vm.currentProgramEntryID, entryA.id)
    XCTAssertEqual(engine.jumpCalls.last, 0, "playing jump lands on entry A's first chunk")
}

func testJumpInertForTombstoneAndComplete() throws {
    let engine = FakeEngine()
    let journal = try makeJournal()
    let trackA = makeTrack(title: "A", durationSeconds: 10)
    let trackB = makeTrack(title: "B", durationSeconds: 10)
    let missing = makeTrack(title: "Missing", durationSeconds: 10, status: .deleted)
    let entryA = makeEntry(playlistID: playlistID, trackID: trackA.id, position: 0)
    let entryMissing = makeEntry(playlistID: playlistID, trackID: missing.id, position: 1)
    let entryB = makeEntry(playlistID: playlistID, trackID: trackB.id, position: 2,
        join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false))
    let entries = [entryA, entryMissing, entryB]
    let tracks = [trackA, missing, trackB]
    let program = buildProgram(entries: entries, tracks: tracks, skipUnavailable: true)
    let traversal = LiveTraversal.make(
        program: program,
        playlistEntries: entries,
        tracks: Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) }),
        skipUnavailable: true
    )
    let vm = makeViewModel(program: program, engine: engine, journal: journal, traversal: traversal)
    vm.beginLive()
    XCTAssertFalse(vm.canJump(to: entryMissing.id))
    vm.jump(to: entryMissing.id)
    XCTAssertEqual(vm.currentProgramEntryID, entryA.id)

    vm.resume()
    engine.currentItemIndex = program.items.count - 1
    engine.currentPositionSeconds = program.items.last?.durationSeconds ?? 0
    engine.isPlaying = false
    vm.tick()
    XCTAssertEqual(vm.state, .complete)
    XCTAssertFalse(vm.canJump(to: entryA.id))
    vm.jump(to: entryA.id)
    XCTAssertEqual(vm.state, .complete)
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter LiveTests/testJump`
Expected: FAIL — methods missing.

- [ ] **Step 3: Implement LiveViewModel jump**

`canJump`: state != `.complete`, `traversal.entry(forEntryID:)` exists, `!isTombstone`, `!programItemIndices.isEmpty`, `first` chunk index valid.

`jump(to:)`: guard canJump. If `.playing`: `engine.jumpToItem(firstChunk)`, `refresh()`. If `.heldPaused`: preserve prior `holdKind` (keep interruption/userPaused/relaunchRestored; for relaunchRestored clear `requiresRestoreBeforeResume`), call `controller.prepareLive(playlistID: playlistID, program: program.items, startAt: firstChunk, positionSeconds: 0, reason: existing reason)` so the journal snapshot points to the new entry start; set state/holdKind from mapped state (do not reset alarm to ready when prior kind was interruption), `lastPosition = (entryID, 0)`, `refresh()`. Never call `play()`.

- [ ] **Step 4: Wire row hold gesture in Live tracklist**

In `LiveView.tracklistRow`, for playable rows (`viewModel.canJump(to: row.id)`), attach `.onLongPressGesture(minimumDuration: 0.6, maximumDistance: 24, pressing:)` that drives `LiveHoldGestureState` progress (timer while pressing) and calls `viewModel.jump(to: row.id)` at threshold; show a visible progress fill/overlay while holding. Plain tap does nothing. Unavailable/tombstone rows get no gesture and remain inert. Add accessibility hint "Press and hold to jump to this Track". Existing Restart/Next hold controls stay.

- [ ] **Step 5: Run Live tests and build**

Run: `swift test --filter LiveTests` and `swift build`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add FitnessPlaylistApp/Features/Live/LiveTransport.swift FitnessPlaylistApp/Features/Live/LiveView.swift FitnessPlaylistAppTests/LiveTests.swift
git commit -m "feat: hold a live track row to jump there"
```

---

### Task 6: Edit hotkeys

**Files:**
- Create: `FitnessPlaylistApp/Features/Playlist/WorkspaceHotkeys.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift`
- Test: `FitnessPlaylistAppTests/WorkspaceHotkeysTests.swift`
- Test: `FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift`

**Interfaces:**
- `enum WorkspaceEditKeyCommand: Equatable { case previousEntry, nextEntry, seekBackward, seekForward, togglePlayPause }`
- `enum WorkspaceHotkeys { static func command(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isTextInput: Bool) -> WorkspaceEditKeyCommand? }`
- `struct WorkspaceHotkeyMonitor: NSViewRepresentable { let onCommand: (WorkspaceEditKeyCommand) -> Bool }`
- `PlaylistWorkspaceViewModel`: `@discardableResult func seekEdit(bySourceSeconds delta: Double) -> Bool`

- [ ] **Step 1: Write failing tests**

`WorkspaceHotkeysTests.swift`:

```swift
final class WorkspaceHotkeysTests: XCTestCase {
    func testArrowAndSpaceMapping() {
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 126, modifiers: [], isTextInput: false), .previousEntry)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 125, modifiers: [], isTextInput: false), .nextEntry)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 123, modifiers: [], isTextInput: false), .seekBackward)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 124, modifiers: [], isTextInput: false), .seekForward)
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 49, modifiers: [], isTextInput: false), .togglePlayPause)
    }

    func testTextInputAndModifiersAreIgnored() {
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 125, modifiers: [], isTextInput: true))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 49, modifiers: [], isTextInput: true))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 123, modifiers: [.command], isTextInput: false))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 123, modifiers: [.option], isTextInput: false))
        XCTAssertNil(WorkspaceHotkeys.command(keyCode: 123, modifiers: [.control], isTextInput: false))
        XCTAssertEqual(WorkspaceHotkeys.command(keyCode: 49, modifiers: [.function], isTextInput: false), .togglePlayPause)
    }
}
```

In `PlaylistWorkspaceViewModelTests.swift` add:

```swift
func testSeekEditByDeltaSnapsPastHardCutAndClamps() throws {
    let env = try makeEnvironment()
    let track = try importTrack(seconds: 30, frequency: 440, into: env)
    let playlist = try env.playlistRepository.createPlaylist(name: "Class")
    let entry = makeEntry(
        playlistID: playlist.id,
        trackID: track.id,
        position: 0,
        join: Join(mode: .hardCut, outSeconds: 0, inSeconds: 0, beatSnap: false)
    )
    let cut = PlaylistEdit(
        id: UUID(),
        playlistID: playlist.id,
        entryID: entry.id,
        kind: .hardCut,
        startSeconds: 10,
        endSeconds: 20,
        gainDB: 0
    )
    try save(playlist: playlist, entries: [entry], edits: [cut], into: env)
    let vm = makeViewModel(playlistID: playlist.id, environment: env)
    vm.selectEntry(id: entry.id)

    vm.setPlayhead(sourceSeconds: 8)
    XCTAssertTrue(vm.seekEdit(bySourceSeconds: 5))
    XCTAssertEqual(vm.playheadSourceSeconds, 10, accuracy: 0.001) // snaps to nearest cut edge
    XCTAssertEqual(vm.editPreview.sourcePosition, 10, accuracy: 0.001)
    XCTAssertTrue(vm.seekEdit(bySourceSeconds: -100))
    XCTAssertEqual(vm.playheadSourceSeconds, 0, accuracy: 0.001)

    vm.editPreview.togglePlay()
    XCTAssertTrue(vm.editPreview.isPlaying)
    XCTAssertTrue(vm.seekEdit(bySourceSeconds: 5))
    XCTAssertEqual(vm.playheadSourceSeconds, 5, accuracy: 0.001)
    XCTAssertTrue(vm.editPreview.isPlaying, "seek keeps preview playing")
    XCTAssertTrue(vm.seekEdit(bySourceSeconds: 100))
    XCTAssertEqual(vm.playheadSourceSeconds, 30, accuracy: 0.001) // clamps to track end
}

func testSeekEditWithoutSelectionDoesNothing() throws {
    let env = try makeEnvironment()
    let playlist = try env.playlistRepository.createPlaylist(name: "Class")
    let vm = makeViewModel(playlistID: playlist.id, environment: env)
    XCTAssertFalse(vm.seekEdit(bySourceSeconds: 5))
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter WorkspaceHotkeysTests` and `swift test --filter PlaylistWorkspaceViewModelTests/testSeekEdit`
Expected: FAIL — symbols missing.

- [ ] **Step 3: Implement command mapping and monitor**

`WorkspaceHotkeys.command` maps keyCodes 126/125/123/124/49; returns nil when `isTextInput`, or when `modifiers` contains `.command`, `.option`, or `.control`.

`WorkspaceHotkeyMonitor`: `NSViewRepresentable` wrapping a zero-cost `NSView`; install `NSEvent.addLocalMonitorForEvents(matching: .keyDown)`. Ignore unless event window is the view's window and `window.attachedSheet == nil`; treat `window.firstResponder is NSText` as text input (call command with `isTextInput: true`, passing event through). On non-nil command, call `onCommand`; if it returns true return nil (swallow), else pass event through. Remove monitor in `dismantleNSView` and on deinit.

- [ ] **Step 4: Implement view model seek and wire monitor**

`seekEdit(bySourceSeconds:)`: guard `mode == .edit`, `selectedEntryID != nil`, `waveformEditor.sourceDuration > 0`, delta finite; target = clamped `playheadSourceSeconds + delta` to `0...sourceDuration`; call `placeEditPlayhead(sourceSeconds: target)`; return true. `placeEditPlayhead` already snaps via `EditPreviewController.seek(toSourceTime:)` and preserves playing state.

Attach `WorkspaceHotkeyMonitor` to `editWorkspace` (`.background` or overlay) with switch: previous/next → `selectPreviousEntry`/`selectNextEntry`; seekBackward/Forward → `seekEdit(bySourceSeconds: ∓5)`; toggle → `viewModel.editPreview.togglePlay()`; return result (toggle returns true).

- [ ] **Step 5: Run tests**

Run: `swift test --filter WorkspaceHotkeysTests` and `swift test --filter PlaylistWorkspaceViewModelTests`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add FitnessPlaylistApp/Features/Playlist/WorkspaceHotkeys.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift FitnessPlaylistAppTests/WorkspaceHotkeysTests.swift FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift
git commit -m "feat: add edit workspace traversal and seek hotkeys"
```

---

### Task 7: Tracklist drag reorder with insertion indicator

**Files:**
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift`
- Test: `FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift`

**Interfaces:**
- `PlaylistWorkspaceViewModel`: `@discardableResult func moveEntry(id: UUID, beforeOrAfter targetID: UUID, after: Bool) -> Bool`

- [ ] **Step 1: Write failing tests**

Add to `PlaylistWorkspaceViewModelTests.swift`:

```swift
func testMoveEntryBeforeOrAfterTargetWithinAndAcrossRoles() throws {
    let env = try makeEnvironment()
    let track = try importTrack(seconds: 4, frequency: 440, into: env)
    let playlist = try env.playlistRepository.createPlaylist(name: "Class")
    let mainA = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 0)
    let mainB = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 1)
    let mainC = makeEntry(playlistID: playlist.id, trackID: track.id, role: .main, position: 2)
    let walkOut = makeEntry(playlistID: playlist.id, trackID: track.id, role: .walkOut, position: 3)
    try save(playlist: playlist, entries: [mainA, mainB, mainC, walkOut], into: env)
    let vm = makeViewModel(playlistID: playlist.id, environment: env)

    XCTAssertTrue(vm.moveEntry(id: mainC.id, beforeOrAfter: mainA.id, after: false))
    XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainC.id, mainA.id, mainB.id, walkOut.id])
    XCTAssertTrue(vm.moveEntry(id: mainA.id, beforeOrAfter: mainB.id, after: true))
    XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainC.id, mainB.id, mainA.id, walkOut.id])
    XCTAssertTrue(vm.moveEntry(id: mainB.id, beforeOrAfter: walkOut.id, after: true))
    XCTAssertEqual(vm.snapshot.entries.map(\.id), [mainC.id, mainA.id, walkOut.id, mainB.id])
    XCTAssertEqual(vm.snapshot.entries.map(\.role), [.main, .main, .walkOut, .walkOut])
    XCTAssertFalse(vm.moveEntry(id: mainA.id, beforeOrAfter: mainA.id, after: true))
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter PlaylistWorkspaceViewModelTests/testMoveEntryBeforeOrAfter`
Expected: FAIL — method missing.

- [ ] **Step 3: Implement view model method**

Guard source and target exist in snapshot and differ. Target role = target.role. `remaining = snapshot.entries.filter { $0.role == target.role && $0.id != id }`; `targetIndex = remaining.firstIndex(where: { $0.id == targetID }) ?? remaining.count`; `insertion = targetIndex + (after ? 1 : 0)`; return `moveEntry(id: id, toRole: target.role, index: insertion)`.

- [ ] **Step 4: Rework tracklist row drag source and drop**

In `TracklistRowView`:

- Remove the outer `Button`; render `rowContent` directly with `.contentShape(RoundedRectangle(cornerRadius: 8))`, `.onTapGesture { viewModel.selectEntry(id: row.id) }`, and `.draggable(PlaylistEntryDragPayload(entryIDs: [row.id]))`.
- Replace row `.dropDestination` with `.onDrop(of: [.playlistEntryID], delegate: TracklistRowDropDelegate(...))` using measured row height (GeometryReader) and `DropInfo.location.y` to decide before/after; `dropUpdated` sets `dropEdge` and returns `.move`; `performDrop` loads `PlaylistEntryDragPayload` via `itemProviders(for: [.playlistEntryID])` + `loadTransferable(type:)`, then calls `moveEntry(id: source, beforeOrAfter: row.id, after: dropEdge == .after)`, clears `dropEdge`, returns true.
- While `dropEdge != nil`, overlay a 2px accent insertion line at top (`before`) or bottom (`after`), not the whole-row dashed rectangle.
- Keep section-level handling: empty section drop keeps `Drop Tracks here`; Library payload add still goes through `dropDestination(for: LibraryTrackDragPayload.self)`; section-level entry payload fallback keeps `moveEntry(id:toRole:index:remaining.count)`. Ensure join chips stay independent controls.

- [ ] **Step 5: Run tests and build**

Run: `swift test --filter PlaylistWorkspaceViewModelTests` and `swift build`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceViewModel.swift FitnessPlaylistAppTests/PlaylistWorkspaceViewModelTests.swift
git commit -m "fix: drag-reorder playlist tracks with insertion indicator"
```

---

### Task 8: Native waveform popovers and wrapping audit

**Files:**
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift` (Edit top band waveform box if popover anchor lives there)
- Modify: `FitnessPlaylistApp/Features/Playlist/JoinEditorPopover.swift`
- Modify: `FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift` (`AddTracksPickerView`)
- Modify: `FitnessPlaylistApp/Features/Library/SourceFoldersPopover.swift`
- Modify: `FitnessPlaylistApp/Features/Library/AnalysisQueuePopover.swift`

**Interfaces:**
- `WorkspaceWaveformPopoverView(viewModel:popover:)` unchanged inputs; now presented in a native `.popover`.

- [ ] **Step 1: Convert waveform form card to native popover**

Remove the inline `WorkspaceWaveformPopoverView` ZStack overlay and material/background/shadow chrome from `WorkspaceWaveformPopoverView` (native popover supplies chrome). In the waveform box, place a 1×1 clear anchor positioned at `waveformPopoverAnchorNormalizedX` × box width and attach `.popover(isPresented: Binding(get: { viewModel.waveformPopover != nil }, set: { if !$0 { viewModel.dismissWaveformPopover(clearSelection: false) } }), attachmentAnchor: .rect(.bounds), arrowEdge: .bottom)` presenting `WorkspaceWaveformPopoverView(viewModel:, popover:).id(popover.id)`.

Keep selection menu, Edit choice, Cue, Segment, Level, Hard Cut forms and all existing view model calls unchanged.

- [ ] **Step 2: Fix wrapping/sizing**

- `WorkspaceWaveformPopoverView`: width ~340; all explanatory/hint texts wrap with `.fixedSize(horizontal: false, vertical: true)`; no fixed height.
- `JoinEditorPopover`: width ~340; hint text wraps; duration rows keep controls visible (let title wrap or shorten without clipping).
- `AddTracksPickerView`: ensure long/empty text wraps; width allows Cancel/Add buttons and track titles without clipping.
- Audit `SourceFoldersPopover` and `AnalysisQueuePopover`: remove/replace any fixed frame height that clips wrapped text; ensure long folder/error messages wrap and lists scroll instead of clipping.

- [ ] **Step 3: Build and run tests**

Run: `swift build` and `swift test`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
git add FitnessPlaylistApp/Features/Playlist/PlaylistWorkspaceView.swift FitnessPlaylistApp/Features/Playlist/PlaylistTransportStrip.swift FitnessPlaylistApp/Features/Playlist/JoinEditorPopover.swift FitnessPlaylistApp/Features/Playlist/PlaylistTracklistView.swift FitnessPlaylistApp/Features/Library/SourceFoldersPopover.swift FitnessPlaylistApp/Features/Library/AnalysisQueuePopover.swift
git commit -m "fix: present waveform forms in native popovers and wrap content"
```

---

### Task 9: Full verification and Paseo UX sweep

**Files:** none (verification only)

- [ ] **Step 1: Run full test suites**

Run: `swift test`
Expected: all tests PASS.
Run: `xcodebuild test -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'`
Expected: all tests PASS.

- [ ] **Step 2: Build and try the real app**

Build the app (`xcodebuild build -project FitnessPlaylistApp.xcodeproj -scheme FitnessPlaylistApp -destination 'platform=macOS'`). If a GUI session is available and launching is safe, open the built app and visually confirm: Edit/Live top band ~120px, no controls over waveform, no scrubber strip, resize handles persist, popovers float and wrap, track drag shows insertion line, Live hold-row jump, Edit hotkeys, catalog create/rename in place. Capture screenshots if possible.

- [ ] **Step 3: Delegate a separate Paseo UX sweep agent**

Spawn a separate Paseo agent (not this agent; use `paseo_create_agent` with the current/same provider model, title `UX sweep — workspace fixes`, detached) and give it: the spec path, the list of changes, and ask it to run a UX sweep against the real app if launchable (screenshots/vision confirmations) or the code otherwise. Wait for its report and relay findings to the user. Do not auto-fix sweep findings unless the user asks.

- [ ] **Step 4: Final commit if any verification fixes were needed**

```bash
git add -A
git commit -m "fix: address verification findings"
```
