import XCTest
import GRDB
import Combine
@testable import Mixper

@MainActor
final class WaveformAnnotationWorkflowTests: XCTestCase {
    private struct Environment {
        let store: LibraryStore
        let importer: Importer
        let libraryRepository: LibraryRepository
        let playlistRepository: PlaylistRepository
        let root: URL
        let libraryRoot: URL
    }

    private struct WorkspaceContext {
        let playlist: Playlist
        let entry: PlaylistEntry
        let track: Track
        let viewModel: PlaylistWorkspaceViewModel
    }

    private func makeEnvironment() throws -> Environment {
        let store = try LibraryStore.makeInMemoryForTesting()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MixperAnnotation-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return Environment(
            store: store,
            importer: Importer(store: store, libraryRoot: libraryRoot),
            libraryRepository: LibraryRepository(store: store, libraryRoot: libraryRoot),
            playlistRepository: PlaylistRepository(store: store),
            root: root,
            libraryRoot: libraryRoot
        )
    }

    private func writeWAV(
        seconds: Double,
        frequency: Double = 440,
        name: String,
        into environment: Environment
    ) throws -> URL {
        let directory = environment.root
            .appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sampleRate = 44_100
        let frames = Int((Double(sampleRate) * seconds).rounded())
        let dataSize = frames * 2
        var data = Data(capacity: 44 + dataSize)

        func appendLE32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        appendLE32(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))
        appendLE16(2)
        appendLE16(16)
        data.append(contentsOf: Array("data".utf8))
        appendLE32(UInt32(dataSize))

        var samples = [Int16](repeating: 0, count: frames)
        for index in 0..<frames {
            let value = sin(2 * Double.pi * frequency * Double(index) / Double(sampleRate)) * 12_000
            samples[index] = Int16(value.rounded())
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }

        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func importTrack(
        seconds: Double = 20,
        frequency: Double = 440,
        into environment: Environment
    ) throws -> Track {
        let source = try writeWAV(
            seconds: seconds,
            frequency: frequency,
            name: "track-\(UUID().uuidString).wav",
            into: environment
        )
        return try environment.importer.importFile(at: source, mode: .reference)
    }

    private func insertPeaks(for track: Track, into environment: Environment) throws {
        let data = WaveformPeaks.encode(
            minima: [Int16](repeating: -1000, count: 100),
            maxima: [Int16](repeating: 1000, count: 100)
        )
        try environment.store.dbWriter.write { db in
            try db.execute(
                sql: """
                INSERT INTO waveform_peaks (
                    content_sha256, resolved_peaks_per_second, channels,
                    encoding, data, generated_from_sha256
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(content_sha256, resolved_peaks_per_second) DO UPDATE SET
                    channels = excluded.channels,
                    encoding = excluded.encoding,
                    data = excluded.data,
                    generated_from_sha256 = excluded.generated_from_sha256
                """,
                arguments: [
                    track.contentSHA256,
                    WaveformPeaks.defaultPeaksPerSecond,
                    1,
                    WaveformPeaks.encoding,
                    data,
                    track.contentSHA256
                ]
            )
        }
    }

    private func makeWorkspace(
        environment: Environment,
        track: Track,
        seedPeaks: Bool = true,
        playlistName: String = "Class",
        waveformAvailabilityPublisher: AnyPublisher<Void, Never>? = nil
    ) throws -> WorkspaceContext {
        let playlist = try environment.playlistRepository.createPlaylist(name: playlistName)
        let entry = PlaylistEntry(
            id: UUID(),
            playlistID: playlist.id,
            trackID: track.id,
            role: .main,
            position: 0,
            titleOverride: nil,
            subtitle: "",
            brief: "",
            join: .crossfade1s
        )
        try environment.playlistRepository.saveSnapshot(
            PlaylistSnapshot(
                playlist: playlist,
                entries: [entry],
                cues: [],
                edits: [],
                segmentsByTrack: [:]
            )
        )
        if seedPeaks {
            try insertPeaks(for: track, into: environment)
        }
        let viewModel = PlaylistWorkspaceViewModel(
            playlistID: playlist.id,
            store: environment.store,
            repository: environment.libraryRepository,
            playlistRepository: environment.playlistRepository,
            waveformAvailabilityPublisher: waveformAvailabilityPublisher
        )
        viewModel.selectEntry(id: entry.id)
        return WorkspaceContext(
            playlist: playlist,
            entry: entry,
            track: track,
            viewModel: viewModel
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 1,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            await Task.yield()
        }
    }

    func testDragSelectionPopoverOffersCueSegmentEdit() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let editor = viewModel.waveformEditor

        XCTAssertTrue(viewModel.canAnnotateWaveform)
        editor.pointerDown(atNormalizedX: 0.2)
        editor.pointerMove(toNormalizedX: 0.6)
        editor.pointerUp(atNormalizedX: 0.6)

        let request = try XCTUnwrap(editor.selectionPopover)
        XCTAssertEqual(request.range, TimeRange(start: 4, end: 12))
        viewModel.presentSelectionPopover(request)

        XCTAssertEqual(viewModel.selectionPopoverOffers, [.cue, .segment, .edit])
        XCTAssertEqual(viewModel.waveformPopover, .selection(request))
        XCTAssertEqual(
            viewModel.waveformPopoverAnchorNormalizedX,
            request.anchorNormalizedX,
            accuracy: 1e-9
        )

