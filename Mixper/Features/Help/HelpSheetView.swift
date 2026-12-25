import SwiftUI

struct HelpSheetView: View {
    var onClose: () -> Void = {}
    @State private var query = ""
    @State private var selection: HelpSelection = .topic("how-it-works")

    private var results: HelpSearchResults {
        HelpContent.search(query)
    }

    private var displayedSelection: HelpSelection {
        if isAvailable(selection) {
            return selection
        }
        return firstAvailableSelection ?? selection
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            searchBar
            Divider()
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 210)
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(minWidth: 860, idealWidth: 920, minHeight: 580, idealHeight: 640)
        .onChange(of: query) { _, _ in
            reconcileSelection()
        }
    }

    private var topBar: some View {
        HStack {
            Text("Mixper Help")
                .font(.title2.bold())
            Spacer()
            Button("Close") {
                onClose()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search Help", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search Help")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search Field")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !results.topics.isEmpty {
                    sidebarSection("Guides") {
                        ForEach(results.topics) { topic in
                            sidebarButton(
                                title: topic.title,
                                selection: .topic(topic.id)
                            )
                        }
                    }
                }
                if !results.shortcuts.isEmpty || !results.glossary.isEmpty {
                    sidebarSection("Reference") {
                        if !results.shortcuts.isEmpty {
                            sidebarButton(
                                title: "Keyboard Shortcuts",
                                selection: .shortcuts
                            )
                        }
                        if !results.glossary.isEmpty {
                            sidebarButton(
                                title: "Glossary",
                                selection: .glossary
                            )
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func sidebarSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func sidebarButton(title: String, selection destination: HelpSelection) -> some View {
        let isSelected = displayedSelection == destination
        return Button {
            selection = destination
        } label: {
            Text(title)
                .font(.body.weight(isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var detail: some View {
        if results.isEmpty {
            emptyState
        } else {
            switch displayedSelection {
            case let .topic(id):
                if let topic = results.topics.first(where: { $0.id == id }) {
                    topicDetail(topic)
                } else {
                    emptyState
                }
            case .shortcuts:
                shortcutsDetail
            case .glossary:
                glossaryDetail
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("No Help topics match “\(query)”.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Button("Clear Search") {
                query = ""
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func topicDetail(_ topic: HelpTopic) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(topic.title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(topic.summary)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                ForEach(Array(topic.body.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var shortcutsDetail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Keyboard Shortcuts")
                .font(.title2.bold())
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .accessibilityAddTraits(.isHeader)
            Divider()
            if results.shortcuts.isEmpty {
                emptyState
            } else {
                List(results.shortcuts) { shortcut in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(shortcut.keys)
                            .font(.body.monospaced().weight(.semibold))
                            .frame(width: 64, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shortcut.action)
                            Text(shortcut.context)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(shortcut.keys), \(shortcut.action), \(shortcut.context)")
                }
                .listStyle(.inset)
            }
        }
    }

    private var glossaryDetail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Glossary")
                .font(.title2.bold())
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .accessibilityAddTraits(.isHeader)
            Divider()
            if results.glossary.isEmpty {
                emptyState
            } else {
                List(results.glossary) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.term)
                            .font(.headline)
                        Text(entry.definition)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
    }

    private func isAvailable(_ selection: HelpSelection) -> Bool {
        switch selection {
        case let .topic(id):
            return results.topics.contains { $0.id == id }
        case .shortcuts:
            return !results.shortcuts.isEmpty
        case .glossary:
            return !results.glossary.isEmpty
        }
    }

    private var firstAvailableSelection: HelpSelection? {
        if let topic = results.topics.first {
            return .topic(topic.id)
        }
        if !results.shortcuts.isEmpty {
            return .shortcuts
        }
        if !results.glossary.isEmpty {
            return .glossary
        }
        return nil
    }

    private func reconcileSelection() {
        guard !isAvailable(selection), let first = firstAvailableSelection else {
            return
        }
        selection = first
    }
}
