import SwiftUI

/// Playlists tab: cover-card grid with New Playlist, rename and delete
/// confirmations.
struct PlaylistCatalogView: View {
    @ObservedObject var viewModel: PlaylistCatalogViewModel
    @Binding var createPlaylistRequest: Bool
    @State private var inlineEdit: InlineNameEdit?

    private struct InlineNameEdit: Equatable {
        let id: UUID
        var draftName: String
        let openedName: String
    }

    private let columns = [
        GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 18, alignment: .top)
    ]

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                toolbar(proxy: proxy)
                Divider()
                if let message = viewModel.errorMessage {
                    errorBanner(message)
                }
                if let notice = viewModel.addNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(MixperColors.info.foreground.color)
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(MixperColors.info.foreground.color)
                        Spacer()
                        Button("Dismiss") {
                            viewModel.dismissAddNotice()
                        }
                        .buttonStyle(.link)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(MixperColors.info.surface.color)
                }
                if viewModel.cards.isEmpty {
                    emptyState(proxy: proxy)
                } else if viewModel.filteredCards.isEmpty {
                    noMatchesState
                } else {
                    catalogGrid(proxy: proxy)
                }
            }
            .onAppear {
                consumeCreatePlaylistRequest(proxy: proxy)
            }
            .onChange(of: createPlaylistRequest) { _, _ in
                consumeCreatePlaylistRequest(proxy: proxy)
            }
            .onDisappear { commitInlineEdit() }
        }
        .sheet(
            item: Binding(
                get: { viewModel.pendingReAdd },
                set: { if $0 == nil { viewModel.cancelReAdd() } }
            )
        ) { request in
            ReAddCopyPromptView(
                request: request,
                onCancel: { viewModel.cancelReAdd() },
                onConfirm: { selections in
                    viewModel.confirmReAdd(selections: selections)
                }
            )
        }
        .alert(
            Text("Delete “\(viewModel.pendingDeletion?.name ?? "Playlist")”?")
                .accessibilityLabel("Delete Playlist?"),
            isPresented: Binding(
                get: { viewModel.pendingDeletion != nil },
                set: { if !$0 { viewModel.cancelDelete() } }
            ),
            presenting: viewModel.pendingDeletion
        ) { _ in
            Button("Delete", role: .destructive) {
                viewModel.confirmDelete()
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelDelete()
            }
        } message: { _ in
            Text("The Playlist is removed. Tracks in the Track Library are not deleted.")
        }
    }

    // MARK: - Toolbar

    private func toolbar(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 10) {
            Button {
                createPlaylistInPlace(proxy: proxy)
            } label: {
                Label("New Playlist", systemImage: "plus")
            }
            .help("Create an empty Playlist and ask for its name")
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search playlists and track titles", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 220)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var noMatchesState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("No Playlists match “\(viewModel.searchText)”")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    // MARK: - Grid

    private func catalogGrid(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(viewModel.filteredCards) { card in
                    let isEditing = inlineEdit?.id == card.id
                    PlaylistCardView(
                        card: card,
                        artworkURL: { viewModel.artworkURL(for: $0) },
                        isTrackUnavailable: { viewModel.isTrackUnavailable($0) },
                        onOpen: {
                            commitInlineEdit()
                            viewModel.open(playlistID: card.id)
                        },
                        onRename: {
                            commitInlineEdit()
                            inlineEdit = InlineNameEdit(
                                id: card.id,
                                draftName: card.playlist.name,
                                openedName: card.playlist.name
                            )
                        },
                        onDuplicate: { viewModel.duplicate(playlistID: card.id) },
                        onDelete: { viewModel.delete(playlistID: card.id) },
                        onSetAutoNormalize: { enabled in
                            viewModel.setAutoNormalize(playlistID: card.id, enabled: enabled)
                        },
                        isEditingName: isEditing,
                        nameDraft: Binding(
                            get: { isEditing ? (inlineEdit?.draftName ?? "") : card.playlist.name },
                            set: { newValue in
                                guard var edit = inlineEdit, edit.id == card.id else { return }
                                edit.draftName = newValue
                                inlineEdit = edit
                            }
                        ),
                        onCommitName: { commitInlineEdit(id: card.id) },
                        onCancelName: { cancelInlineEdit(id: card.id) }
                    )
                    .id(card.id)
                }
            }
            .padding(16)
        }
    }

    private func emptyState(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("No Playlists Yet")
                .font(.headline)
            Text("Create a Playlist, then open it to add Tracks with Add Tracks.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                createPlaylistInPlace(proxy: proxy)
            } label: {
                Label("New Playlist", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private func consumeCreatePlaylistRequest(proxy: ScrollViewProxy) {
        guard createPlaylistRequest else { return }
        createPlaylistRequest = false
        createPlaylistInPlace(proxy: proxy)
    }

    private func createPlaylistInPlace(proxy: ScrollViewProxy) {
        commitInlineEdit()
        let playlistID = viewModel.createPlaylist()
        guard let card = viewModel.cards.first(where: { $0.id == playlistID }) else { return }
        inlineEdit = InlineNameEdit(
            id: playlistID,
            draftName: card.playlist.name,
            openedName: card.playlist.name
        )
        DispatchQueue.main.async {
            withAnimation {
                proxy.scrollTo(playlistID, anchor: .top)
            }
        }
    }

    private func commitInlineEdit(id: UUID? = nil) {
        guard let edit = inlineEdit, id == nil || edit.id == id else { return }
        inlineEdit = nil
        let trimmed = edit.draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != edit.openedName else { return }
        viewModel.rename(playlistID: edit.id, to: trimmed)
    }

    private func cancelInlineEdit(id: UUID) {
        guard inlineEdit?.id == id else { return }
        inlineEdit = nil
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(MixperColors.error.foreground.color)
            Text(message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(MixperColors.error.foreground.color)
                .textSelection(.enabled)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(MixperColors.error.surface.color)
    }
}
