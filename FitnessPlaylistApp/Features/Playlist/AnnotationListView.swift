import SwiftUI

struct AnnotationListView: View {
    @ObservedObject var viewModel: PlaylistWorkspaceViewModel
    let entryID: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            cuesSection
            editsSection
        }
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
            if rows.isEmpty {
                Text("No Cues for this entry.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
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
        HStack(alignment: .center, spacing: 10) {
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
                    .foregroundStyle(row.label.isInCut ? Color.orange : Color.secondary)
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
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .opacity(row.label.isInCut ? 0.8 : 1)
        .accessibilityElement(children: .contain)
    }

    private var editsSection: some View {
        let rows = viewModel.editRows(for: entryID)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Edits")
                    .font(.headline)
                Text("\(rows.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text("No Edits for this entry.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 4) {
                    ForEach(rows) { row in
                        editRow(row)
                    }
                }
            }
        }
    }

    private func editRow(_ row: PlaylistEditRow) -> some View {
        HStack(alignment: .center, spacing: 10) {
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
                    .foregroundStyle(row.edit.kind == .hardCut ? Color.orange : Color.secondary)
                    .help(row.detailText)
            }
            Spacer(minLength: 8)
            editActionButton(for: row)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: 44)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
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
            .help("Delete Level edit")
            .accessibilityLabel("Delete Level")
        }
    }

    private func iconName(for kind: PlaylistEditKind) -> String {
        switch kind {
        case .hardCut: return "scissors"
        case .level: return "slider.horizontal.3"
        }
    }
}
