import SwiftUI
import Combine
import AppKit

/// Live mode kiosk. Hard read-only: the only way out is a >=1.2 s hold on the
/// unlock control. Dark-first, large type (>=24 pt) and large targets
/// (>=44 pt), and every state carries an icon + label, never color alone.
/// Single-window by design; the projector/TV is an OS display mirror.
struct LiveView: View {
    @ObservedObject var viewModel: LiveViewModel

    @State private var unlockHeld = false
    private let unlockTick = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                topBar
                banner
                entryList
                bottomBar
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
        .background(
            UserScrollMonitor { viewModel.noteManualScroll() }
                .allowsHitTesting(false)
        )
        .onReceive(unlockTick) { _ in
            if unlockHeld { _ = viewModel.continueUnlockHold() }
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("LIVE")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(3)
                        .foregroundStyle(.white.opacity(0.55))
                    Text(viewModel.info.playlistName)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                }
                Spacer(minLength: 12)
                classClock
                outputBadge
            }
            HStack(spacing: 12) {
                transportButton(
                    viewModel.canResume ? "Resume" : "Pause",
                    viewModel.canResume ? "play.fill" : "pause.fill",
                    enabled: viewModel.canToggleTransport
                ) {
                    viewModel.togglePlayPause()
                }
                duckButton
                HoldToConfirmButton(
                    title: "Restart",
                    systemImage: "arrow.counterclockwise",
                    enabled: viewModel.canRestart,
                    holdSeconds: 0.6
                ) {
                    viewModel.restartCurrent()
                }
                HoldToConfirmButton(
                    title: "Next",
                    systemImage: "forward.end.fill",
                    enabled: viewModel.canNext,
                    holdSeconds: 0.6
                ) {
                    viewModel.next()
                }
                Spacer(minLength: 0)
                unlockButton
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }

    private var classClock: some View {
        VStack(spacing: 2) {
            Text("CLASS LEFT")
                .font(.system(size: 24, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(.white.opacity(0.55))
            Text(liveTimeString(viewModel.classRemaining))
                .font(.system(size: 32, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .monospacedDigit()
        }
        .frame(minWidth: 150, minHeight: 64)
        .padding(.horizontal, 8)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    private var outputBadge: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: viewModel.output.isWireless ? "wifi.exclamationmark" : "hifispeaker.fill")
                .font(.system(size: 24, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.output.name)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white)
                Text(viewModel.output.isWireless
                     ? "Wireless — \(viewModel.output.latencyClass)"
                     : viewModel.output.latencyClass)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(viewModel.output.isWireless ? Color.orange : .white.opacity(0.6))
                if let segmentTitle = viewModel.segmentTitle,
                   let segmentRemaining = viewModel.segmentRemaining {
                    Text("\(segmentTitle) left \(liveTimeString(segmentRemaining))")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func transportButton(
        _ title: String,
        _ systemImage: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 24, weight: .semibold))
                Text(title)
                    .font(.system(size: 24, weight: .semibold))
            }
            .frame(minWidth: 92, minHeight: 64)
            .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.35))
        }
        .buttonStyle(.plain)
        .background(
            enabled ? Color.white.opacity(0.12) : Color.white.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .disabled(!enabled)
    }

    /// Momentary Duck (-12 dB). Press and hold; release restores the master.
    private var duckButton: some View {
        VStack(spacing: 6) {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 24, weight: .semibold))
            Text("Duck")
                .font(.system(size: 24, weight: .semibold))
        }
        .frame(minWidth: 92, minHeight: 64)
        .foregroundStyle(viewModel.canDuck ? Color.white : Color.white.opacity(0.35))
        .background(Color.white.opacity(viewModel.canDuck ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if viewModel.canDuck { viewModel.duckHeld(true) }
                }
                .onEnded { _ in viewModel.duckHeld(false) }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Momentary duck, minus 12 decibels while held")
    }

    /// Hold-to-confirm unlock. There are no partial edit affordances while the
    /// hold is pending; tapping shorter than 1.2 s cancels.
    private var unlockButton: some View {
        VStack(spacing: 4) {
            Image(systemName: viewModel.isUnlocking ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 24, weight: .semibold))
            Text("Hold to edit")
                .font(.system(size: 24, weight: .semibold))
            if viewModel.isUnlocking {
                ProgressView(value: viewModel.unlockProgress)
                    .frame(width: 80)
                    .tint(.orange)
            } else {
                Text("1.2 s")
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(minWidth: 108, minHeight: 64)
        .foregroundStyle(.white)
        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !unlockHeld else { return }
                    unlockHeld = true
                    viewModel.beginUnlockHold()
                }
                .onEnded { _ in
                    unlockHeld = false
                    viewModel.cancelUnlockHold()
                }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hold 1.2 seconds to edit and return to Build")
    }

    // MARK: - Banners

    @ViewBuilder private var banner: some View {
        if let reason = viewModel.heldReason {
            VStack(spacing: 12) {
                Label("Playback held", systemImage: "pause.circle.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                // Verbatim recovery reason: never recompute the time here, so
                // the banner cannot contradict the resume point.
                Text(reason)
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    viewModel.resume()
                } label: {
                    Label("Resume", systemImage: "play.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .frame(minWidth: 220, minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canResume)
            }
            .padding(18)
            .frame(maxWidth: 680)
            .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.orange.opacity(0.7), lineWidth: 1.5))
        } else if viewModel.isComplete {
            Label("Class complete", systemImage: "flag.checkered")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.25)))
        }
    }

    // MARK: - Whole-class list

    private var entryList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if viewModel.entries.isEmpty {
                        Text(viewModel.currentTitle.isEmpty ? "No cues for this class" : viewModel.currentTitle)
                            .font(.system(size: 32, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                    } else {
                        ForEach(viewModel.entries) { entry in
                            LiveEntryView(
                                entry: entry,
                                isCurrent: entry.id == viewModel.currentEntryIndex,
                                activeCueID: viewModel.activeCueID,
                                currentRemaining: viewModel.currentRemaining,
                                currentSourceSeconds: viewModel.currentSourceSeconds,
                                nextCue: viewModel.nextCue,
                                nextSongTitle: viewModel.nextSongTitle
                            )
                            .id(entry.id)
                        }
                    }
                }
                .padding(4)
            }
            .onChange(of: viewModel.currentEntryIndex, initial: true) { _, newValue in
                guard viewModel.autoFollowActive else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(newValue, anchor: .top)
                }
            }
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if viewModel.output.isWireless {
                Label(
                    "Wireless output (\(viewModel.output.latencyClass)) — timing may drift; wired is safer for cues.",
                    systemImage: "wifi.exclamationmark"
                )
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            volumeControl
            if !viewModel.info.notes.isEmpty {
                Text(viewModel.info.notes)
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
    }

    private var volumeControl: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 24))
                .foregroundStyle(.white.opacity(0.6))
            Text("Volume")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Slider(
                value: Binding(
                    get: { viewModel.volumeDB },
                    set: { viewModel.setVolume($0) }
                ),
                in: -30...0,
                step: 1
            )
            .frame(maxWidth: 320, minHeight: 44)
            .tint(.white)
            Text(String(format: "%.0f dB", viewModel.volumeDB))
                .font(.system(size: 24, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.8))
                .monospacedDigit()
                .frame(width: 110, alignment: .trailing)
        }
        .disabled(!viewModel.canChangeVolume)
        .opacity(viewModel.canChangeVolume ? 1 : 0.4)
    }
}

