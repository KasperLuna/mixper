import Foundation
import Combine

/// UI-facing analysis queue model: publishes the queue snapshot and job list on
/// the main actor, and forwards Retry.
@MainActor
final class AnalysisMonitor: ObservableObject {
    @Published private(set) var snapshot: AnalysisQueueSnapshot
    @Published private(set) var jobs: [AnalysisJob]

    private let queue: AnalysisQueue

    init(queue: AnalysisQueue) {
        self.queue = queue
        self.snapshot = queue.snapshot()
        self.jobs = queue.jobs()
        queue.onStateChange = { [weak self, weak queue] snapshot in
            let jobs = queue?.jobs() ?? []
            Task { @MainActor [weak self] in
                self?.apply(snapshot: snapshot, jobs: jobs)
            }
        }
    }

    func retry(trackID: UUID) {
        queue.retry(trackID: trackID)
    }

    func refresh() {
        apply(snapshot: queue.snapshot(), jobs: queue.jobs())
    }

    private func apply(snapshot: AnalysisQueueSnapshot, jobs: [AnalysisJob]) {
        if self.snapshot != snapshot { self.snapshot = snapshot }
        if self.jobs != jobs { self.jobs = jobs }
    }
}
