import SwiftUI

struct AnnotationListView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    let entryID: UUID

    @State private var rangeHint: String?
    @State private var rangeHintAction: InlineAnnotationAction?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            cuesSection
            editsSection
            segmentsSection
        }
    }

    private var segmentsSection: some View {
        let rows = viewModel.segments(for: entryID).sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds {
                return lhs.startSeconds < rhs.startSeconds
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Segments")
                    .font(.headline)
                    .help("Track-level Segments shared by every Playlist using this Track")
                Text("\(rows.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("Track-wide · shared by every Playlist using this Track.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                Text("No Segments on this track yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    inlineAddButton("Add Segment", action: .segment, systemImage: "plus")
                }
                if rangeHintAction == .segment, let rangeHint {
                    rangeHintText(rangeHint)
                }
            } else {
                VStack(spacing: 4) {
                    ForEach(rows) { segment in
                        segmentRow(segment)
                    }
                }
            }
        }
    }

    private func segmentRow(_ segment: TrackSegment) -> some View {
        let isSelected = viewModel.selectedAnnotation == .segment(segment.id)
        let label = "\(PlaylistTiming.timeText(segment.startSeconds))–\(PlaylistTiming.timeText(segment.endSeconds))"
        return HStack(alignment: .center, spacing: 10) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Selected Segment")
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    TagChip(tag: segment.tag)
                    Text(segment.name.isEmpty ? "Segment" : segment.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                }
                Text(label)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help(label)
                    .accessibilityLabel(label)
            }
            Spacer(minLength: 8)
            WorkspaceGlyphButton(
                systemName: "trash",
                label: "Delete Segment \(segment.name)",
                helpText: "Delete Segment from every Playlist using this Track"
            ) {
                viewModel.deleteSegment(id: segment.id)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.16)
                : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture {
            viewModel.selectSegment(id: segment.id)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Segment \(segment.name), \(label)")
    }

    private var cuesSection: some View {
        let rows = viewModel.cueRows(for: entryID)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Cues")
                    .font(.headline)
                Text("\(rows.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("Notes at a point or range, shown in Live for this Playlist.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                Text("No cues on this track yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    inlineAddButton("Add Cue", action: .cue, systemImage: "flag")
                }
            } else {
                VStack(spacing: 4) {
                    ForEach(rows) { row in
                        cueRow(row)
                    }
                }
            }
        }
    }

    private func cueRow(_ row: PlaylistCueRow) -> some View {
        let isSelected = viewModel.selectedAnnotation == .cue(row.id)
        return HStack(alignment: .center, spacing: 10) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Selected Cue")
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let tag = row.tag {
                        TagChip(tag: tag)
                    }
                    Text(row.text.isEmpty ? "Untitled Cue" : row.text)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                }
                Text(row.label.editText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(row.label.isInCut ? MixperColors.warning.foreground.color : Color.secondary)
                    .help(row.label.editText)
                    .accessibilityLabel(row.label.editText)
            }
            Spacer(minLength: 8)
            WorkspaceGlyphButton(
                systemName: "trash",
                label: "Delete Cue \(row.text.isEmpty ? "Untitled Cue" : row.text)",
                helpText: "Delete Cue"
            ) {
                viewModel.deleteCue(id: row.id)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.16)
                : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture {
            viewModel.selectCue(id: row.id)
        }
        .opacity(row.label.isInCut ? 0.8 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cue \(row.text), \(row.label.editText)")
    }

    private var editsSection: some View {
        let rows = viewModel.editRows(for: entryID)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Cuts & Volume (Edits)")
                    .font(.headline)
                Text("\(rows.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("Audio changes for this track only; the file stays untouched.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                Text("No cuts or volume changes on this track yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    inlineAddButton("Add Cut", action: .cut, systemImage: "scissors")
                    inlineAddButton("Add Volume", action: .volume, systemImage: "slider.horizontal.3")
                }
                if rangeHintAction == .cut, let rangeHint {
                    rangeHintText(rangeHint)
                }
            } else {
                VStack(spacing: 4) {
                    ForEach(rows) { row in
                        editRow(row)
                    }
                }
            }
        }
    }

    private func inlineAddButton(
        _ title: String,
        action: InlineAnnotationAction,
        systemImage: String
    ) -> some View {
        Button {
            performInlineAction(action)
        } label: {
            Label(title, systemImage: systemImage)
                .font(.callout)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .disabled(!viewModel.canAnnotateWaveform)
        .accessibilityLabel(title)
    }

    private func performInlineAction(_ action: InlineAnnotationAction) {
        switch viewModel.performInlineAnnotationAction(action) {
        case .needsRange:
            rangeHint = "Drag across the waveform to select a range first."
            rangeHintAction = action
        case .presented, .created:
            rangeHint = nil
            rangeHintAction = nil
        case .rejected, .unavailable:
            break
        }
    }

    private func rangeHintText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(MixperColors.info.foreground.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }

    private func editRow(_ row: PlaylistEditRow) -> some View {
        let isSelected = viewModel.selectedAnnotation == .edit(row.id)
        return HStack(alignment: .center, spacing: 10) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Selected Edit")
            }
            Image(systemName: iconName(for: row.edit.kind))
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.callout.weight(.medium))
                Text(row.detailText)
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(row.edit.kind == .hardCut ? MixperColors.warning.foreground.color : Color.secondary)
                    .help(row.detailText)
            }
            Spacer(minLength: 8)
            editActionButton(for: row)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.16)
                : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture {
            viewModel.selectEdit(id: row.id)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.title), \(row.detailText)")
    }

    @ViewBuilder
    private func editActionButton(for row: PlaylistEditRow) -> some View {
        switch row.edit.kind {
        case .hardCut:
            Button {
                viewModel.restoreEdit(id: row.id)
            } label: {
                Label(row.actionTitle, systemImage: "arrow.uturn.backward")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Restore cut audio")
            .accessibilityLabel("Restore Hard Cut")
        case .level:
            Button(role: .destructive) {
                viewModel.deleteEdit(id: row.id)
            } label: {
                Label(row.actionTitle, systemImage: "trash")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Delete Volume (Level)")
            .accessibilityLabel("Delete Volume (Level)")
        }
    }

    private func iconName(for kind: PlaylistEditKind) -> String {
        switch kind {
        case .hardCut: return "scissors"
        case .level: return "slider.horizontal.3"
        }
    }
}
