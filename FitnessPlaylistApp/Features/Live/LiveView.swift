import SwiftUI
import Combine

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
            VStack(spacing: 22) {
                header
                Spacer(minLength: 0)
                stage
                countdowns
                Spacer(minLength: 0)
                transport
                footer
            }
            .padding(32)
            .frame(maxWidth: 1100)
        }
        .preferredColorScheme(.dark)
        .onReceive(unlockTick) { _ in
            if unlockHeld { _ = viewModel.continueUnlockHold() }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("LIVE")
                    .font(.system(size: 24, weight: .bold))
                    .tracking(3)
                    .foregroundStyle(.white.opacity(0.55))
                Text(viewModel.info.playlistName)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Spacer()
            outputBadge
        }
    }

    private var outputBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: viewModel.output.isWireless ? "wifi.exclamationmark" : "hifispeaker.fill")
                .font(.system(size: 24, weight: .semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.output.name)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white)
                Text(viewModel.output.isWireless
                     ? "Wireless — \(viewModel.output.latencyClass)"
                     : viewModel.output.latencyClass)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(viewModel.output.isWireless ? Color.orange : .white.opacity(0.6))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Stage + banner

    private var stage: some View {
        VStack(spacing: 12) {
            banner
            Text("NOW PLAYING")
                .font(.system(size: 24, weight: .bold))
                .tracking(3)
                .foregroundStyle(.white.opacity(0.45))
            Text(viewModel.currentTitle)
                .font(.system(size: 46, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
            if let next = viewModel.nextTitle {
                Text("NEXT   \(next)")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            } else {
                Text(viewModel.isComplete ? "Class complete" : "Last item")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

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
            .padding(22)
            .frame(maxWidth: 620)
            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.15)))
        } else if viewModel.isComplete {
            Label("Class complete", systemImage: "flag.checkered")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.15)))
        }
    }

    // MARK: - Countdowns

    private var countdowns: some View {
        HStack(spacing: 16) {
            countdown("TRACK LEFT", viewModel.currentRemaining)
            if let segment = viewModel.segmentRemaining {
                countdown((viewModel.segmentTitle ?? "SEGMENT").uppercased(), segment)
            }
            countdown("CLASS LEFT", viewModel.classRemaining)
        }
    }

    private func countdown(_ label: String, _ seconds: Double) -> some View {
        VStack(spacing: 6) {
            Text(label)
                .font(.system(size: 24, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(.white.opacity(0.5))
            Text(timeString(seconds))
                .font(.system(size: 32, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .monospacedDigit()
        }
        .frame(minWidth: 150, minHeight: 84)
        .padding(.horizontal, 8)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Transport

    private var transport: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                transportButton("Back", "backward.end.fill", enabled: viewModel.canRestart) {
                    viewModel.restartCurrent()
                }
                transportButton(
                    viewModel.canResume ? "Resume" : "Pause",
                    viewModel.canResume ? "play.fill" : "pause.fill",
                    enabled: viewModel.canToggleTransport
                ) {
                    viewModel.togglePlayPause()
                }
                transportButton("Next", "forward.end.fill", enabled: viewModel.canNext) {
                    viewModel.next()
                }
                duckButton
                unlockButton
            }
            volumeControl
        }
        .padding(18)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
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

    private var volumeControl: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .foregroundStyle(.white.opacity(0.6))
            Slider(
                value: Binding(
                    get: { viewModel.volumeDB },
                    set: { viewModel.setVolume($0) }
                ),
                in: -30...0,
                step: 1
            )
            .frame(maxWidth: 300, minHeight: 44)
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

    /// Hold-to-confirm unlock. There are no partial edit affordances while the
    /// hold is pending; tapping shorter than 1.2 s cancels.
    private var unlockButton: some View {
        VStack(spacing: 4) {
            Image(systemName: viewModel.isUnlocking ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 24, weight: .semibold))
            Text("Hold to unlock")
                .font(.system(size: 24, weight: .semibold))
            if viewModel.isUnlocking {
                ProgressView(value: viewModel.unlockProgress)
                    .frame(width: 90)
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
        .accessibilityLabel("Hold 1.2 seconds to unlock and return to Build")
    }

    // MARK: - Footer

    @ViewBuilder private var footer: some View {
        if !viewModel.info.notes.isEmpty {
            Text(viewModel.info.notes)
                .font(.system(size: 24))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func timeString(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
