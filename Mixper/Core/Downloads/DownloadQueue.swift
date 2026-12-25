import Foundation
import Combine

struct DownloadJob: Identifiable, Equatable {
    enum State: Equatable {
        case queued
        case running
        case completed(URL)
        case failed(DownloadError)
    }

    let id: UUID
    let url: URL
    let destinationFolder: URL
    var state: State = .queued

    var isTerminal: Bool {
        switch state {
        case .queued, .running: return false
        case .completed, .failed: return true
        }
    }

    var titleText: String {
        let host = url.host ?? url.absoluteString
        let path = url.path
        return path.isEmpty || path == "/" ? host : "\(host)\(path)"
    }
}

@MainActor
final class DownloadQueue: ObservableObject {
    @Published private(set) var jobs: [DownloadJob] = []

    var hasActiveJobs: Bool {
        jobs.contains { $0.state == .queued || $0.state == .running }
    }

    /// Called after a job finishes downloading, with the file URL and the
    /// destination Source Folder. The owner triggers folder scan/import.
    var onFileDownloaded: ((URL, URL) -> Void)?

    private let service: DownloadService
    private var deliveredOutputPaths: Set<String> = []
    private var workerTask: Task<Void, Never>?

    init(service: DownloadService = MediaDownloadService()) {
        self.service = service
    }

    private static func jobKey(url: URL, destinationFolder: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let scheme = components?.scheme?.lowercased()
        let host = components?.host?.lowercased()
        components?.scheme = scheme
        components?.host = host
        let normalizedURL = components?.url?.absoluteString ?? url.absoluteString
        return normalizedURL + "|" + destinationFolder.standardizedFileURL.path
    }

    @discardableResult
    func enqueue(urls: [URL], destinationFolder: URL) -> [UUID] {
        guard !urls.isEmpty else { return [] }
        var acceptedKeys = Set<String>()
        var newJobs: [DownloadJob] = []
        for url in urls {
            let key = Self.jobKey(url: url, destinationFolder: destinationFolder)
            guard acceptedKeys.insert(key).inserted else { continue }
            let alreadyHandled = jobs.contains { job in
                guard Self.jobKey(
                    url: job.url,
                    destinationFolder: job.destinationFolder
                ) == key else { return false }
                switch job.state {
                case .queued, .running, .completed:
                    return true
                case .failed:
                    return false
                }
            }
            guard !alreadyHandled else { continue }
            newJobs.append(
                DownloadJob(id: UUID(), url: url, destinationFolder: destinationFolder)
            )
        }
        guard !newJobs.isEmpty else { return [] }
        jobs.append(contentsOf: newJobs)
        let ids = newJobs.map(\.id)
        startWorkerIfNeeded()
        return ids
    }

    private func startWorkerIfNeeded() {
        guard workerTask == nil else { return }
        workerTask = Task { [weak self] in
            await self?.drainQueue()
        }
    }

    private func drainQueue() async {
        while let next = jobs.first(where: {
            if case .queued = $0.state { return true }
            return false
        }) {
            await process(ids: [next.id], destinationFolder: next.destinationFolder)
        }
        workerTask = nil
    }

    /// Sequential runner; exposed for tests and queued tasks.
    func process(ids: [UUID], destinationFolder: URL) async {
        for id in ids {
            guard let index = jobs.firstIndex(where: { $0.id == id }),
                  case .queued = jobs[index].state else { continue }
            let url = jobs[index].url
            jobs[index].state = .running
            do {
                let fileURL = try await service.download(
                    DownloadRequest(url: url, destinationFolder: destinationFolder)
                )
                if let currentIndex = jobs.firstIndex(where: { $0.id == id }),
                   case .running = jobs[currentIndex].state {
                    jobs[currentIndex].state = .completed(fileURL)
                }
                let outputKey = fileURL.standardizedFileURL.path
                if deliveredOutputPaths.insert(outputKey).inserted {
                    onFileDownloaded?(fileURL, destinationFolder)
                }
            } catch {
                if let currentIndex = jobs.firstIndex(where: { $0.id == id }),
                   case .running = jobs[currentIndex].state {
                    jobs[currentIndex].state = .failed(
                        error as? DownloadError ?? .processFailed(error.localizedDescription)
                    )
                }
            }
        }
    }
}
