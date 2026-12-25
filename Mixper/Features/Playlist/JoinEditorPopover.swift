import SwiftUI

struct JoinEditorPopover: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    let entryID: UUID

    @State private var mode: JoinMode
    @State private var outSeconds: Double
    @State private var inSeconds: Double
    @State private var beatSnap: Bool

    init(viewModel: PlaylistWorkspaceViewModel, entryID: UUID) {
        self.viewModel = viewModel
        self.entryID = entryID
        let join = viewModel.snapshot.entries.first(where: { $0.id == entryID })?.join ?? .crossfade1s
        _mode = State(initialValue: join.mode)
        _outSeconds = State(initialValue: join.outSeconds)
        _inSeconds = State(initialValue: join.inSeconds)
        _beatSnap = State(initialValue: join.beatSnap)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Join")
                .font(.headline)
            Picker("Join type", selection: modeBinding) {
                Text("Crossfade").tag(JoinMode.crossfade)
                Text("Fade out / in").tag(JoinMode.fadeOutIn)
                Text("Hard cut").tag(JoinMode.hardCut)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Join type")

            switch mode {
            case .crossfade:
                durationRow(
                    title: "Crossfade duration",
                    value: crossfadeBinding,
                    helpText: "Crossfade length in seconds"
                )
            case .fadeOutIn:
                durationRow(
                    title: "Fade out",
                    value: fadeOutBinding,
                    helpText: "Outgoing fade length in seconds"
                )
                durationRow(
                    title: "Fade in",
                    value: fadeInBinding,
                    helpText: "Incoming fade length in seconds"
                )
                Text("Fades do not overlap and do not shorten class time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .hardCut:
                Text("Hard cut (0 s)")
                    .font(.callout)
                    .accessibilityLabel("Hard cut, zero seconds")
            }

            Toggle("Beat snap", isOn: beatSnapBinding)
                .toggleStyle(.checkbox)
                .help("Align the Join to the nearest beat")
                .accessibilityLabel("Beat snap")

            Text(hintText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 340)
    }

    private var hintText: String {
        switch mode {
        case .crossfade:
            return "Crossfade overlap is trimmed if either Track is cut shorter."
        case .fadeOutIn:
            return "Playlist wall clock counts both entries without overlap."
        case .hardCut:
            return "No fade or overlap between the two entries."
        }
    }

    private func durationRow(
        title: String,
        value: Binding<Double>,
        helpText: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 130, alignment: .leading)
            TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 68)
                .accessibilityLabel(title)
                .help(helpText)
            Text("s")
                .foregroundStyle(.secondary)
            Stepper(title, value: value, in: 0...30, step: 0.25)
                .labelsHidden()
                .accessibilityLabel("\(title) stepper")
        }
    }

    private var modeBinding: Binding<JoinMode> {
        Binding(
            get: { mode },
            set: { newMode in
                let previousMode = mode
                mode = newMode
                switch newMode {
                case .crossfade:
                    if previousMode == .hardCut, outSeconds == 0 {
                        outSeconds = 1
                    }
                    inSeconds = outSeconds
                case .fadeOutIn:
                    break
                case .hardCut:
                    outSeconds = 0
                    inSeconds = 0
                }
                commit()
            }
        )
    }

    private var crossfadeBinding: Binding<Double> {
        Binding(
            get: { outSeconds },
            set: { newValue in
                let value = sanitized(newValue)
                outSeconds = value
                inSeconds = value
                commit()
            }
        )
    }

    private var fadeOutBinding: Binding<Double> {
        Binding(
            get: { outSeconds },
            set: { newValue in
                outSeconds = sanitized(newValue)
                commit()
            }
        )
    }

    private var fadeInBinding: Binding<Double> {
        Binding(
            get: { inSeconds },
            set: { newValue in
                inSeconds = sanitized(newValue)
                commit()
            }
        )
    }

    private var beatSnapBinding: Binding<Bool> {
        Binding(
            get: { beatSnap },
            set: { newValue in
                beatSnap = newValue
                commit()
            }
        )
    }

    private func commit() {
        let join = Join(
            mode: mode,
            outSeconds: outSeconds,
            inSeconds: inSeconds,
            beatSnap: beatSnap
        )
        viewModel.setJoin(entryID: entryID, join: join)
    }

    private func sanitized(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(value, 0)
    }
}