        viewModel.chooseSelectionOption(.edit)
        XCTAssertEqual(viewModel.editChoiceOffers, [.cut, .level])
        guard case let .editChoice(editRequest) = viewModel.waveformPopover else {
            return XCTFail("Expected edit choice popover")
        }
        XCTAssertEqual(editRequest.range, request.range)
        XCTAssertEqual(viewModel.selectionPopoverOffers, [])
    }

    func testCreateRangeCueSplitsOverlaps() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertTrue(
            viewModel.insertCue(
                entryID: entryID,
                startSeconds: 4,
                endSeconds: 12,
                text: "existing",
                tag: .steady
            )
        )
        let original = try XCTUnwrap(viewModel.cues(for: entryID).first)

        XCTAssertTrue(
            viewModel.createCue(
                from: TimeRange(start: 6, end: 10),
                text: "new",
                tag: .build
            )
        )

        let cues = viewModel.cues(for: entryID)
        XCTAssertEqual(cues.count, 3)
        let left = try XCTUnwrap(cues.first { $0.id == original.id })
        XCTAssertEqual(left.startSeconds, 4, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(left.endSeconds), 6, accuracy: 1e-9)
        XCTAssertEqual(left.text, "existing")

        let right = try XCTUnwrap(cues.first { $0.id != original.id && $0.text == "existing" })
        XCTAssertEqual(right.startSeconds, 10, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(right.endSeconds), 12, accuracy: 1e-9)

        let created = try XCTUnwrap(cues.first { $0.text == "new" })
        XCTAssertEqual(created.startSeconds, 6, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(created.endSeconds), 10, accuracy: 1e-9)
        XCTAssertEqual(created.tag, .build)

        let persisted = try environment.playlistRepository
            .loadSnapshot(playlistID: context.playlist.id)
        XCTAssertEqual(persisted.cues.count, 3)
    }

    func testCreatePointCueAtPlayhead() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel

        XCTAssertEqual(viewModel.setPlayhead(sourceSeconds: 12.5), 12.5, accuracy: 1e-9)
        XCTAssertEqual(viewModel.playheadSourceSeconds, 12.5, accuracy: 1e-9)

        viewModel.presentCueAtPlayhead()
        guard case let .cueForm(range, cueID) = viewModel.waveformPopover else {
            return XCTFail("Expected cue form at playhead")
        }
        XCTAssertEqual(range, TimeRange(start: 12.5, end: 12.5))
        XCTAssertNil(cueID)

        XCTAssertTrue(viewModel.addCueAtPlayhead(text: "Sprint", tag: .build))
        let cues = viewModel.cues(for: context.entry.id)
        XCTAssertEqual(cues.count, 1)
        let cue = try XCTUnwrap(cues.first)
        XCTAssertEqual(cue.startSeconds, 12.5, accuracy: 1e-9)
        XCTAssertNil(cue.endSeconds)
        XCTAssertEqual(cue.text, "Sprint")
        XCTAssertEqual(cue.tag, .build)
        XCTAssertEqual(viewModel.waveformEditor.cues.count, 1)
    }

    func testCreateSegmentUpdatesTrackSharedSetAndHint() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel

        XCTAssertTrue(
            PlaylistWorkspaceViewModel.sharedSegmentHint
                .localizedCaseInsensitiveContains("updates this track everywhere")
        )
        XCTAssertTrue(
            viewModel.sharedSegmentHint
                .localizedCaseInsensitiveContains("updates this track everywhere")
        )

        XCTAssertFalse(
            viewModel.createSegment(
                from: TimeRange(start: 2, end: 6),
                name: "   ",
                tag: .build
            )
        )
        XCTAssertTrue(
            viewModel.createSegment(
                from: TimeRange(start: 2, end: 6),
                name: " Build ",
                tag: .build
            )
        )

        let persisted = try environment.libraryRepository.loadSegments(trackID: track.id)
        XCTAssertEqual(persisted.count, 1)
        let segment = try XCTUnwrap(persisted.first)
        XCTAssertEqual(segment.trackID, track.id)
        XCTAssertEqual(segment.startSeconds, 2, accuracy: 1e-9)
        XCTAssertEqual(segment.endSeconds, 6, accuracy: 1e-9)
        XCTAssertEqual(segment.name, "Build")
        XCTAssertEqual(segment.tag, .build)
        XCTAssertEqual(viewModel.waveformEditor.segments, persisted)

        let second = try makeWorkspace(
            environment: environment,
            track: track,
            playlistName: "Second"
        )
        XCTAssertEqual(second.viewModel.segments(for: second.entry.id), persisted)

        XCTAssertTrue(viewModel.selectSegment(id: segment.id))
        XCTAssertEqual(viewModel.selectedAnnotation, .segment(segment.id))
        guard case let .segmentForm(range, segmentID) = viewModel.waveformPopover else {
            return XCTFail("Expected shared segment editor")
        }
        XCTAssertEqual(range, TimeRange(start: 2, end: 6))
        XCTAssertEqual(segmentID, segment.id)

        XCTAssertTrue(viewModel.updateSegment(id: segment.id, name: "Drop", tag: .drop))
        let updated = try environment.libraryRepository.loadSegments(trackID: track.id)
        XCTAssertEqual(updated.first?.name, "Drop")
        XCTAssertEqual(updated.first?.tag, .drop)
        XCTAssertEqual(viewModel.waveformEditor.segments.first?.name, "Drop")
    }

    func testCreateCutRejectsOverlapAndMarksZebraSpan() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel

        XCTAssertTrue(viewModel.canCreateEdit(range: TimeRange(start: 2, end: 5)))
        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 2, end: 5)))

        let cutSpans = viewModel.waveformEditor.overlays.cutSpans
        XCTAssertEqual(cutSpans.count, 1)
        XCTAssertEqual(cutSpans.first?.range, TimeRange(start: 2, end: 5))

        XCTAssertFalse(viewModel.canCreateEdit(range: TimeRange(start: 4, end: 7)))
        XCTAssertFalse(viewModel.createHardCut(from: TimeRange(start: 4, end: 7)))
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(
            viewModel.edits(for: context.entry.id).filter { $0.kind == .hardCut }.count,
            1
        )

        XCTAssertTrue(viewModel.canCreateEdit(range: TimeRange(start: 5, end: 7)))
        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 5, end: 7)))
        XCTAssertEqual(viewModel.waveformEditor.overlays.cutSpans.count, 2)

        XCTAssertFalse(viewModel.applySelection(.hardCut, to: TimeRange(start: 3, end: 6)))
        XCTAssertEqual(viewModel.waveformEditor.overlays.cutSpans.count, 2)
    }

    func testCreateLevelRangeAndWholeTrack() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel

        XCTAssertTrue(
            viewModel.createLevel(from: TimeRange(start: 4, end: 8), gainDB: 3.25)
        )
        XCTAssertTrue(viewModel.createLevel(from: nil, gainDB: -20))

        let levels = viewModel.edits(for: context.entry.id).filter { $0.kind == .level }
        XCTAssertEqual(levels.count, 2)

        let ranged = try XCTUnwrap(levels.first { $0.endSeconds != nil })
        XCTAssertEqual(ranged.startSeconds, 4, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ranged.endSeconds), 8, accuracy: 1e-9)
        XCTAssertEqual(ranged.gainDB, 3.5, accuracy: 1e-9)

        let whole = try XCTUnwrap(levels.first { $0.endSeconds == nil })
        XCTAssertEqual(whole.startSeconds, 0, accuracy: 1e-9)
        XCTAssertEqual(whole.gainDB, -12, accuracy: 1e-9)

        let spans = viewModel.waveformEditor.overlays.levelSpans
        XCTAssertEqual(spans.count, 2)
        XCTAssertTrue(spans.contains {
            $0.range == TimeRange(start: 4, end: 8) && $0.gainDB == 3.5
        })
        XCTAssertTrue(spans.contains {
            $0.range == TimeRange(start: 0, end: 20) && $0.gainDB == -12
        })

        XCTAssertTrue(
            viewModel.applySelection(
                .level(gainDB: 6, scope: .wholeTrack),
                to: TimeRange(start: 1, end: 2)
            )
        )
        XCTAssertTrue(viewModel.edits(for: context.entry.id).contains {
            $0.kind == .level && $0.endSeconds == nil && $0.gainDB == 6
        })
    }

    func testVolumeLevelErrorCopyUsesContractName() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel

        XCTAssertFalse(
            viewModel.applySelection(.level(gainDB: 3, scope: .range), to: nil)
        )
        XCTAssertEqual(
            viewModel.errorMessage,
            "Select a waveform range for a Volume (Level)."
        )

        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 2, end: 5)))
        XCTAssertFalse(
            viewModel.applySelection(
                .level(gainDB: 3, scope: .range),
                to: TimeRange(start: 4, end: 6)
            )
        )
        XCTAssertEqual(
            viewModel.errorMessage,
            "Volume (Level) range cannot intersect an existing Hard Cut."
        )

        XCTAssertFalse(viewModel.updateLevel(id: UUID(), range: nil, gainDB: 3))
        XCTAssertEqual(viewModel.errorMessage, "Volume (Level) not found.")
    }

    func testCueInsideCutIsPreservedDimmedAndMarkedInCut() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertTrue(
            viewModel.createCue(
                from: TimeRange(start: 6, end: 6),
                text: "point",
                tag: .drop
            )
        )
        XCTAssertTrue(
            viewModel.createCue(
                from: TimeRange(start: 5, end: 7),
                text: "range",
                tag: .build
            )
        )
        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 5, end: 8)))

        let cues = viewModel.cues(for: entryID)
        XCTAssertEqual(cues.count, 2)

        let markers = viewModel.waveformEditor.overlays.cues
        XCTAssertEqual(markers.count, 2)
        XCTAssertTrue(markers.allSatisfy(\.isDimmed))

        let rows = viewModel.cueRows(for: entryID)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy(\.label.isInCut))
        XCTAssertTrue(rows.allSatisfy { $0.label.editText.contains("Inside a Hard Cut") })
        XCTAssertEqual(viewModel.effectiveDuration(for: entryID), 17, accuracy: 1e-9)
    }

    func testScrubIntoCutSnapsToPlayableEdge() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel

        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 6, end: 10)))

        XCTAssertEqual(viewModel.setPlayhead(sourceSeconds: 7), 6, accuracy: 1e-9)
        XCTAssertEqual(viewModel.playheadSourceSeconds, 6, accuracy: 1e-9)
        XCTAssertEqual(viewModel.setPlayhead(sourceSeconds: 6.5), 6, accuracy: 1e-9)
        XCTAssertEqual(viewModel.scrub(toNormalizedX: 0.33), 6, accuracy: 1e-9)
        XCTAssertEqual(viewModel.scrub(toNormalizedX: 0.35), 6, accuracy: 1e-9)
        XCTAssertEqual(viewModel.scrub(toNormalizedX: 0.4), 10, accuracy: 1e-9)
        XCTAssertEqual(viewModel.setPlayhead(sourceSeconds: 5), 5, accuracy: 1e-9)

        for sourceTime in [6.01, 6.5, 8, 9.99] {
            let snapped = viewModel.setPlayhead(sourceSeconds: sourceTime)
            XCTAssertFalse(
                snapped > 6 && snapped < 10,
                "Playhead must never land inside a cut; got \(snapped)"
            )
            XCTAssertFalse(
                viewModel.waveformEditor.overlays.cutSpans.contains { span in
                    snapped > span.range.start && snapped < span.range.end
                }
            )
        }

        viewModel.waveformEditor.pointerDown(atNormalizedX: 0.4)
        viewModel.waveformEditor.pointerUp(atNormalizedX: 0.4)
        XCTAssertEqual(viewModel.playheadSourceSeconds, 10, accuracy: 1e-9)
    }

    func testEditExistingCueCutLevelFromListOrWaveform() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertTrue(
            viewModel.createCue(from: TimeRange(start: 4, end: 4), text: "point", tag: .steady)
        )
        let pointCue = try XCTUnwrap(viewModel.cues(for: entryID).first { $0.endSeconds == nil })

        XCTAssertTrue(
            viewModel.createCue(from: TimeRange(start: 12, end: 14), text: "range", tag: .build)
        )
        let rangeCue = try XCTUnwrap(viewModel.cues(for: entryID).first { $0.text == "range" })

        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 8, end: 10)))
        let cut = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.kind == .hardCut })

        XCTAssertTrue(viewModel.createLevel(from: TimeRange(start: 15, end: 17), gainDB: 2))
        let level = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.kind == .level })

        XCTAssertTrue(viewModel.selectCue(id: pointCue.id))
        XCTAssertEqual(viewModel.selectedAnnotation, .cue(pointCue.id))
        guard case let .cueForm(_, cueID) = viewModel.waveformPopover else {
            return XCTFail("Expected cue editor from list selection")
        }
        XCTAssertEqual(cueID, pointCue.id)
        XCTAssertTrue(viewModel.updateCue(id: pointCue.id, text: "renamed", tag: .drop))
        let updatedPoint = try XCTUnwrap(viewModel.cues(for: entryID).first { $0.id == pointCue.id })
        XCTAssertEqual(updatedPoint.text, "renamed")
        XCTAssertEqual(updatedPoint.tag, .drop)

        let rangeHit = try XCTUnwrap(
            viewModel.waveformEditor.hitTest(at: CGPoint(x: 13.0 / 20.0, y: 0.5))
        )
        XCTAssertEqual(rangeHit, .cueRange(rangeCue.id))
        XCTAssertTrue(viewModel.handleWaveformHit(rangeHit))
        XCTAssertEqual(viewModel.selectedAnnotation, .cue(rangeCue.id))
        XCTAssertTrue(viewModel.updateCue(id: rangeCue.id, text: "range edited", tag: .break))
        XCTAssertEqual(
            viewModel.cues(for: entryID).first { $0.id == rangeCue.id }?.text,
            "range edited"
        )

        XCTAssertTrue(viewModel.selectEdit(id: cut.id))
        XCTAssertEqual(viewModel.selectedAnnotation, .edit(cut.id))
        XCTAssertEqual(viewModel.waveformEditor.selection, TimeRange(start: 8, end: 10))
        guard case let .cutForm(initialCutRange, initialCutID) = viewModel.waveformPopover else {
            return XCTFail("Expected cut editor from list selection")
        }
        XCTAssertEqual(initialCutRange, TimeRange(start: 8, end: 10))
        XCTAssertEqual(initialCutID, cut.id)
        XCTAssertTrue(viewModel.updateHardCut(id: cut.id, range: TimeRange(start: 8, end: 11)))
        XCTAssertEqual(
            viewModel.edits(for: entryID).first { $0.id == cut.id }?.endSeconds,
            11
        )

        let cutHit = try XCTUnwrap(
            viewModel.waveformEditor.hitTest(at: CGPoint(x: 9.0 / 20.0, y: 0.5))
        )
        XCTAssertEqual(cutHit, .edit(cut.id))
        XCTAssertTrue(viewModel.handleWaveformHit(cutHit))
        XCTAssertEqual(viewModel.selectedAnnotation, .edit(cut.id))
        guard case let .cutForm(hitCutRange, hitCutID) = viewModel.waveformPopover else {
            return XCTFail("Expected cut editor from waveform selection")
        }
        XCTAssertEqual(hitCutRange, TimeRange(start: 8, end: 11))
        XCTAssertEqual(hitCutID, cut.id)

        let levelHit = try XCTUnwrap(
            viewModel.waveformEditor.hitTest(at: CGPoint(x: 16.0 / 20.0, y: 0.5))
        )
        XCTAssertEqual(levelHit, .edit(level.id))
        XCTAssertTrue(viewModel.handleWaveformHit(levelHit))
        XCTAssertEqual(viewModel.selectedAnnotation, .edit(level.id))
        guard case let .levelForm(_, editID, scope) = viewModel.waveformPopover else {
            return XCTFail("Expected level editor from waveform selection")
        }
        XCTAssertEqual(editID, level.id)
        XCTAssertEqual(scope, .range)
        XCTAssertTrue(
            viewModel.updateLevel(id: level.id, range: TimeRange(start: 15, end: 18), gainDB: 4.5)
        )
        let updatedLevel = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.id == level.id })
        XCTAssertEqual(updatedLevel.endSeconds, 18)
        XCTAssertEqual(updatedLevel.gainDB, 4.5)

        XCTAssertTrue(viewModel.updateLevel(id: level.id, range: nil, gainDB: 5))
        let wholeLevel = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.id == level.id })
        XCTAssertNil(wholeLevel.endSeconds)
        XCTAssertEqual(wholeLevel.gainDB, 5)
    }

    func testEditExistingCutRangeValidatesOverlapBoundsAndRestores() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 2, end: 4)))
        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 8, end: 10)))
        let cuts = viewModel.edits(for: entryID).filter { $0.kind == .hardCut }
        let first = try XCTUnwrap(cuts.first { $0.startSeconds == 2 })
        let second = try XCTUnwrap(cuts.first { $0.startSeconds == 8 })

        XCTAssertTrue(viewModel.selectEdit(id: first.id))
        guard case let .cutForm(range, editID) = viewModel.waveformPopover else {
            return XCTFail("Expected anchored cut editor")
        }
        XCTAssertEqual(range, TimeRange(start: 2, end: 4))
        XCTAssertEqual(editID, first.id)

        XCTAssertFalse(viewModel.updateHardCut(id: first.id, range: TimeRange(start: 3, end: 9)))
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(
            try XCTUnwrap(viewModel.edits(for: entryID).first { $0.id == first.id }?.endSeconds),
            4
        )

        XCTAssertFalse(viewModel.updateHardCut(id: first.id, range: TimeRange(start: -1, end: 3)))
        XCTAssertFalse(viewModel.updateHardCut(id: first.id, range: TimeRange(start: 2, end: 25)))
        XCTAssertFalse(viewModel.updateHardCut(id: first.id, range: TimeRange(start: 2, end: 2)))
        XCTAssertFalse(
            viewModel.updateHardCut(
                id: first.id,
                range: TimeRange(start: .nan, end: 3)
            )
        )
        XCTAssertEqual(
            viewModel.edits(for: entryID).first { $0.id == first.id }?.startSeconds,
            2
        )

        XCTAssertTrue(viewModel.updateHardCut(id: first.id, range: TimeRange(start: 2, end: 5)))
        let updated = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.id == first.id })
        XCTAssertEqual(updated.startSeconds, 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(updated.endSeconds), 5, accuracy: 1e-9)
        XCTAssertEqual(second.id, viewModel.edits(for: entryID).first { $0.startSeconds == 8 }?.id)
        XCTAssertTrue(viewModel.waveformEditor.overlays.cutSpans.contains {
            $0.id == first.id && $0.range == TimeRange(start: 2, end: 5)
        })

        XCTAssertTrue(viewModel.restoreEdit(id: first.id))
        XCTAssertNil(viewModel.edits(for: entryID).first { $0.id == first.id })
        XCTAssertNotNil(viewModel.edits(for: entryID).first { $0.id == second.id })
        XCTAssertTrue(viewModel.waveformEditor.overlays.cutSpans.allSatisfy { $0.id != first.id })
    }

    func testWaveformBecomesAvailableWithoutReloadAndKeepsSelectionAndPlayhead() async throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let availability = PassthroughSubject<Void, Never>()
        let context = try makeWorkspace(
            environment: environment,
            track: track,
            seedPeaks: false,
            waveformAvailabilityPublisher: availability.eraseToAnyPublisher()
        )
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertFalse(viewModel.isWaveformReady)
        XCTAssertFalse(viewModel.canAnnotateWaveform)
        XCTAssertTrue(
            viewModel.insertCue(
                entryID: entryID,
                startSeconds: 2,
                endSeconds: 5,
                text: "keep",
                tag: .steady
            )
        )
        let cue = try XCTUnwrap(viewModel.cues(for: entryID).first)
        XCTAssertTrue(viewModel.selectCue(id: cue.id))
        XCTAssertEqual(viewModel.waveformEditor.selection, TimeRange(start: 2, end: 5))
        XCTAssertEqual(viewModel.selectedAnnotation, .cue(cue.id))
        XCTAssertEqual(viewModel.setPlayhead(sourceSeconds: 7.5), 7.5, accuracy: 1e-9)
        guard case let .cueForm(_, cueID) = viewModel.waveformPopover else {
            return XCTFail("Expected cue editor before waveform becomes ready")
        }
        XCTAssertEqual(cueID, cue.id)

        try insertPeaks(for: track, into: environment)
        availability.send(())
        await waitUntil { viewModel.canAnnotateWaveform }

        XCTAssertTrue(viewModel.isWaveformReady)
        XCTAssertTrue(viewModel.waveformEditor.isWaveformReady)
        XCTAssertTrue(viewModel.canAnnotateWaveform)
        XCTAssertEqual(viewModel.playheadSourceSeconds, 7.5, accuracy: 1e-9)
        XCTAssertEqual(viewModel.waveformEditor.selection, TimeRange(start: 2, end: 5))
        XCTAssertEqual(viewModel.selectedAnnotation, .cue(cue.id))
        guard case let .cueForm(_, preservedCueID) = viewModel.waveformPopover else {
            return XCTFail("Expected open cue editor to be preserved")
        }
        XCTAssertEqual(preservedCueID, cue.id)
        XCTAssertTrue(
            viewModel.createCue(
                from: TimeRange(start: 6, end: 8),
                text: "after analysis",
                tag: .build
            )
        )
        XCTAssertTrue(viewModel.cues(for: entryID).contains { $0.text == "after analysis" })
    }

    func testDeleteCutRestoresHiddenCues() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertTrue(
            viewModel.createCue(from: TimeRange(start: 7, end: 7), text: "hidden", tag: .drop)
        )
        let cueID = try XCTUnwrap(viewModel.cues(for: entryID).first?.id)
        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 5, end: 9)))
        let cutID = try XCTUnwrap(
            viewModel.edits(for: entryID).first { $0.kind == .hardCut }?.id
        )

        XCTAssertEqual(viewModel.cueRows(for: entryID).first?.label.isInCut, true)
        XCTAssertEqual(viewModel.waveformEditor.overlays.cues.first?.isDimmed, true)

        XCTAssertTrue(viewModel.restoreEdit(id: cutID))
        XCTAssertTrue(
            viewModel.edits(for: entryID).filter { $0.kind == .hardCut }.isEmpty
        )
        XCTAssertEqual(viewModel.cues(for: entryID).map(\.id), [cueID])

        let row = try XCTUnwrap(viewModel.cueRows(for: entryID).first)
        XCTAssertFalse(row.label.isInCut)
        XCTAssertFalse(row.label.editText.contains("Inside a Hard Cut"))
        XCTAssertEqual(viewModel.waveformEditor.overlays.cues.first?.isDimmed, false)
        XCTAssertTrue(viewModel.waveformEditor.overlays.cutSpans.isEmpty)
    }

    func testWaveformAnnotationActionsDisabledUntilWaveformAvailable() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track, seedPeaks: false)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertFalse(viewModel.waveformEditor.isWaveformReady)
        XCTAssertFalse(viewModel.waveformEditor.canAnnotate)
        XCTAssertFalse(viewModel.canAnnotateWaveform)
        XCTAssertFalse(
            viewModel.createCue(from: TimeRange(start: 2, end: 4), text: "x", tag: nil)
        )
        XCTAssertFalse(viewModel.addCueAtPlayhead(text: "x", tag: nil))
        XCTAssertFalse(
            viewModel.createSegment(from: TimeRange(start: 2, end: 4), name: "x", tag: .build)
        )
        XCTAssertFalse(viewModel.createHardCut(from: TimeRange(start: 2, end: 4)))
        XCTAssertFalse(viewModel.createLevel(from: TimeRange(start: 2, end: 4), gainDB: 2))
        XCTAssertFalse(viewModel.createLevel(from: nil, gainDB: 2))
        XCTAssertFalse(viewModel.canCreateEdit(range: TimeRange(start: 2, end: 4)))
        XCTAssertTrue(viewModel.cues(for: entryID).isEmpty)
        XCTAssertTrue(viewModel.edits(for: entryID).isEmpty)
        XCTAssertTrue(viewModel.segments(for: entryID).isEmpty)
        XCTAssertNil(viewModel.waveformPopover)

        viewModel.presentCueAtPlayhead()
        XCTAssertNil(viewModel.waveformPopover)

        viewModel.waveformEditor.pointerDown(atNormalizedX: 0.2)
        viewModel.waveformEditor.pointerMove(toNormalizedX: 0.6)
        viewModel.waveformEditor.pointerUp(atNormalizedX: 0.6)
        XCTAssertNil(viewModel.waveformEditor.selection)
        let fakeRequest = SelectionRequest(
            range: TimeRange(start: 2, end: 4),
            anchorNormalizedX: 0.3
        )
        viewModel.presentSelectionPopover(fakeRequest)
        XCTAssertNil(viewModel.waveformPopover)

        try insertPeaks(for: track, into: environment)
        viewModel.reload()

        XCTAssertTrue(viewModel.waveformEditor.isWaveformReady)
        XCTAssertTrue(viewModel.canAnnotateWaveform)
        XCTAssertTrue(
            viewModel.createCue(from: TimeRange(start: 2, end: 4), text: "now", tag: .build)
        )
        XCTAssertEqual(viewModel.cues(for: entryID).first?.text, "now")
    }

    func testInlineCuePresentsPointFormAtPlayhead() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        viewModel.setPlayhead(sourceSeconds: 7.5)
        XCTAssertEqual(viewModel.performInlineAnnotationAction(.cue), .presented)
        guard case let .cueForm(range, cueID) = viewModel.waveformPopover else {
            return XCTFail("Expected cue form popover")
        }
        XCTAssertEqual(range, TimeRange(start: 7.5, end: 7.5))
        XCTAssertNil(cueID)
        XCTAssertNil(viewModel.selectedAnnotation)

        XCTAssertTrue(
            viewModel.applySelection(.cue(text: "Point", tag: .build), to: range)
        )
        let cue = try XCTUnwrap(viewModel.cues(for: entryID).first)
        XCTAssertEqual(cue.startSeconds, 7.5, accuracy: 1e-9)
        XCTAssertNil(cue.endSeconds)
        XCTAssertEqual(cue.text, "Point")
    }

    func testInlineVolumeUsesWholeTrackWithoutRangeAndSelectionRangeWhenPresent() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel

        XCTAssertNil(viewModel.waveformEditor.selection)
        XCTAssertEqual(viewModel.performInlineAnnotationAction(.volume), .presented)
        XCTAssertEqual(
            viewModel.waveformPopover,
            .levelForm(range: nil, editID: nil, scope: .wholeTrack)
        )

        let selection = TimeRange(start: 4, end: 8)
        viewModel.waveformEditor.selectSourceRange(selection)
        XCTAssertEqual(viewModel.performInlineAnnotationAction(.volume), .presented)
        XCTAssertEqual(
            viewModel.waveformPopover,
            .levelForm(range: selection, editID: nil, scope: .range)
        )
    }

    func testInlineSegmentNeedsRangeThenPresentsForSelection() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertTrue(viewModel.createCue(from: TimeRange(start: 1, end: 2), text: "cue", tag: nil))
        let cue = try XCTUnwrap(viewModel.cues(for: entryID).first)
        XCTAssertTrue(viewModel.selectCue(id: cue.id))
        XCTAssertNotNil(viewModel.selectedAnnotation)
        viewModel.dismissWaveformPopover(clearSelection: false)
        viewModel.waveformEditor.selectSourceRange(nil)

        XCTAssertEqual(viewModel.performInlineAnnotationAction(.segment), .needsRange)
        XCTAssertNil(viewModel.waveformPopover)
        XCTAssertNotNil(viewModel.selectedAnnotation)

        let selection = TimeRange(start: 4, end: 8)
        viewModel.waveformEditor.selectSourceRange(selection)
        XCTAssertEqual(viewModel.performInlineAnnotationAction(.segment), .presented)
        XCTAssertEqual(
            viewModel.waveformPopover,
            .segmentForm(range: selection, segmentID: nil)
        )
        XCTAssertNil(viewModel.selectedAnnotation)
    }

    func testInlineCutNeedsRangeThenCreatesHardCutFromSelectionAndRejectsOverlap() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertEqual(viewModel.performInlineAnnotationAction(.cut), .needsRange)
        XCTAssertNil(viewModel.waveformPopover)
        XCTAssertTrue(viewModel.edits(for: entryID).isEmpty)

        let selection = TimeRange(start: 2, end: 5)
        viewModel.waveformEditor.selectSourceRange(selection)
        XCTAssertEqual(viewModel.performInlineAnnotationAction(.cut), .created)
        XCTAssertNil(viewModel.waveformPopover)
        XCTAssertNil(viewModel.waveformEditor.selection)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.edits(for: entryID).count, 1)
        XCTAssertEqual(viewModel.edits(for: entryID).first?.kind, .hardCut)
        XCTAssertEqual(viewModel.edits(for: entryID).first?.startSeconds, 2)
        XCTAssertEqual(viewModel.edits(for: entryID).first?.endSeconds, 5)

        let overlapping = TimeRange(start: 4, end: 7)
        viewModel.waveformEditor.selectSourceRange(overlapping)
        XCTAssertEqual(viewModel.performInlineAnnotationAction(.cut), .rejected)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.edits(for: entryID).count, 1)
    }

    func testInlineActionsUnavailableWhileWaveformPendingOrReadOnly() throws {
        let environment = try makeEnvironment()
        let pendingTrack = try importTrack(into: environment)
        let pending = try makeWorkspace(
            environment: environment,
            track: pendingTrack,
            seedPeaks: false
        )
        let pendingViewModel = pending.viewModel
        let allActions: [InlineAnnotationAction] = [.cue, .segment, .cut, .volume]

        XCTAssertFalse(pendingViewModel.canAnnotateWaveform)
        XCTAssertFalse(pendingViewModel.waveformEditor.isWaveformReady)
        for action in allActions {
            XCTAssertEqual(
                pendingViewModel.performInlineAnnotationAction(action),
                .unavailable
            )
        }
        XCTAssertNil(pendingViewModel.waveformPopover)
        XCTAssertTrue(pendingViewModel.cues(for: pending.entry.id).isEmpty)
        XCTAssertTrue(pendingViewModel.edits(for: pending.entry.id).isEmpty)
        XCTAssertTrue(pendingViewModel.segments(for: pending.entry.id).isEmpty)

        let readyTrack = try importTrack(into: environment)
        let ready = try makeWorkspace(environment: environment, track: readyTrack)
        let readyViewModel = ready.viewModel
        readyViewModel.mode = .live
        XCTAssertTrue(readyViewModel.waveformEditor.isReadOnly)
        XCTAssertFalse(readyViewModel.canAnnotateWaveform)
        for action in allActions {
            XCTAssertEqual(
                readyViewModel.performInlineAnnotationAction(action),
                .unavailable
            )
        }
        XCTAssertNil(readyViewModel.waveformPopover)
        XCTAssertTrue(readyViewModel.cues(for: ready.entry.id).isEmpty)
        XCTAssertTrue(readyViewModel.edits(for: ready.entry.id).isEmpty)
        XCTAssertTrue(readyViewModel.segments(for: ready.entry.id).isEmpty)
    }

    func testSelectionOptionsAreCuesFirstWithExactSubtitles() {
        XCTAssertEqual(WaveformSelectionOption.allCases, [.cue, .segment, .edit])
        XCTAssertEqual(WaveformSelectionOption.cue.title, "Cue")
        XCTAssertEqual(WaveformSelectionOption.cue.subtitle, "Note/time marker for this playlist")
        XCTAssertEqual(WaveformSelectionOption.segment.title, "Segment")
        XCTAssertEqual(
            WaveformSelectionOption.segment.subtitle,
            "Reusable range saved to this track"
        )
        XCTAssertEqual(WaveformSelectionOption.edit.title, "Edit")
        XCTAssertEqual(WaveformSelectionOption.edit.subtitle, "Cut or volume change")
    }

    func testEditOptionsUseHardCutAndVolumeLevelTitlesAndSubtitles() {
        XCTAssertEqual(WaveformEditOption.allCases, [.cut, .level])
        XCTAssertEqual(WaveformEditOption.cut.title, "Hard Cut")
        XCTAssertEqual(WaveformEditOption.cut.subtitle, "Remove audio range from playback")
        XCTAssertEqual(WaveformEditOption.level.title, "Volume (Level)")
        XCTAssertEqual(
            WaveformEditOption.level.subtitle,
            "Changes loudness over a range or the whole track"
        )
    }

    func testCommitWaveformSelectionManipulationUpdatesCueSegmentAndEdits() throws {
        let environment = try makeEnvironment()
        let track = try importTrack(seconds: 20, into: environment)
        let context = try makeWorkspace(environment: environment, track: track)
        let viewModel = context.viewModel
        let entryID = context.entry.id

        XCTAssertTrue(viewModel.createCue(from: TimeRange(start: 5, end: 10), text: "range", tag: .build))
        let rangeCue = try XCTUnwrap(viewModel.cues(for: entryID).first)
        XCTAssertTrue(viewModel.selectCue(id: rangeCue.id))
        XCTAssertTrue(viewModel.commitWaveformSelectionManipulation(TimeRange(start: 6, end: 11)))
        let updatedCue = try XCTUnwrap(viewModel.cues(for: entryID).first)
        XCTAssertEqual(updatedCue.startSeconds, 6, accuracy: 1e-9)
        XCTAssertEqual(updatedCue.endSeconds ?? -1, 11, accuracy: 1e-9)

        XCTAssertTrue(viewModel.createCue(from: TimeRange(start: 2, end: 2), text: "point", tag: .drop))
        let pointCue = try XCTUnwrap(viewModel.cues(for: entryID).first { $0.endSeconds == nil })
        XCTAssertTrue(viewModel.selectCue(id: pointCue.id))
        XCTAssertEqual(viewModel.waveformEditor.selection, TimeRange(start: 2, end: 2))
        XCTAssertTrue(viewModel.commitWaveformSelectionManipulation(TimeRange(start: 3, end: 3)))
        let movedPoint = try XCTUnwrap(viewModel.cues(for: entryID).first { $0.id == pointCue.id })
        XCTAssertEqual(movedPoint.startSeconds, 3, accuracy: 1e-9)
        XCTAssertNil(movedPoint.endSeconds)

        XCTAssertTrue(viewModel.createSegment(from: TimeRange(start: 4, end: 8), name: "Build", tag: .build))
        let segment = try XCTUnwrap(viewModel.segments(for: entryID).first)
        XCTAssertTrue(viewModel.selectSegment(id: segment.id))
        XCTAssertTrue(viewModel.commitWaveformSelectionManipulation(TimeRange(start: 5, end: 9)))
        let updatedSegment = try XCTUnwrap(viewModel.segments(for: entryID).first)
        XCTAssertEqual(updatedSegment.startSeconds, 5, accuracy: 1e-9)
        XCTAssertEqual(updatedSegment.endSeconds, 9, accuracy: 1e-9)

        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 12, end: 14)))
        let cut = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.kind == .hardCut })
        XCTAssertTrue(viewModel.selectEdit(id: cut.id))
        XCTAssertTrue(viewModel.commitWaveformSelectionManipulation(TimeRange(start: 13, end: 16)))
        XCTAssertEqual(
            viewModel.edits(for: entryID).first { $0.id == cut.id }?.endSeconds ?? -1,
            16,
            accuracy: 1e-9
        )

        XCTAssertTrue(viewModel.createHardCut(from: TimeRange(start: 17, end: 18)))
        let secondCut = try XCTUnwrap(viewModel.edits(for: entryID).first {
            $0.kind == .hardCut && $0.id != cut.id
        })
        XCTAssertTrue(viewModel.selectEdit(id: secondCut.id))
        XCTAssertFalse(viewModel.commitWaveformSelectionManipulation(TimeRange(start: 15.5, end: 18)))
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.waveformEditor.selection, TimeRange(start: 17, end: 18))
        let unchanged = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.id == secondCut.id })
        XCTAssertEqual(unchanged.startSeconds, 17, accuracy: 1e-9)
        XCTAssertEqual(unchanged.endSeconds ?? -1, 18, accuracy: 1e-9)

        XCTAssertTrue(viewModel.createLevel(from: TimeRange(start: 18, end: 19), gainDB: -3))
        let level = try XCTUnwrap(viewModel.edits(for: entryID).first { $0.kind == .level })
        XCTAssertTrue(viewModel.selectEdit(id: level.id))
        XCTAssertTrue(viewModel.commitWaveformSelectionManipulation(TimeRange(start: 18.5, end: 19.5)))
        XCTAssertEqual(
            viewModel.edits(for: entryID).first { $0.id == level.id }?.startSeconds ?? -1,
            18.5,
            accuracy: 1e-9
        )
    }
}
