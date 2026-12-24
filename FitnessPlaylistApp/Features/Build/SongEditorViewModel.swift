import Foundation
import Combine

/// Song editor: cue-sheet interactions (range drag, point cue, section edits),
/// detail drafts with trim-before-save, and a guard for unsaved cut edits.
/// Section and detail persistence stays in `PlaylistBuilderViewModel`; this
/// view model owns only the editor's transient selection/drag/draft state.
@MainActor
final class SongEditorViewModel: ObservableObject {
    enum Mode: Equatable {
        case cues
        case trim
    }

    struct PendingRange: Equatable {
        var startSeconds: Double
        var endSeconds: Double
    }

    static let minimumRangeSeconds: Double = 2.0

    @Published var mode: Mode = .cues
    @Published var playheadSeconds: Double = 0
    @Published private(set) var pendingRange: PendingRange?
    @Published private(set) var cutEditor: CutEditorViewModel?
    @Published var titleOverride: String = ""
    @Published var subtitle: String = ""
    @Published var brief: String = ""
    @Published private(set) var lastError: String?

    let builder: PlaylistBuilderViewModel

    private var loadedItemID: UUID?
    private var builderRevisionCancellable: AnyCancellable?
    private var baselineDetail: SongDetail?
    private var dragAnchorSeconds: Double?
    private var dragCurrentSeconds: Double?

