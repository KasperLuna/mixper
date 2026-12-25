import Foundation

enum ManualBPMEditError: Error, Equatable {
    case invalidBPM
    case trackNotFound(UUID)
}

/// Shared manual BPM persistence path. Both the Library inline correction and
/// the Track Inspector go through this store so the lock semantics and stored
/// analysis columns cannot drift.
struct ManualBPMEditStore {
    private let repository: LibraryRepository
    private let analysisStore: LibraryAnalysisStore

    init(store: LibraryStore, repository: LibraryRepository) {
        self.repository = repository
        self.analysisStore = LibraryAnalysisStore(store: store)
    }

    init(repository: LibraryRepository, analysisStore: LibraryAnalysisStore) {
        self.repository = repository
        self.analysisStore = analysisStore
    }

    /// Locks `bpm` as the effective BPM for the Track, creating a manual
    /// analysis row if none exists yet. Returns the persisted analysis.
    @discardableResult
    func setManualBPM(trackID: UUID, bpm: Double) throws -> AudioAnalysis {
        guard bpm.isFinite, bpm > 0 else {
            throw ManualBPMEditError.invalidBPM
        }
        guard let track = try repository.loadTrack(id: trackID) else {
            throw ManualBPMEditError.trackNotFound(trackID)
        }
        var analysis: AudioAnalysis
        if let existing = try analysisStore.latestAnalysis(contentSHA256: track.contentSHA256) {
            analysis = existing
        } else {
            analysis = AudioAnalysis(
                contentSHA256: track.contentSHA256,
                analyzerVersion: "manual",
                bpmTag: track.bpmTag,
                bpmDetected: nil,
                bpmEffective: nil,
                bpmState: .unmeasured,
                bpmLocked: false,
                octaveAmbiguous: false,
                integratedLUFS: nil,
                truePeakDBTP: nil,
                appliedGainDB: nil,
                peakLimited: false,
                loudnessShortfallLU: nil
            )
        }
        if case .unmeasured = analysis.bpmState {
            analysis.bpmState = .measured(confidence: .high)
        }
        BeatGrid.lockEffectiveBPM(&analysis, bpm)
        try analysisStore.persistManualBPM(analysis)
        return analysis
    }
}
