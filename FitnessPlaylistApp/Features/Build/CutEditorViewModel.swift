import Foundation
import Combine

/// Cut editor: waveform (Task 5 peaks), trim/fade/crossfade with the 2 s fade /
/// 4 s transition defaults, and beat-snap as a **confirmable suggestion** — the
/// view model never moves a boundary on its own. Saving validates through
/// `CutGeometry` (a failure is a named error, no write) and always forks the cut
/// so another playlist sharing it is untouched.
///
/// Waveform drawing is AppKit (`NSView`/`CALayer`) in `CutEditorView`: SwiftUI's
/// `Canvas` is adequate for the overview but not for thousands of peak buckets
/// dragged under the cursor. Everything else is SwiftUI.
@MainActor
final class CutEditorViewModel: ObservableObject {
    enum WaveformState: Equatable {
        case loading
        case available(WaveformPeaks)
        case unavailable(String)
    }

    enum SaveError: Error, Equatable {
        case invalid(String)
    }

    struct SnapSuggestion: Equatable {
        enum Edge: Equatable { case trimIn, trimOut }
        var edge: Edge
        var seconds: Double
    }

    let playlistID: UUID
    let item: PlaylistItem
    let track: Track

    @Published private(set) var baseCut: Cut
    @Published private(set) var waveform: WaveformState = .loading
    /// Persisted beat grid; loaded from the store unless a test/preview injects
    /// one. Snap is offered only while this is non-empty.
    @Published private(set) var beats: [Beat]
    @Published private(set) var pendingTrimSnap: SnapSuggestion? = nil
    @Published private(set) var pendingCrossfadeSeconds: Double? = nil
    @Published private(set) var lastError: String? = nil

    @Published var inFrame: Int64
    @Published var outFrame: Int64
    @Published var fadeInSeconds: Double
    @Published var fadeOutSeconds: Double
    @Published var transitionOutSeconds: Double

    private let repository: BuildRepository
    /// Non-nil = injected seam (tests/preview); `nil` = read the store.
    private let injectedBeats: [Beat]?
    /// Transition value currently stored on the playlist item; updated on save.
    private var storedTransitionOutSeconds: Double

    /// Exact Double epsilon for draft-vs-stored comparisons.
    private static let changeEpsilon = 1e-9

    var hasUnsavedChanges: Bool {
        if inFrame != baseCut.inFrame { return true }
        if outFrame != baseCut.outFrame { return true }
        if abs(fadeInSeconds - baseCut.fadeInSeconds) > Self.changeEpsilon { return true }
        if abs(fadeOutSeconds - baseCut.fadeOutSeconds) > Self.changeEpsilon { return true }
        if abs(transitionOutSeconds - storedTransitionOutSeconds) > Self.changeEpsilon {
            return true
        }
        return false
    }

    init(
        playlistID: UUID,
        item: PlaylistItem,
        track: Track,
        cut: Cut,
        repository: BuildRepository,
        beats: [Beat]? = nil
    ) {
        self.playlistID = playlistID
        self.item = item
        self.track = track
        self.baseCut = cut
        self.repository = repository
        self.injectedBeats = beats
        self.beats = beats ?? []
        self.inFrame = cut.inFrame
        self.outFrame = cut.outFrame
        self.fadeInSeconds = cut.fadeInSeconds
        self.fadeOutSeconds = cut.fadeOutSeconds
        let storedTransition: Double
        if case let .track(_, _, transition) = item.kind, let transition {
            storedTransition = transition
        } else {
            storedTransition = PlaylistScheduler.defaultTransitionOutSeconds
        }
        self.storedTransitionOutSeconds = storedTransition
        self.transitionOutSeconds = storedTransition
    }

    // MARK: - Waveform

    func loadWaveform() {
        do {
            if let peaks = try WaveformPeaks.peaks(
                for: track.contentSHA256,
                resolvedPeaksPerSecond: WaveformPeaks.defaultPeaksPerSecond,
                in: repository.store
            ) {
                waveform = .available(peaks)
            } else {
                waveform = .unavailable("Waveform not generated yet — this track is still analyzing")
            }
        } catch {
            waveform = .unavailable("Waveform unavailable: \(error)")
        }
    }

    // MARK: - Beat grid

    /// Production path: read the persisted grid for the latest analyzer version
    /// present. An injected seam (tests/preview) is used verbatim instead.
    func loadBeats() {
        if let injectedBeats {
            beats = injectedBeats
            return
        }
        do {
            beats = try repository.loadLatestBeats(contentSHA256: track.contentSHA256)
        } catch {
            beats = []
        }
    }

    // MARK: - Beat-snap suggestions (never applied silently)

    func suggestTrimSnap(atFrame frame: Int64, edge: SnapSuggestion.Edge) -> Double? {
        guard !beats.isEmpty else { return nil }
        let seconds = frameToSeconds(frame)
        let snapped = BeatGrid.snapToDownbeat(seconds, beats: beats)
        guard abs(snapped - seconds) > 0.000_001 else { return nil }
        pendingTrimSnap = SnapSuggestion(edge: edge, seconds: snapped)
        return snapped
    }

    func confirmTrimSnap() {
        guard let suggestion = pendingTrimSnap else { return }
        let frame = secondsToFrame(suggestion.seconds)
        switch suggestion.edge {
        case .trimIn: inFrame = frame
        case .trimOut: outFrame = frame
        }
        pendingTrimSnap = nil
    }

    func suggestCrossfadeQuantized(seconds: Double) -> Double? {
        guard !beats.isEmpty else { return nil }
        let quantized = BeatGrid.quantizeCrossfade(seconds: seconds, beats: beats)
        guard abs(quantized - seconds) > 0.000_001 else { return nil }
        pendingCrossfadeSeconds = quantized
        return quantized
    }

    func confirmCrossfadeQuantization() {
        guard let quantized = pendingCrossfadeSeconds else { return }
        transitionOutSeconds = quantized
        pendingCrossfadeSeconds = nil
    }

    func dismissSuggestion() {
        pendingTrimSnap = nil
        pendingCrossfadeSeconds = nil
    }

    // MARK: - Save (validate → fork → repoint)

    @discardableResult
    func save() throws -> Cut {
        var edited = baseCut
        edited.inFrame = inFrame
        edited.outFrame = outFrame
        edited.fadeInSeconds = max(fadeInSeconds, 0)
        edited.fadeOutSeconds = max(fadeOutSeconds, 0)

        do {
            try CutGeometry.validate(cut: edited, trackFrames: track.durationFrames)
        } catch {
            let message = String(describing: error)
            lastError = message
            throw SaveError.invalid(message)
        }

        let transition = max(transitionOutSeconds, 0)
        do {
            let fork = try repository.editCut(
                playlistID: playlistID,
                itemID: item.id,
                original: baseCut,
                edited: edited,
                transitionOutSeconds: transition
            )
            baseCut = fork
            inFrame = fork.inFrame
            outFrame = fork.outFrame
            fadeInSeconds = fork.fadeInSeconds
            fadeOutSeconds = fork.fadeOutSeconds
            transitionOutSeconds = transition
            storedTransitionOutSeconds = transition
            lastError = nil
            return fork
        } catch {
            lastError = String(describing: error)
            throw error
        }
    }

    // MARK: - Seconds ↔ frames

    func frameToSeconds(_ frame: Int64) -> Double {
        guard track.sampleRate > 0 else { return 0 }
        return Double(frame) / track.sampleRate
    }

    func secondsToFrame(_ seconds: Double) -> Int64 {
        Int64((seconds * track.sampleRate).rounded())
    }
}
