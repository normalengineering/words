import DictKit
import Foundation
@testable import Words

/// Records started downloads; tests finish or fail them explicitly.
@MainActor
final class FakeDownloader: Downloading {
    weak var delegate: (any DownloadDelegate)?
    private(set) var started: [(id: String, url: URL, context: String)] = []
    private(set) var cancelled: [String] = []
    var active: [(id: String, context: String)] = []

    private(set) var cellularAllowed: [String: Bool] = [:]

    func start(id: String, url: URL, context: String, allowsCellular: Bool) {
        started.append((id, url, context))
        cellularAllowed[id] = allowsCellular
    }

    func cancel(id: String) {
        cancelled.append(id)
    }

    func activeDownloads() async -> [(id: String, context: String)] {
        active
    }

    func finish(_ id: String, file: URL, context: String? = nil) {
        guard let resolvedContext = context ?? started.last(where: { $0.id == id })?.context else { return }
        delegate?.downloadDidFinish(id: id, context: resolvedContext, file: file)
    }

    func fail(_ id: String, error: any Error, context: String? = nil) {
        guard let resolvedContext = context ?? started.last(where: { $0.id == id })?.context else { return }
        delegate?.downloadDidFail(id: id, context: resolvedContext, error: error)
    }
}

/// A throwaway library plus a `LibraryService` wired to a `FakeDownloader`.
@MainActor
struct LibraryHarness {
    let root: URL
    let library: DictionaryLibrary
    let downloader = FakeDownloader()
    let service: LibraryService
    let dropFolder: URL

    init(undoWindow: Duration = .seconds(8)) {
        root = FileManager.default.temporaryDirectory.appending(path: "WordsTests-\(UUID().uuidString)")
        library = DictionaryLibrary(root: root.appending(path: "Dictionaries"))
        dropFolder = root.appending(path: "Documents", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dropFolder, withIntermediateDirectories: true)
        service = LibraryService(
            library: library,
            downloader: downloader,
            inbox: root.appending(path: "Inbox"),
            dropFolder: dropFolder,
            undoWindow: undoWindow
        )
    }

    /// A StarDict dictionary folder on disk.
    func makeFixture(named name: String = "Fixture") throws -> URL {
        let folder = root.appending(path: "fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try StarDictFixture.write(to: folder, name: name)
        return folder
    }

    /// An installable POSIX tar archive containing a StarDict fixture dictionary.
    func makeFixtureTar(named name: String = "Fixture") throws -> URL {
        let folder = try makeFixture(named: name)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var archive = Data()
        for file in files {
            let contents = try Data(contentsOf: file)
            var header = Data(count: 512)
            let pathBytes = Data("dict/\(file.lastPathComponent)".utf8)
            header.replaceSubrange(0 ..< pathBytes.count, with: pathBytes)
            header.replaceSubrange(100 ..< 107, with: Data("000644 ".utf8))
            let sizeOctal = String(format: "%011o ", contents.count)
            header.replaceSubrange(124 ..< 136, with: Data(sizeOctal.utf8))
            header.replaceSubrange(136 ..< 148, with: Data("00000000000 ".utf8))
            header.replaceSubrange(148 ..< 156, with: Data(repeating: 0x20, count: 8))
            header[156] = UInt8(ascii: "0")
            header.replaceSubrange(257 ..< 263, with: Data("ustar\0".utf8))
            header.replaceSubrange(263 ..< 265, with: Data("00".utf8))
            let checksum = header.reduce(0) { $0 + Int($1) }
            let checksumString = String(format: "%06o\0 ", checksum)
            header.replaceSubrange(148 ..< 156, with: Data(checksumString.utf8))
            archive.append(header)
            archive.append(contents)
            let remainder = contents.count % 512
            if remainder != 0 {
                archive.append(Data(count: 512 - remainder))
            }
        }
        archive.append(Data(count: 1024))
        let tarURL = root.appending(path: "fixture-\(UUID().uuidString).tar")
        try archive.write(to: tarURL)
        return tarURL
    }

    func cleanUp() async {
        await service.removalCleanup?.value
        let ids = Set(library.dictionaries().map(\.id)).union(service.dictionaries.map(\.id))
        if !ids.isEmpty {
            await service.engine.close(ids)
        }
        try? FileManager.default.removeItem(at: root)
    }
}

/// Runs `body` with a fresh harness and removes its files afterwards, even when `body` throws.
@MainActor
func withHarness(
    undoWindow: Duration = .seconds(8),
    _ body: (LibraryHarness) async throws -> Void
) async throws {
    let harness = LibraryHarness(undoWindow: undoWindow)
    do {
        try await body(harness)
    } catch {
        await harness.cleanUp()
        throw error
    }
    await harness.cleanUp()
}

/// Polls until `condition` holds; installs finish on background tasks.
@MainActor
func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        do {
            try await Task.sleep(for: .milliseconds(20))
        } catch {
            return false
        }
    }
    return true
}

extension CatalogEntry {
    static func fixture(
        id: String = "wikt-en",
        name: String = "English Wiktionary",
        collection: String = "Wiktionary",
        from: String? = "en",
        to: String? = "en",
        size: Int64? = 1_000,
        entries: Int? = 100,
        sha512: String? = nil
    ) -> CatalogEntry {
        CatalogEntry(
            id: id,
            name: name,
            collection: collection,
            from: from,
            to: to,
            url: URL(string: "https://example.org/\(id).tar.gz")!,
            size: size,
            entries: entries,
            sha512: sha512
        )
    }
}
