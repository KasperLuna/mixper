import SwiftUI
import AppKit
import Combine

// MARK: - Read-only waveform model

/// Drives Live's read-only full-source waveform for the current logical entry.
/// Peaks are supplied by an injected loader (Task 15 wires the real store); a
/// tombstone or deleted/missing Track never receives peaks or Track data, and
/// switching entries clears the previous peaks before loading so stale audio
/// never renders under the wrong entry.
@MainActor
final class LiveWaveformModel: ObservableObject {
    let editor: WaveformEditorViewModel
    private let loadPeaks: (Track) -> WaveformPeaks?
    private var loadedKey: ReloadKey?
    private var isApplyingPlaybackPosition = false
    private var playheadCancellable: AnyCancellable?

    /// Forwards pointer-originated editor playhead changes. Programmatic
    /// playback-position syncs are suppressed so Live never feeds back.
    var onPlayheadScrubbed: ((Double) -> Void)?

    @Published private(set) var unavailableMessage: String?

    init(loadPeaks: @escaping (Track) -> WaveformPeaks?) {
        self.loadPeaks = loadPeaks
        self.editor = WaveformEditorViewModel(interactionMode: .playlist, isReadOnly: true)
        self.editor.allowsRangeSelection = false
        self.playheadCancellable = editor.$playheadSourceSeconds
            .dropFirst()
            .sink { [weak self] value in
                guard let self, !self.isApplyingPlaybackPosition else { return }
                self.onPlayheadScrubbed?(value)
            }
    }

    private func applyPlaybackPosition(_ seconds: Double) {
        guard abs(editor.playheadSourceSeconds - seconds) > 0.0001 else { return }
        isApplyingPlaybackPosition = true
        editor.playheadSourceSeconds = seconds
        isApplyingPlaybackPosition = false
    }

    private struct ReloadKey: Equatable {
        let entryID: UUID
        let track: Track?
        let isTombstone: Bool
        let edits: [PlaylistEdit]
        let sourceCues: [PlaylistCue]
        let segments: [TrackSegment]

        init(_ entry: LiveEntry) {
            self.entryID = entry.id
            self.track = entry.track
            self.isTombstone = entry.isTombstone
            self.edits = entry.edits
            self.sourceCues = entry.sourceCues
            self.segments = entry.segments
        }
    }

    func update(entry: LiveEntry?, sourceSeconds: Double) {
        guard let entry else {
            loadedKey = nil
            unavailableMessage = nil
            clearEditor()
            return
        }
        let key = ReloadKey(entry)
        let playableTrack = playableTrack(for: entry)
        if loadedKey != key {
            loadedKey = key
            load(entry, playableTrack: playableTrack)
        } else if editor.peaks == nil, let track = playableTrack {
            // Analysis may finish after the entry opened; retry nil peaks while
            // the same entry stays current.
            editor.peaks = loadPeaks(track)
        }
        if let track = playableTrack {
            let duration = Double(track.durationFrames) / max(track.sampleRate, 1)
            let usableDuration = duration.isFinite && duration > 0 ? duration : editor.sourceDuration
            let clamped: Double
            if usableDuration > 0 {
                clamped = min(max(sourceSeconds, 0), usableDuration)
            } else {
                clamped = 0
            }
            applyPlaybackPosition(clamped)
        } else {
            applyPlaybackPosition(0)
        }
    }

    private func playableTrack(for entry: LiveEntry) -> Track? {
        guard !entry.isTombstone,
              let track = entry.track,
              track.status == .present else { return nil }
        return track
    }

    private func load(_ entry: LiveEntry, playableTrack track: Track?) {
        editor.isReadOnly = true
        editor.clearSelection()
        guard let track else {
            clearEditor()
            unavailableMessage = "Unavailable"
            return
        }
        unavailableMessage = nil
        editor.track = track
        editor.peaks = loadPeaks(track)
        editor.segments = entry.segments
        editor.cues = entry.sourceCues
        editor.edits = entry.edits
    }

    private func clearEditor() {
        editor.track = nil
        editor.peaks = nil
        editor.segments = []
        editor.cues = []
        editor.edits = []
        editor.isReadOnly = true
        applyPlaybackPosition(0)
        editor.clearSelection()
    }
}

// MARK: - User scroll monitor