// MARK: - Entry views

private struct LiveEntryView: View {
    let entry: LiveEntry
    let isCurrent: Bool
    let activeCueID: UUID?
    let currentRemaining: Double
    let currentSourceSeconds: Double
    let nextCue: LiveCue?
    let nextSongTitle: String?

    var body: some View {
        if entry.isSilence {
            silenceRow
        } else if isCurrent {
            expandedCurrent
        } else {
            compactRow
        }
    }

    private var silenceRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
            VStack(alignment: .leading, spacing: 2) {
                if let segmentName = entry.segmentName, !segmentName.isEmpty {
                    Text("BLOCK  \(segmentName.uppercased())")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Text("Silence — \(liveTimeString(entry.durationSeconds))")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white.opacity(isCurrent ? 0.95 : 0.65))
            }
            Spacer(minLength: 0)
            if isCurrent {
                Label("NOW PLAYING", systemImage: "play.circle.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isCurrent ? Color.white.opacity(0.12) : Color.white.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isCurrent ? Color.orange.opacity(0.7) : Color.clear, lineWidth: 1.5)
        )
    }

    private var expandedCurrent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let segmentName = entry.segmentName, !segmentName.isEmpty {
                    Text("BLOCK  \(segmentName.uppercased())")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
                Label("NOW PLAYING", systemImage: "play.circle.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.orange)
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                    if !entry.subtitle.isEmpty {
                        Text(entry.subtitle)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("REMAINING")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(.white.opacity(0.55))
                    Text(liveTimeString(currentRemaining))
                        .font(.system(size: 44, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                }
            }
            if !entry.brief.isEmpty {
                Text(entry.brief)
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
            currentNextLine
            if !entry.cues.isEmpty {
                Divider().overlay(Color.white.opacity(0.18))
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entry.cues) { cue in
                        LiveCueRow(
                            cue: cue,
                            isActive: cue.id == activeCueID,
                            isOutsideCut: isOutsideCut(cue),
                            isDimmed: false
                        )
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.orange.opacity(0.7), lineWidth: 2))
    }

    @ViewBuilder private var currentNextLine: some View {
        if let nextCue {
            let remaining = max(nextCue.startSeconds - currentSourceSeconds, 0)
            let text = liveNextCueText(cue: nextCue, remaining: liveTimeString(remaining))
            Label("Next: \(text)", systemImage: "arrow.right.circle.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
        } else if let nextSongTitle {
            Label("Next: \(nextSongTitle)", systemImage: "forward.end.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        } else {
            Label("Last song", systemImage: "flag.checkered")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var compactRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let segmentName = entry.segmentName, !segmentName.isEmpty {
                    Text("BLOCK  \(segmentName.uppercased())")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer(minLength: 0)
                Text(liveTimeString(entry.durationSeconds))
                    .font(.system(size: 24, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                    .monospacedDigit()
            }
            Text(entry.title)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(2)
            if !entry.subtitle.isEmpty {
                Text(entry.subtitle)
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            if !entry.brief.isEmpty {
                Text(entry.brief)
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }
            ForEach(entry.cues) { cue in
                LiveCueRow(
                    cue: cue,
                    isActive: false,
                    isOutsideCut: isOutsideCut(cue),
                    isDimmed: true
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
    }

    private func isOutsideCut(_ cue: LiveCue) -> Bool {
        !cue.isEligible(for: entry)
    }

    private func cueLabel(_ cue: LiveCue) -> String {
        if !cue.label.isEmpty { return cue.label }
        return cue.tag.label.isEmpty ? "Cue" : cue.tag.label
    }
}

private struct LiveCueRow: View {
    let cue: LiveCue
    let isActive: Bool
    let isOutsideCut: Bool
    let isDimmed: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(liveTimeString(cue.startSeconds))
                .font(.system(size: 24, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.9))
                .monospacedDigit()
                .frame(minWidth: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    if isActive {
                        Label("NOW", systemImage: "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                    if !cue.tag.label.isEmpty {
                        Text(cue.tag.label.uppercased())
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    if isOutsideCut {
                        Text("OUTSIDE CUT")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                if !cue.note.isEmpty {
                    Text(cue.note)
                        .font(.system(size: 24))
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                } else if cue.tag.label.isEmpty && !cue.label.isEmpty {
                    Text(cue.label)
                        .font(.system(size: 24))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            isActive ? Color.orange.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isActive ? Color.orange.opacity(0.8) : Color.clear, lineWidth: 1.5)
        )
        .opacity(isDimmed || isOutsideCut ? 0.55 : 1)
    }
}

// MARK: - Hold-to-confirm button

private struct HoldToConfirmButton: View {
    let title: String
    let systemImage: String
    let enabled: Bool
    let holdSeconds: TimeInterval
    let action: () -> Void

    @State private var held = false
    @State private var startedAt: Date?
    @State private var progress: Double = 0
    private let tick = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .semibold))
            Text(title)
                .font(.system(size: 24, weight: .semibold))
            if held {
                ProgressView(value: progress)
                    .frame(width: 60)
                    .tint(.orange)
            } else {
                Text(String(format: "%.1f s", holdSeconds))
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(minWidth: 92, minHeight: 64)
        .foregroundStyle(enabled ? Color.white : Color.white.opacity(0.35))
        .background(
            enabled ? Color.white.opacity(0.12) : Color.white.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard enabled, !held else { return }
                    held = true
                    startedAt = Date()
                    progress = 0
                }
                .onEnded { _ in reset() }
        )
        .onReceive(tick) { _ in
            guard held, let startedAt else { return }
            let elapsed = Date().timeIntervalSince(startedAt)
            progress = min(max(elapsed / holdSeconds, 0), 1)
            if elapsed >= holdSeconds {
                reset()
                action()
            }
        }
        .disabled(!enabled)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hold \(String(format: "%.1f", holdSeconds)) seconds for \(title)")
    }

    private func reset() {
        held = false
        startedAt = nil
        progress = 0
    }
}

// MARK: - User scroll monitor

/// Local scroll-wheel monitor. Programmatic SwiftUI `scrollTo` never emits an
/// `NSEvent`, so only real user scrolling reaches this callback; events from
/// other windows are ignored.
private struct UserScrollMonitor: NSViewRepresentable {
    let onUserScroll: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.onUserScroll = onUserScroll
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.onUserScroll = onUserScroll
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        weak var view: NSView?
        var onUserScroll: @MainActor () -> Void = {}
        private var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                guard let self,
                      let window = self.view?.window,
                      event.window === window else {
                    return event
                }
                MainActor.assumeIsolated {
                    self.onUserScroll()
                }
                return event
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }
}

/// Next-cue line text: tag before the time and the note label after an em dash
/// when both exist, e.g. `Build in 0:20 — Chorus`; tag-only or note-only cues
/// keep the single label form.
func liveNextCueText(cue: LiveCue, remaining: String) -> String {
    let tagText = cue.tag.label
    let labelText = cue.label
    if !tagText.isEmpty {
        if labelText.isEmpty || labelText == tagText {
            return "\(tagText) in \(remaining)"
        }
        return "\(tagText) in \(remaining) — \(labelText)"
    }
    let text = labelText.isEmpty ? "Cue" : labelText
    return "\(text) in \(remaining)"
}

private func liveTimeString(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    return String(format: "%d:%02d", total / 60, total % 60)
}