    init(builder: PlaylistBuilderViewModel) {
        self.builder = builder
        builderRevisionCancellable = builder.$revision
            .dropFirst()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reloadFromBuilder()
                }
            }
    }

    var selectedEntry: PlaylistEntry? { builder.selectedTrackEntry }

    var selectedSections: [SongSection] {
        guard let itemID = selectedEntry?.item.id else { return [] }
        return builder.sections(for: itemID)
    }

    var hasUnsavedCutChanges: Bool { cutEditor?.hasUnsavedChanges ?? false }

    /// Selection may change freely unless a cut draft is dirty; re-selecting
    /// the current song is always allowed (and keeps the dirty draft).
    func canChangeSelection(to itemID: UUID?) -> Bool {
        !hasUnsavedCutChanges || itemID == selectedEntry?.item.id
    }

    private var trackDuration: Double {
        guard let track = selectedEntry?.track, track.sampleRate > 0 else { return 0 }
        return Double(track.durationFrames) / track.sampleRate
    }

    // MARK: - Builder synchronization

    func reloadFromBuilder() {
        guard let entry = builder.selectedTrackEntry else {
            loadedItemID = nil
            baselineDetail = nil
            dragAnchorSeconds = nil
            dragCurrentSeconds = nil
            pendingRange = nil
            playheadSeconds = 0
            cutEditor = nil
            titleOverride = ""
            subtitle = ""
            brief = ""
            lastError = nil
            return
        }

        let itemID = entry.item.id
        let persisted = builder.detail(for: itemID)

        if loadedItemID != itemID {
            loadedItemID = itemID
            applyDraft(persisted)
            baselineDetail = persisted
            playheadSeconds = 0
            pendingRange = nil
            dragAnchorSeconds = nil
            dragCurrentSeconds = nil
            lastError = nil
            cutEditor = builder.makeCutEditorViewModel(for: entry)
            cutEditor?.loadWaveform()
            cutEditor?.loadBeats()
            return
        }

        if let baseline = baselineDetail, draftMatchesBaseline(baseline) {
            applyDraft(persisted)
            baselineDetail = persisted
        }

        if cutEditor == nil || cutEditor?.hasUnsavedChanges == false {
            cutEditor = builder.makeCutEditorViewModel(for: entry)
            cutEditor?.loadWaveform()
            cutEditor?.loadBeats()
        } else {
            cutEditor?.loadWaveform()
            cutEditor?.loadBeats()
        }
    }

    // MARK: - Playhead

    func setPlayhead(seconds: Double) {
        playheadSeconds = clampedTime(seconds)
    }

    // MARK: - Range drag

    func beginRangeDrag(at seconds: Double) {
        pendingRange = nil
        let anchor = clampedTime(seconds)
        dragAnchorSeconds = anchor
        dragCurrentSeconds = anchor
    }

    func updateRangeDrag(to seconds: Double) {
        guard dragAnchorSeconds != nil else { return }
        dragCurrentSeconds = clampedTime(seconds)
    }

    func endRangeDrag() -> PendingRange? {
        guard let anchor = dragAnchorSeconds else { return nil }
        let current = dragCurrentSeconds ?? anchor
        dragAnchorSeconds = nil
        dragCurrentSeconds = nil

        let start = min(anchor, current)
        let end = max(anchor, current)
        guard end - start >= Self.minimumRangeSeconds else {
            pendingRange = nil
            return nil
        }
        let range = PendingRange(startSeconds: start, endSeconds: end)
        pendingRange = range
        return range
    }

    func cancelPendingRange() {
        pendingRange = nil
        dragAnchorSeconds = nil
        dragCurrentSeconds = nil
    }

    // MARK: - Section mutations

    @discardableResult
    func commitPendingRange(tag: CueTag, note: String = "") throws -> SongSection? {
        guard let range = pendingRange else { return nil }
        return try commitRange(range, tag: tag, note: note)
    }

    /// Persists a specific pending range snapshot. Keeps the tag-bar action
    /// safe even if a click-away handler cleared `pendingRange` first.
    @discardableResult
    func commitRange(
        _ range: PendingRange,
        tag: CueTag,
        note: String = ""
    ) throws -> SongSection? {
        guard let itemID = selectedEntry?.item.id else { return nil }
        do {
            let section = try builder.addSongSection(
                itemID: itemID,
                startSeconds: range.startSeconds,
                endSeconds: range.endSeconds,
                tag: tag,
                note: note
            )
            pendingRange = nil
            lastError = nil
            return section
        } catch {
            lastError = String(describing: error)
            throw error
        }
    }

    @discardableResult
    func addCueAtPlayhead() throws -> SongSection? {
        guard let itemID = selectedEntry?.item.id else { return nil }
        do {
            let section = try builder.addSongSection(
                itemID: itemID,
                startSeconds: clampedTime(playheadSeconds),
                endSeconds: nil,
                tag: .none,
                note: ""
            )
            lastError = nil
            return section
        } catch {
            lastError = String(describing: error)
            throw error
        }
    }

    func updateSection(
        id: UUID,
        startSeconds: Double,
        endSeconds: Double?,
        tag: CueTag,
        note: String
    ) throws {
        guard let itemID = selectedEntry?.item.id else { return }
        try updateSection(
            itemID: itemID,
            id: id,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            tag: tag,
            note: note
        )
    }

    /// Targeted section update for row callbacks captured against the song they
    /// were rendered for. A stale row finishing after selection moved must not
    /// write into the new song or report its error on the new song.
    func updateSection(
        itemID: UUID,
        id: UUID,
        startSeconds: Double,
        endSeconds: Double?,
        tag: CueTag,
        note: String
    ) throws {
        do {
            try builder.updateSongSection(
                itemID: itemID,
                sectionID: id,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                tag: tag,
                note: note
            )
            if itemID == selectedEntry?.item.id {
                lastError = nil
            }
        } catch {
            if itemID == selectedEntry?.item.id {
                lastError = String(describing: error)
            }
            throw error
        }
    }

    func deleteSection(id: UUID) throws {
        guard let itemID = selectedEntry?.item.id else { return }
        try deleteSection(itemID: itemID, id: id)
    }

    func deleteSection(itemID: UUID, id: UUID) throws {
        do {
            try builder.deleteSongSection(itemID: itemID, sectionID: id)
            if itemID == selectedEntry?.item.id {
                lastError = nil
            }
        } catch {
            if itemID == selectedEntry?.item.id {
                lastError = String(describing: error)
            }
            throw error
        }
    }

    // MARK: - Detail drafts

    func commitDetail() throws {
        guard let itemID = selectedEntry?.item.id else { return }
        try commitDetail(itemID: itemID)
    }

    /// Commits detail drafts only while `itemID` is still the loaded/selected
    /// song, so a delayed focus-loss callback from the previous song can never
    /// write into the newly selected song.
    func commitDetail(itemID: UUID) throws {
        guard itemID == loadedItemID, itemID == selectedEntry?.item.id else { return }
        let trimmedTitle = titleOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? nil : trimmedTitle
        do {
            try builder.updateSongDetail(
                itemID: itemID,
                titleOverride: title,
                subtitle: subtitle,
                brief: brief
            )
        } catch {
            lastError = String(describing: error)
            throw error
        }
        let persisted = builder.detail(for: itemID)
        applyDraft(persisted)
        baselineDetail = persisted
        lastError = nil
    }

    // MARK: - Cut save / discard

    func saveCut() throws {
        guard let cutEditor else { return }
        do {
            try cutEditor.save()
            try builder.refresh()
        } catch let error as CutEditorViewModel.SaveError {
            if case let .invalid(message) = error {
                lastError = message
            } else {
                lastError = String(describing: error)
            }
            throw error
        } catch {
            lastError = String(describing: error)
            throw error
        }
        lastError = nil
        reloadFromBuilder()
    }

    /// Abandons the current trim/fade draft and reloads the persisted cut for
    /// the selected song (used after confirming "Discard unsaved trim/fade edits?").
    func discardCutChanges() {
        guard let entry = selectedEntry else { return }
        cutEditor = builder.makeCutEditorViewModel(for: entry)
        cutEditor?.loadWaveform()
        cutEditor?.loadBeats()
    }

    // MARK: - Helpers

    private func applyDraft(_ detail: SongDetail) {
        titleOverride = detail.titleOverride ?? ""
        subtitle = detail.subtitle
        brief = detail.brief
    }

    private func draftMatchesBaseline(_ detail: SongDetail) -> Bool {
        titleOverride == (detail.titleOverride ?? "")
            && subtitle == detail.subtitle
            && brief == detail.brief
    }

    private func clampedTime(_ seconds: Double) -> Double {
        min(max(seconds, 0), trackDuration)
    }
}
