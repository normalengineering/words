import DictKit
import Foundation

/// Launch arguments for UI tests, honored in Debug builds only. `-uitest` gives a throwaway
/// library seeded with `StarDictFixture`, in-memory SwiftData, default settings and a fake
/// downloader.
enum UITestSupport {
    static var isActive: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-uitest")
        #else
        false
        #endif
    }

    /// `-uitest-empty` starts with no dictionaries.
    static var startsEmpty: Bool { ProcessInfo.processInfo.arguments.contains("-uitest-empty") }

    /// `-uitest-undo-seconds 1` shortens the Undo window after removing a dictionary.
    static var undoWindow: Duration {
        .seconds(argument(after: "-uitest-undo-seconds").flatMap(Double.init) ?? 8)
    }

    private static func argument(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static let catalog = Catalog(dictionaries: [
        CatalogEntry(
            id: "uitest-wiktionary",
            name: "Test Wiktionary",
            collection: "Wiktionary",
            from: "en",
            to: "en",
            url: URL(string: "https://example.invalid/test.tar")!,
            size: 2048,
            entries: StarDictFixture.entries.count,
            license: "CC BY-SA 4.0"
        ),
    ])

    /// Installs the fixture before the library loads, so the first screen already has it.
    static func seedDictionaries(into library: DictionaryLibrary) {
        guard !startsEmpty else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "uitest-seed-\(UUID().uuidString)")
        do {
            try StarDictFixture.write(to: folder, name: "Test Dictionary")
        } catch {
            assertionFailure("Couldn't write the UI test dictionary: \(error)")
            return
        }
        let request = DictionaryInstaller.Request(sources: [folder], languages: DictionaryLanguages(from: "en", to: "en"))
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            if let staged = try? await DictionaryInstaller(library: library).stage(request) {
                _ = try? library.commit(staged)
            }
            semaphore.signal()
        }
        semaphore.wait()
    }
}

/// "Downloads" by writing the fixture dictionary, so catalog flows can be UI tested offline.
@MainActor
final class UITestDownloader: Downloading {
    weak var delegate: (any DownloadDelegate)?
    private var tasks: [String: (attempt: UUID, task: Task<Void, Never>)] = [:]

    func start(id: String, url _: URL, context: String, allowsCellular _: Bool) {
        tasks.removeValue(forKey: id)?.task.cancel()
        let attempt = UUID()
        tasks[id] = (attempt, Task { [weak self] in
            defer {
                if self?.tasks[id]?.attempt == attempt {
                    self?.tasks.removeValue(forKey: id)
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(300))
                self?.delegate?.downloadDidProgress(id: id, context: context, fraction: 0.5)
                try await Task.sleep(for: .milliseconds(300))
                let folder = FileManager.default.temporaryDirectory.appending(path: "uitest-download-\(UUID().uuidString)")
                try StarDictFixture.write(to: folder, name: "Test Wiktionary")
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: folder)
                    return
                }
                self?.delegate?.downloadDidFinish(id: id, context: context, file: folder)
            } catch is CancellationError {
                return
            } catch {
                self?.delegate?.downloadDidFail(id: id, context: context, error: error)
            }
        })
    }

    func cancel(id: String) {
        tasks.removeValue(forKey: id)?.task.cancel()
    }

    func activeDownloads() async -> [(id: String, context: String)] { [] }
}