/// Watches the enclosing `NSScrollView` for user-initiated live scrolling and
/// reports it so Live can pause auto-follow. Programmatic `scrollTo` does not
/// start a live scroll, so auto-follow never pauses itself.
struct UserScrollMonitor: NSViewRepresentable {
    let onUserScroll: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.onUserScroll = onUserScroll
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onUserScroll = onUserScroll
    }

    final class MonitorView: NSView {
        var onUserScroll: (() -> Void)?
        private var observers: [NSObjectProtocol] = []
        private weak var observedScrollView: NSScrollView?
        private var attachAttempts = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleAttach()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            scheduleAttach()
        }

        private func scheduleAttach() {
            attemptsResetIfDetached()
            DispatchQueue.main.async { [weak self] in self?.attachIfNeeded() }
        }

        private func attemptsResetIfDetached() {
            if window == nil { attachAttempts = 0 }
        }

        private func attachIfNeeded() {
            if let scrollView = enclosingScrollView {
                attach(to: scrollView)
                return
            }
            guard attachAttempts < 20 else { return }
            attachAttempts += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.attachIfNeeded()
            }
        }

        private func attach(to scrollView: NSScrollView) {
            guard observedScrollView !== scrollView else { return }
            detach()
            observedScrollView = scrollView
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSScrollView.willStartLiveScrollNotification,
                NSScrollView.didLiveScrollNotification
            ]
            for name in names {
                observers.append(
                    center.addObserver(
                        forName: name,
                        object: scrollView,
                        queue: .main
                    ) { [weak self] _ in
                        self?.onUserScroll?()
                    }
                )
            }
        }

        private func detach() {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
        }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }
}

// MARK: - Live view

struct LiveView: View {
    @ObservedObject var viewModel: LiveViewModel
    @ObservedObject var layout: WorkspaceLayoutStore
    @ObservedObject var onboarding: OnboardingStore
    let loadPeaks: (Track) -> WaveformPeaks?
    var onBack: (() -> Void)? = nil

    @StateObject private var waveform: LiveWaveformModel
    @State private var showsFirstLiveHint = false

    init(
        viewModel: LiveViewModel,
        layout: WorkspaceLayoutStore,
        loadPeaks: @escaping (Track) -> WaveformPeaks?,
        onboarding: OnboardingStore,
        onBack: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.layout = layout
        self.onboarding = onboarding
        self.loadPeaks = loadPeaks
        self.onBack = onBack
        _waveform = StateObject(wrappedValue: LiveWaveformModel(loadPeaks: loadPeaks))
    }

    var body: some View {
        let state = viewModel.viewState
        VStack(spacing: 0) {
            topBand(state: state)
            bannerRegion(state: state)
            if showsFirstLiveHint {
                firstLiveHintStrip
            }
            Rectangle()
                .fill(LivePalette.divider)
                .frame(height: 1)
            HStack(spacing: 0) {
                tracklist(state: state)
                    .frame(width: layout.sidebarWidth)
                WorkspaceResizeHandle(
                    axis: .width,
                    value: layout.sidebarWidth,
                    range: WorkspaceLayoutStore.sidebarWidthRange
                ) { newValue in
                    layout.sidebarWidth = newValue
                }
                cueSheet(state: state)
            }
        }
        .background(LivePalette.background)
        .foregroundStyle(LivePalette.text)
        .preferredColorScheme(.dark)
        .onAppear {
            if !onboarding.hasSeenLiveHint {
                showsFirstLiveHint = true
                onboarding.markLiveHintSeen()
            }
            waveform.onPlayheadScrubbed = { [weak viewModel] newValue in
                guard let viewModel,
                      viewModel.isScrubUnlocked,
                      abs(newValue - viewModel.currentSourceSeconds) > 0.001 else { return }
                _ = viewModel.scrub(toSourceTime: newValue)
            }
            syncWaveform()
        }
        .onChange(of: viewModel.currentProgramEntryID) { _, _ in syncWaveform() }
        .onChange(of: viewModel.currentSourceSeconds) { _, _ in syncWaveform() }
        .onChange(of: viewModel.info.traversal) { _, _ in syncWaveform() }
        .onChange(of: viewModel.isScrubUnlocked) { _, _ in syncWaveform() }
    }

    // MARK: Top band

