import DictKit
import Foundation

/// Receives download events. Events can arrive after a relaunch, so each carries the `context`
/// it was started with instead of relying on in-memory state.
@MainActor
protocol DownloadDelegate: AnyObject {
    func downloadDidProgress(id: String, context: String, fraction: Double?)
    func downloadDidFinish(id: String, context: String, file: URL)
    func downloadDidFail(id: String, context: String, error: any Error)
}

@MainActor
protocol Downloading: AnyObject {
    var delegate: (any DownloadDelegate)? { get set }
    /// `allowsCellular: false` waits for Wi‑Fi (and outside Low Data Mode) before downloading.
    func start(id: String, url: URL, context: String, allowsCellular: Bool)
    func cancel(id: String)
    /// IDs of downloads still running, including ones started before a relaunch.
    func activeDownloads() async -> [(id: String, context: String)]
    /// Tracks install work started from completed downloads so background relaunches aren't
    /// completed before installation finishes.
    func beginBackgroundWork()
    func endBackgroundWork()
}

extension Downloading {
    func beginBackgroundWork() {}
    func endBackgroundWork() {}
}

/// Downloads with a background `URLSession`, so large dictionaries keep downloading when the
/// app is suspended or even terminated by the system.
final class BackgroundDownloader: NSObject, Downloading {
    static let sessionIdentifier = "org.normalengineering.words.downloads"
    static let shared = BackgroundDownloader(
        inbox: DictionaryLibrary.shared(appGroup: SharedConstants.appGroup).root
            .appending(path: "Downloads", directoryHint: .isDirectory)
    )

    weak var delegate: (any DownloadDelegate)?
    private var backgroundCompletionHandler: (() -> Void)?
    private var backgroundEventsFinished = false
    private var pendingBackgroundWork = 0
    private nonisolated let inbox: URL
    private var lastReported: [Int: Date] = [:]

    private lazy var session: URLSession = {
        // Finished downloads are moved here and deleted once installed. Until the session exists,
        // nothing in this process has been delivered, so anything here is from an earlier run that
        // ended mid-install and will never be installed.
        try? FileManager.default.removeItem(at: inbox)
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    init(inbox: URL) {
        self.inbox = inbox
        super.init()
    }

    func start(id: String, url: URL, context: String, allowsCellular: Bool) {
        let session = session
        let request = {
            var request = URLRequest(url: url)
            request.allowsCellularAccess = allowsCellular
            request.allowsExpensiveNetworkAccess = allowsCellular
            request.allowsConstrainedNetworkAccess = allowsCellular
            return request
        }()
        // Created now rather than in the `getAllTasks` callback, so a `cancel(id:)` called right
        // after this always finds it.
        let task = session.downloadTask(with: request)
        task.taskDescription = Self.encode(id: id, context: context)
        task.resume()
        session.getAllTasks { tasks in
            // One download per dictionary: drop any earlier attempt that's still running. Task
            // identifiers increase, so a later `start` for the same dictionary is left alone.
            for other in tasks where other.taskIdentifier < task.taskIdentifier && Self.decode(other.taskDescription)?.id == id {
                other.cancel()
            }
        }
    }

    /// Stores the OS background completion handler and reconnects the lazy background session
    /// without waiting for a foreground scene.
    func handleBackgroundEvents(completionHandler: @escaping () -> Void) {
        backgroundEventsFinished = false
        backgroundCompletionHandler = completionHandler
        _ = session
    }

    func beginBackgroundWork() {
        pendingBackgroundWork += 1
    }

    func endBackgroundWork() {
        pendingBackgroundWork = max(0, pendingBackgroundWork - 1)
        completeBackgroundSessionIfReady()
    }

    private func completeBackgroundSessionIfReady() {
        guard backgroundEventsFinished, pendingBackgroundWork == 0, let handler = backgroundCompletionHandler else { return }
        backgroundCompletionHandler = nil
        backgroundEventsFinished = false
        handler()
    }

    func cancel(id: String) {
        session.getAllTasks { tasks in
            for task in tasks where Self.decode(task.taskDescription)?.id == id {
                task.cancel()
            }
        }
    }

    func activeDownloads() async -> [(id: String, context: String)] {
        // Newest first: if the app was killed before a replaced attempt was cancelled, the
        // caller keeps the first one per dictionary, which should be the replacement.
        await session.allTasks
            .filter { $0.state == .running || $0.state == .suspended }
            .sorted { $0.taskIdentifier > $1.taskIdentifier }
            .compactMap { Self.decode($0.taskDescription) }
    }

    nonisolated private static func encode(id: String, context: String) -> String {
        id + "\n" + context
    }

    nonisolated private static func decode(_ description: String?) -> (id: String, context: String)? {
        guard let description, let newline = description.firstIndex(of: "\n") else { return nil }
        return (String(description[..<newline]), String(description[description.index(after: newline)...]))
    }
}

extension BackgroundDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData _: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let (id, context) = Self.decode(downloadTask.taskDescription) else { return }
        let fraction = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            // Throttle to ~10 updates a second.
            let now = Date()
            if let last = self.lastReported[taskID], now.timeIntervalSince(last) < 0.1 { return }
            self.lastReported[taskID] = now
            self.delegate?.downloadDidProgress(id: id, context: context, fraction: fraction)
        }
    }

    nonisolated func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let (id, context) = Self.decode(downloadTask.taskDescription) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200 ..< 300).contains(status) else {
            // Main queue (FIFO), like the other outcomes, so it's delivered before any later
            // `urlSessionDidFinishEvents` completes the background session.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.delegate?.downloadDidFail(id: id, context: context, error: URLError(.badServerResponse))
                }
            }
            return
        }
        // The file is deleted when this method returns, so move it synchronously.
        let destination = inbox.appending(path: "\(UUID().uuidString)-\(downloadTask.originalRequest?.url?.lastPathComponent ?? "download")")
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: destination)
            // Dispatch on main queue (FIFO) so `downloadDidFinish` calls `beginBackgroundWork()`
            // before any subsequent `urlSessionDidFinishEvents` runs.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.delegate?.downloadDidFinish(id: id, context: context, file: destination)
                }
            }
        } catch {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.delegate?.downloadDidFail(id: id, context: context, error: error)
                }
            }
        }
    }

    nonisolated func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let taskID = task.taskIdentifier
        let decoded = error.flatMap { _ in Self.decode(task.taskDescription) }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.lastReported.removeValue(forKey: taskID)
                if let error, let (id, context) = decoded {
                    self.delegate?.downloadDidFail(id: id, context: context, error: error)
                }
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.backgroundEventsFinished = true
                self.completeBackgroundSessionIfReady()
            }
        }
    }
}