    private func topBand(state: LiveViewState) -> some View {
        WorkspaceTopBand(height: $layout.topBandHeight, background: LivePalette.chrome) {
            VStack(spacing: 4) {
                if let onBack {
                    HStack(spacing: 8) {
                        Button(action: onBack) {
                            Label("Back to Playlists", systemImage: "chevron.left")
                                .labelStyle(.titleAndIcon)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 6)
                                .frame(minHeight: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Back to Playlists")
                        .accessibilityLabel("Back to Playlists")
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 8) {
                    controlColumn(state: state)
                    ZStack(alignment: .topTrailing) {
                        SharedWaveformPanel(
                            editor: waveform.editor,
                            isInteractive: state.isScrubUnlocked,
                            placeholderText: "No Track",
                            unavailableMessage: waveform.unavailableMessage
                        )
                        if viewModel.state != .complete, state.currentEntryID != nil {
                            LiveScrubLockButton(viewModel: viewModel)
                                .padding(8)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    LiveUnlockButton(viewModel: viewModel)
                }
                .frame(maxHeight: .infinity)

                HStack(spacing: 8) {
                    classRemainingView(state: state)
                    Spacer(minLength: 8)
                    LiveVolumeControl(viewModel: viewModel, isEnabled: state.canChangeVolume)
                    outputBadge(state: state)
                }
                .frame(height: 22)
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
    }

    private func controlColumn(state: LiveViewState) -> some View {
        HStack(spacing: 2) {
            LiveGlyphButton(
                systemName: state.isPlaying ? "pause.fill" : "play.fill",
                label: state.isPlaying ? "Pause" : "Play",
                helpText: state.isPlaying
                    ? "Pause playback"
                    : "Play from the current position",
                isDisabled: !state.canToggleTransport,
                action: { viewModel.togglePlayPause() }
            )

            LiveDuckButton(viewModel: viewModel, isEnabled: state.canDuck)

            LiveHoldGlyphButton(
                systemName: "arrow.counterclockwise",
                label: "Restart Track",
                helpText: "Hold to restart the current Track",
                isDisabled: !state.canRestart,
                holdSeconds: 0.6,
                action: { viewModel.restartCurrent() }
            )

            LiveHoldGlyphButton(
                systemName: "forward.end.fill",
                label: "Next Track",
                helpText: "Hold to jump to the next Track",
                isDisabled: !state.canNext,
                holdSeconds: 0.6,
                action: { viewModel.next() }
            )
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func classRemainingView(state: LiveViewState) -> some View {
        HStack(spacing: 6) {
            Text("\(state.classRemainingText) left")
                .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
            Text("class remaining")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LivePalette.muted)
        }
        .help("Class time remaining excludes Walk-in, Walk-out, and cut audio")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Class time remaining \(state.classRemainingText)")
    }

    @ViewBuilder
    private func outputBadge(state: LiveViewState) -> some View {
        HStack(spacing: 5) {
            Image(systemName: state.isWireless ? "exclamationmark.triangle.fill" : "cable.connector")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(state.isWireless ? LivePalette.caution : LivePalette.text)
                .accessibilityHidden(true)
            Text(state.isWireless
                ? "Wireless: \(state.outputName) · \(state.outputLatencyClass)"
                : "\(state.outputName) · \(state.outputLatencyClass)")
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            state.isWireless ? LivePalette.caution.opacity(0.16) : Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 6)
        )
        .overlay {
            if state.isWireless {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(LivePalette.caution.opacity(0.55))
            }
        }
        .help(state.isWireless
            ? "Wireless output \(state.outputName): \(state.outputLatencyClass). Cueing over wireless is not promised."
            : "Output: \(state.outputName) · \(state.outputLatencyClass)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.isWireless
            ? "Wireless output warning, \(state.outputName), \(state.outputLatencyClass)"
            : "Output \(state.outputName), \(state.outputLatencyClass)")
    }

    // MARK: First-Live hint

    private var firstLiveHintStrip: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MixperColors.info.foreground.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("First time in Live?")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(MixperColors.info.foreground.color)
                Text("Playback starts paused. Hold Restart/Next. Hold Duck to lower the music while you talk. Hold the lock to edit. Unlock the waveform before scrubbing.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MixperColors.info.foreground.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Got it") {
                showsFirstLiveHint = false
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(MixperColors.info.foreground.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .help("Dismiss the Live quick guide")
            .accessibilityLabel("Got it")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(MixperColors.info.surface.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(MixperColors.info.foreground.color.opacity(0.25))
                .frame(height: 1)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Banners

    @ViewBuilder
    private func bannerRegion(state: LiveViewState) -> some View {
        if state.cautionText != nil || state.banner.kind != .none {
            VStack(spacing: 0) {
                if let caution = state.cautionText {
                    cautionBanner(caution)
                }
                if state.banner.kind != .none {
                    statusBanner(state.banner)
                }
            }
        }
    }

    private func cautionBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(LivePalette.caution)
                .accessibilityHidden(true)
            Text("Unavailable tracks skipped: \(text)")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(LivePalette.text)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .background(LivePalette.caution.opacity(0.16))
        .overlay(alignment: .bottom) {
            Rectangle().fill(LivePalette.caution.opacity(0.4)).frame(height: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Caution, unavailable tracks skipped. \(text)")
    }

    private func statusBanner(_ banner: LiveBannerState) -> some View {
        HStack(spacing: 12) {
            Image(systemName: statusIcon(for: banner.kind))
                .font(.system(size: 18, weight: .bold))
                .accessibilityHidden(true)
            Text(banner.message ?? statusTitle(for: banner.kind))
                .font(.system(size: banner.isAlarm ? 17 : 15, weight: banner.isAlarm ? .bold : .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if banner.canResume {
                Button {
                    viewModel.resume()
                } label: {
                    Label("Resume", systemImage: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                .help("Resume playback from the held position")
                .accessibilityLabel("Resume playback")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .background(
            banner.isAlarm ? LivePalette.alarm.opacity(0.26) : Color.white.opacity(0.07)
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(banner.isAlarm ? LivePalette.alarm : LivePalette.muted.opacity(0.5))
                .frame(width: 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(bannerAccessibilityText(banner))
    }

    private func statusIcon(for kind: LiveBannerKind) -> String {
        switch kind {
        case .none: return "play.circle"
        case .readyPaused, .paused: return "pause.circle.fill"
        case .interruption, .restoredHold: return "exclamationmark.triangle.fill"
        case .complete: return "checkmark.circle.fill"
        }
    }

    private func statusTitle(for kind: LiveBannerKind) -> String {
        switch kind {
        case .none: return ""
        case .readyPaused: return "Paused — press Play to start."
        case .paused: return "Paused"
        case .interruption: return "Playback paused"
        case .restoredHold: return "Session restored — paused"
        case .complete: return "Class complete."
        }
    }

    private func bannerAccessibilityText(_ banner: LiveBannerState) -> String {
        let title = banner.isAlarm ? "Paused" : statusTitle(for: banner.kind)
        return "\(title). \(banner.message ?? "")"
    }

    // MARK: Waveform

    private var currentEntry: LiveEntry? {
        guard let id = viewModel.currentProgramEntryID else { return nil }
        return viewModel.entries.first { $0.id == id }
    }

    private func syncWaveform() {
        waveform.update(
            entry: currentEntry,
            sourceSeconds: viewModel.currentSourceSeconds
        )
        waveform.editor.isReadOnly = !(
            viewModel.isScrubUnlocked && viewModel.state != .complete
        )
    }

    private static let roleOrder: [PlaylistEntryRole] = [.walkIn, .main, .walkOut]

    private func roleSectionHeader(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .heavy))
                .tracking(0.9)
                .foregroundStyle(LivePalette.muted)
            Rectangle()
                .fill(LivePalette.divider)
                .frame(height: 1)
        }
        .padding(.top, 8)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) section")
    }

    // MARK: Tracklist

    private func tracklist(state: LiveViewState) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Tracks")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LivePalette.muted)
                Spacer(minLength: 0)
                Text("\(state.entries.count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LivePalette.muted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Self.roleOrder, id: \.rawValue) { role in
                        let rows = state.entries.filter { $0.role == role }
                        if !rows.isEmpty {
                            roleSectionHeader(role.displayName.uppercased())
                            ForEach(rows) { row in
                                tracklistRow(row)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .background(LivePalette.sidebar)
    }

    private func tracklistRow(_ row: LiveTracklistRow) -> some View {
        LiveHoldToJumpRow(
            canJump: viewModel.canJump(to: row.id),
            onJump: { viewModel.jump(to: row.id) },
            showsHoldLabel: !row.isCurrent
        ) {
            tracklistRowContent(row)
        }
    }

    private func tracklistRowContent(_ row: LiveTracklistRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if row.isCurrent {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .accessibilityHidden(true)
                }
                Text(row.title)
                    .font(.system(size: 16, weight: row.isCurrent ? .bold : .semibold))
                    .lineLimit(2)
                Spacer(minLength: 4)
                if row.isUnavailable {
                    Text("Unavailable")
                        .font(.system(size: 10, weight: .heavy))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(LivePalette.caution.opacity(0.28), in: Capsule())
                        .overlay(Capsule().strokeBorder(LivePalette.caution.opacity(0.7)))
                }
            }
            if !row.subtitle.isEmpty {
                Text(row.subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .foregroundStyle(
                        row.isCurrent
                            ? MixperColors.liveCurrentRowSecondaryText.color
                            : LivePalette.text.opacity(0.74)
                    )
            }
            HStack(spacing: 6) {
                Text(row.roleLabel)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(
                        row.isCurrent
                            ? MixperColors.liveCurrentRowSecondaryText.color
                            : LivePalette.muted
                    )
                Text(row.effectiveDurationText)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(
                        row.isCurrent
                            ? MixperColors.liveCurrentRowSecondaryText.color
                            : LivePalette.muted
                    )
                if row.isCurrent {
                    Text("Now playing")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.2), in: Capsule())
                }
            }
            if let gain = row.autoGainDB {
                Text("Auto \(String(format: "%+.1f", gain)) dB")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(
                        row.isCurrent
                            ? MixperColors.liveCurrentRowSecondaryText.color
                            : LivePalette.muted
                    )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .foregroundStyle(
            row.isCurrent
                ? MixperColors.liveCurrentRowText.color
                : LivePalette.text
        )
        .background(
            row.isCurrent
                ? MixperColors.liveCurrentRowBackground.color
                : (row.isUnavailable ? LivePalette.caution.opacity(0.14) : Color.clear),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(alignment: .leading) {
            if row.isCurrent {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(MixperColors.liveCurrentRowStripe.color)
                    .frame(width: 3)
                    .padding(.vertical, 6)
            }
        }
        .overlay {
            if row.isUnavailable && !row.isCurrent {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(LivePalette.caution.opacity(0.55), lineWidth: 1)
            }
        }
        .opacity(row.isUnavailable && !row.isCurrent ? 0.92 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tracklistAccessibilityLabel(row))
    }

    private func tracklistAccessibilityLabel(_ row: LiveTracklistRow) -> String {
        var parts: [String] = [row.title, row.roleLabel, row.effectiveDurationText]
        if row.isUnavailable { parts.append("Unavailable") }
        if row.isCurrent { parts.append("Now playing") }
        if let gain = row.autoGainDB {
            parts.append("Auto Normalize \(String(format: "%+.1f", gain)) dB")
        }
        if !row.subtitle.isEmpty { parts.append(row.subtitle) }
        return parts.joined(separator: ", ")
    }

    // MARK: Cue sheet

    private func cueSheet(state: LiveViewState) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    UserScrollMonitor(onUserScroll: {
                        viewModel.noteManualScroll()
                    })
                    .frame(width: 0, height: 0)

                    ForEach(Self.roleOrder, id: \.rawValue) { role in
                        let entries = state.cueSheet.filter { $0.role == role }
                        if !entries.isEmpty {
                            roleSectionHeader(role.displayName.uppercased())
                            ForEach(entries) { entry in
                                cueSheetSection(entry)
                                    .id(entry.id)
                                Rectangle()
                                    .fill(LivePalette.divider)
                                    .frame(height: 1)
                            }
                        }
                    }
                    Color.clear.frame(height: 220)
                }
                .padding(.horizontal, 24)
            }
            .onAppear {
                follow(proxy, entryID: state.currentEntryID, animated: false)
            }
            .onChange(of: viewModel.currentProgramEntryID) { _, newID in
                guard viewModel.autoFollowActive else { return }
                follow(proxy, entryID: newID, animated: true)
            }
            .onChange(of: viewModel.autoFollowActive) { _, active in
                guard active else { return }
                follow(proxy, entryID: viewModel.currentProgramEntryID, animated: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LivePalette.background)
    }

    private func follow(_ proxy: ScrollViewProxy, entryID: UUID?, animated: Bool) {
        guard let entryID else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(entryID, anchor: .top)
            }
        } else {
            proxy.scrollTo(entryID, anchor: .top)
        }
    }

    @ViewBuilder
    private func cueSheetSection(_ entry: LiveCueSheetEntry) -> some View {
        if entry.isCurrent {
            currentCueSheetSection(entry)
        } else {
            otherCueSheetSection(entry)
        }
    }

    private func currentCueSheetSection(_ entry: LiveCueSheetEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("NOW PLAYING")
                    .font(.system(size: 12, weight: .heavy))
                    .tracking(1.3)
                    .foregroundStyle(LivePalette.muted)
                Text(entry.roleLabel)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LivePalette.muted)
                Spacer(minLength: 8)
                Text("\(timeText(entry.remainingSeconds)) left")
                    .font(.system(size: 14, weight: .bold).monospacedDigit())
                    .foregroundStyle(LivePalette.muted)
                    .accessibilityLabel("Track time remaining \(timeText(entry.remainingSeconds))")
            }
            Text(entry.title)
                .font(.system(size: 30, weight: .bold))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if !entry.subtitle.isEmpty {
                Text(entry.subtitle)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(LivePalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let caution = entry.cautionText {
                Label(caution, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(LivePalette.caution)
            }
            if let gain = entry.autoGainDB {
                Text("Auto \(String(format: "%+.1f", gain)) dB")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LivePalette.muted)
                    .accessibilityLabel("Auto Normalize \(String(format: "%+.1f", gain)) dB")
            }
            if !entry.heroText.isEmpty {
                heroRow(entry)
            }
            if let next = nextLineText(for: entry) {
                Text(next)
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LivePalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entry.cues.isEmpty {
                Text("No Cues for this entry.")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(LivePalette.muted)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(entry.cues) { cue in
                        cueRow(cue, isCurrentEntry: true)
                    }
                }
            }
        }
        .padding(.vertical, 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now playing \(entry.title)")
    }

    private func heroRow(_ entry: LiveCueSheetEntry) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                if let tag = entry.activeCueTag {
                    TagChip(tag: tag)
                }
                Text(entry.heroText)
                    .font(.system(size: 28, weight: .bold))
                    .minimumScaleFactor(0.7)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Current cue \(entry.heroText)")
            }
            Spacer(minLength: 8)
            if let remaining = entry.activeCueRemainingSeconds {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(timeText(remaining))
                        .font(.system(size: 54, weight: .bold).monospacedDigit())
                    Text("cue left")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(LivePalette.muted)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cue time remaining \(timeText(remaining))")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
    }

    private func otherCueSheetSection(_ entry: LiveCueSheetEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.title)
                    .font(.system(size: 19, weight: .semibold))
                Spacer(minLength: 8)
                Text(entry.roleLabel)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LivePalette.muted)
            }
            if !entry.subtitle.isEmpty {
                Text(entry.subtitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(LivePalette.muted)
                    .lineLimit(2)
            }
            if !entry.brief.isEmpty && entry.brief != entry.subtitle {
                Text(entry.brief)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(LivePalette.muted)
                    .lineLimit(2)
            }
            if let caution = entry.cautionText {
                Label(caution, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(LivePalette.caution)
            }
            if let gain = entry.autoGainDB {
                Text("Auto \(String(format: "%+.1f", gain)) dB")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LivePalette.muted)
            }
            ForEach(entry.cues) { cue in
                cueRow(cue, isCurrentEntry: false)
            }
        }
        .padding(.vertical, 14)
        .opacity(entry.isUnavailable ? 0.74 : 0.55)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            entry.isUnavailable
                ? "\(entry.title), Unavailable"
                : entry.title
        )
    }

    private func cueRow(_ cue: LiveCueRow, isCurrentEntry: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(cue.timeText)
                .font(.system(size: isCurrentEntry ? 17 : 15, weight: .medium).monospacedDigit())
                .foregroundStyle(LivePalette.muted)
                .frame(width: 58, alignment: .leading)
            if cue.isActive {
                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .accessibilityLabel("Active cue")
            }
            Text(cue.displayText)
                .font(.system(
                    size: isCurrentEntry ? (cue.isActive ? 25 : 22) : 18,
                    weight: cue.isActive ? .bold : .medium
                ))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let tag = cue.tag {
                TagChip(tag: tag)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44, alignment: .leading)
        .background(
            cue.isActive ? Color.white.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay {
            if cue.isActive {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(LivePalette.accent.opacity(0.75), lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(cue.isActive ? "Active cue" : "Cue") at \(cue.timeText), \(cue.displayText)\(cue.tag.map { ", \($0.label)" } ?? "")"
        )
    }

    private func nextLineText(for entry: LiveCueSheetEntry) -> String? {
        if let nextCueText = entry.nextCueText {
            return "Next: \(nextCueText) in \(timeText(entry.nextCueInSeconds ?? 0))"
        }
        if let nextSong = entry.nextSongTitle {
            return "Next song in \(timeText(entry.nextSongInSeconds ?? 0)): \(nextSong)"
        }
        if entry.isCurrent {
            return "Class ends in \(timeText(entry.remainingSeconds))"
        }
        return nil
    }

    private func timeText(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(seconds, 0) : 0
        let total = Int(value.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Palette

private enum LivePalette {
    static let background = BrandPalette.liveBackground
    static let chrome = BrandPalette.liveChrome
    static let sidebar = BrandPalette.liveSidebar
    static let panel = BrandPalette.livePanel
    static let text = Color.white
    static let muted = Color.white.opacity(0.62)
    static let accent = BrandPalette.accent
    static let caution = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let alarm = BrandPalette.alarm
    static let divider = Color.white.opacity(0.12)
}

private struct LiveHoldMicroLabel: View {
    var body: some View {
        Text("HOLD")
            .font(.system(size: 9, weight: .heavy))
            .tracking(0.4)
            .foregroundStyle(Color.white.opacity(0.9))
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(Color.black.opacity(0.55), in: Capsule())
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct LiveHoldToJumpRow<Content: View>: View {
    let canJump: Bool
    let onJump: () -> Void
    var showsHoldLabel: Bool = true
    @ViewBuilder let content: () -> Content

    @State private var gesture = LiveHoldGestureState()
    @State private var timer: Timer?

    private static var holdSeconds: TimeInterval { 0.6 }

    var body: some View {
        if canJump {
            rowBody
                .contentShape(Rectangle())
                .onLongPressGesture(
                    minimumDuration: Self.holdSeconds,
                    maximumDistance: 24,
                    pressing: { pressing in
                        if pressing {
                            beginHold()
                        } else {
                            endHold()
                        }
                    },
                    perform: { fireIfNeeded() }
                )
                .onDisappear {
                    stopTimer()
                    gesture.end()
                }
                .help("Press and hold to jump to this Track")
                .accessibilityHint("Press and hold to jump to this Track")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    onJump()
                }
                .accessibilityAction(named: Text("Jump to Track")) {
                    onJump()
                }
        } else {
            rowBody
        }
    }

    private var rowBody: some View {
        content()
            .overlay(alignment: .bottomTrailing) {
                if canJump && showsHoldLabel && gesture.progress <= 0 {
                    Text("Hold to jump")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(LivePalette.muted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                        .padding(.trailing, 8)
                        .padding(.bottom, 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if gesture.progress > 0 {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.16 * gesture.progress))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if gesture.progress > 0 {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(Color.white.opacity(0.85))
                            .frame(
                                width: proxy.size.width * CGFloat(min(max(gesture.progress, 0), 1)),
                                height: 3
                            )
                    }
                    .frame(height: 3)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                    .allowsHitTesting(false)
                }
            }
    }

    private func beginHold() {
        guard canJump, !gesture.isPressed else { return }
        gesture.begin(at: Date())
        stopTimer()
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            Task { @MainActor in tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard gesture.isPressed, !gesture.hasFired else {
            stopTimer()
            return
        }
        if gesture.advance(to: Date(), duration: Self.holdSeconds) {
            stopTimer()
            onJump()
        }
    }

    private func fireIfNeeded() {
        guard canJump, gesture.isPressed, !gesture.hasFired else { return }
        gesture.markFired()
        stopTimer()
        onJump()
    }

    private func endHold() {
        stopTimer()
        gesture.end()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

// MARK: - Hold gesture state

private struct LiveVolumeControl: View {
    @ObservedObject var viewModel: LiveViewModel
    let isEnabled: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: viewModel.volumeDB <= -30 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LivePalette.muted)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { viewModel.volumeDB },
                    set: { viewModel.setVolume($0) }
                ),
                in: -40...0,
                step: 1
            )
            .controlSize(.small)
            .frame(width: 92)
            .accessibilityLabel("Playback volume")
            .accessibilityValue(String(format: "%+.0f dB", viewModel.volumeDB))
            Text(String(format: "%+.0f dB", viewModel.volumeDB))
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(LivePalette.muted)
                .frame(width: 42, alignment: .trailing)
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
        .help(isEnabled ? "Playback volume" : "Volume is adjustable while playing")
    }
}

/// Small lock toggle on the waveform's right side. Unlocked lets click/drag
/// move the current Entry's playhead; locked keeps the waveform read-only.
private struct LiveScrubLockButton: View {
    @ObservedObject var viewModel: LiveViewModel

    var body: some View {
        Button {
            viewModel.toggleScrubUnlock()
        } label: {
            Image(systemName: viewModel.isScrubUnlocked ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    viewModel.isScrubUnlocked ? Color.white : LivePalette.muted
                )
                .frame(width: 26, height: 26)
                .background(
                    viewModel.isScrubUnlocked
                        ? LivePalette.accent.opacity(0.92)
                        : Color.black.opacity(0.45),
                    in: Circle()
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            viewModel.isScrubUnlocked
                                ? LivePalette.accent
                                : Color.white.opacity(0.25),
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .help(
            viewModel.isScrubUnlocked
                ? "Scrubbing unlocked — click or drag the waveform to move the playhead"
                : "Unlock to move the playhead"
        )
        .accessibilityLabel("Scrub lock")
        .accessibilityValue(viewModel.isScrubUnlocked ? "Unlocked" : "Locked")
        .accessibilityHint(
            viewModel.isScrubUnlocked
                ? "Click or drag the waveform to move the playhead, then lock again"
                : "Toggle to enable moving the playhead"
        )
    }
}

/// Pure press/hold latch used by Live's hold-to-fire controls (Restart, Next)
/// and the hold-to-edit unlock. Once a press fires it stays latched as fired
/// until `end()` (finger release), so continued drag events during the same
/// press can never re-arm or fire the action a second time.
struct LiveHoldGestureState: Equatable {
    private(set) var isPressed = false
    private(set) var hasFired = false
    private(set) var startedAt: Date?
    private(set) var progress: Double = 0

    mutating func begin(at date: Date) {
        guard !isPressed else { return }
        isPressed = true
        hasFired = false
        startedAt = date
        progress = 0
    }

    /// Advances the hold. Returns true exactly once when `duration` is reached
    /// during this press; further calls while still pressed return false.
    @discardableResult
    mutating func advance(to date: Date, duration: TimeInterval) -> Bool {
        guard isPressed, !hasFired, let startedAt else { return false }
        let elapsed = max(date.timeIntervalSince(startedAt), 0)
        let threshold = max(duration, 0.05)
        progress = min(max(elapsed / threshold, 0), 1)
        if elapsed >= threshold {
            hasFired = true
            progress = 1
            return true
        }
        return false
    }

    /// Latches an externally-timed hold (the unlock hold is timed by
    /// `LiveViewModel`) so the same press cannot begin again.
    mutating func markFired() {
        guard isPressed else { return }
        hasFired = true
        progress = 1
    }

    mutating func updateProgress(_ value: Double) {
        guard isPressed, !hasFired else { return }
        progress = min(max(value, 0), 1)
    }

    mutating func end() {
        isPressed = false
        hasFired = false
        startedAt = nil
        progress = 0
    }
}

// MARK: - Glyph controls

struct LiveGlyphButton: View {
    let systemName: String
    let label: String
    let helpText: String
    var isDisabled: Bool = false
    var isActive: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .background(
                    (isHovered || isActive) && !isDisabled
                        ? Color.white.opacity(0.16)
                        : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.35 : 1)
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(label)
    }
}

private struct LiveDuckButton: View {
    @ObservedObject var viewModel: LiveViewModel
    let isEnabled: Bool

    @State private var isHeld = false

    var body: some View {
        Image(systemName: isHeld ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: 18, weight: .semibold))
            .frame(minWidth: 44, minHeight: 44)
            .overlay(alignment: .bottomTrailing) {
                if isEnabled {
                    LiveHoldMicroLabel()
                }
            }
            .contentShape(Rectangle())
            .background(
                isHeld ? Color.white.opacity(0.24) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .opacity(isEnabled ? 1 : 0.35)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard isEnabled, !isHeld else { return }
                        isHeld = true
                        viewModel.duckHeld(true)
                    }
                    .onEnded { _ in
                        guard isHeld else { return }
                        isHeld = false
                        viewModel.duckHeld(false)
                    }
            )
            .onDisappear {
                if isHeld {
                    isHeld = false
                    viewModel.duckHeld(false)
                }
            }
            .help("Hold to duck — release to restore volume")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isHeld ? "Ducking" : "Hold to Duck")
            .accessibilityHint("Press and hold to lower the volume; release to restore")
            .accessibilityAddTraits(.isButton)
    }
}

private struct LiveHoldGlyphButton: View {
    let systemName: String
    let label: String
    let helpText: String
    let isDisabled: Bool
    let holdSeconds: Double
    let action: () -> Void

    @State private var gesture = LiveHoldGestureState()
    @State private var timer: Timer?

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(isDisabled ? 0.03 : 0.06))
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.white.opacity(0.24))
                    .frame(width: proxy.size.width * CGFloat(min(max(gesture.progress, 0), 1)))
            }
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
        }
        .frame(width: 44, height: 44)
        .overlay(alignment: .bottomTrailing) {
            if !isDisabled {
                LiveHoldMicroLabel()
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .opacity(isDisabled ? 0.35 : 1)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in beginHold() }
                .onEnded { _ in endHold() }
        )
        .onDisappear {
            stopTimer()
            gesture.end()
        }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityHint(helpText)
        .accessibilityAddTraits(.isButton)
    }

    private func beginHold() {
        guard !isDisabled, !gesture.isPressed else { return }
        gesture.begin(at: Date())
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { _ in
            Task { @MainActor in tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard gesture.isPressed, !gesture.hasFired else {
            stopTimer()
            return
        }
        if gesture.advance(to: Date(), duration: holdSeconds) {
            stopTimer()
            action()
        }
    }

    private func endHold() {
        stopTimer()
        gesture.end()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

private struct LiveUnlockButton: View {
    @ObservedObject var viewModel: LiveViewModel

    @State private var gesture = LiveHoldGestureState()
    @State private var timer: Timer?

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(0.08))
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 8)
                    .fill(LivePalette.accent.opacity(0.6))
                    .frame(
                        width: proxy.size.width * CGFloat(min(max(displayProgress, 0), 1))
                    )
            }
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 15, weight: .semibold))
                Text("Hold to edit")
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
        }
        .frame(width: 136, height: 44)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(LivePalette.accent.opacity(0.6))
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in beginHold() }
                .onEnded { _ in endHold() }
        )
        .onDisappear {
            stopTimer()
            if viewModel.isUnlocking {
                viewModel.cancelUnlockHold()
            }
            gesture.end()
        }
        .help("Hold to edit — press and hold for 1.2 seconds to return to Edit")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold to edit")
        .accessibilityValue("\(Int((displayProgress * 100).rounded()))% held")
        .accessibilityHint("Press and hold for 1.2 seconds to return to Edit")
        .accessibilityAddTraits(.isButton)
    }

    private var displayProgress: Double {
        gesture.isPressed ? gesture.progress : viewModel.unlockProgress
    }

    private func beginHold() {
        guard !gesture.isPressed, !viewModel.isUnlocking else { return }
        gesture.begin(at: Date())
        viewModel.beginUnlockHold()
        stopTimer()
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            Task { @MainActor in tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard gesture.isPressed, !gesture.hasFired else {
            stopTimer()
            return
        }
        if viewModel.continueUnlockHold() {
            gesture.markFired()
            stopTimer()
        } else {
            gesture.updateProgress(viewModel.unlockProgress)
        }
    }

    private func endHold() {
        stopTimer()
        if viewModel.isUnlocking {
            viewModel.cancelUnlockHold()
        }
        gesture.end()
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
