@testable import DictKit
import Foundation
import Testing

struct HeadwordIndexTests {
    private func buildIndex(in directory: TemporaryDirectory) throws -> (HeadwordIndex, HeadwordIndex.BuildResult) {
        var writer = StarDictWriter(text: [
            ("apple", "A round fruit."),
            ("Café", "A coffee house."),
            ("cafeteria", "A self-service restaurant."),
        ])
        writer.synonyms = [("pomme", 0)]
        try writer.write(to: directory.url)
        let url = directory.appending(HeadwordIndex.fileName)
        let result = try HeadwordIndex.build(at: url, from: StarDictSource(folder: directory.url))
        return (try HeadwordIndex(url: url), result)
    }

    @Test func findsHeadwordsByPrefixAndExactKey() throws {
        let directory = try TemporaryDirectory()
        let (index, result) = try buildIndex(in: directory)
        #expect(result.entryCount == 3)
        #expect(result.synonymCount == 1)
        #expect(try index.entryCount() == 3)

        #expect(try index.prefix("caf", limit: 10).map(\.word) == ["Café", "cafeteria"])
        #expect(try index.prefix("caf", limit: 1).map(\.word) == ["Café"])
        #expect(try index.prefix("", limit: 10).map(\.word) == ["apple", "Café", "cafeteria", "pomme"])
        #expect(try index.prefix("caf", limit: 0).isEmpty)
        #expect(try index.prefix("caf", limit: -1).isEmpty)

        let match = try #require(try index.exact("cafe").first)
        #expect(match.headword == "Café")
        #expect(!match.isSynonym)

        #expect(try index.entry(at: 0)?.word == "apple")
        #expect(try index.entry(at: 3) == nil)
    }

    @Test func synonymsPointAtTheirEntry() throws {
        let directory = try TemporaryDirectory()
        let (index, _) = try buildIndex(in: directory)
        let match = try #require(try index.exact("pomme").first)
        #expect(match.term == "pomme")
        #expect(match.headword == "apple")
        #expect(match.isSynonym)
    }

    @Test func closedIndexThrows() throws {
        let directory = try TemporaryDirectory()
        let (index, _) = try buildIndex(in: directory)
        _ = try index.entryCount() // Cached from here on.
        index.close()
        #expect(throws: DictKitError.self) { try index.prefix("a", limit: 1) }
        #expect(throws: DictKitError.self) { try index.entryCount() }
    }

    @Test func buildRejectsOffsetsSQLiteCannotStore() throws {
        let directory = try TemporaryDirectory()
        let source = FakeSource(entries: [("word", EntryLocation(offset: 1 << 63, size: 1))])
        #expect(throws: DictKitError.malformed("entry offset")) {
            try HeadwordIndex.build(at: directory.appending(HeadwordIndex.fileName), from: source)
        }
    }

    @Test func rejectsAnIndexFromAnotherSchemaVersion() throws {
        let directory = try TemporaryDirectory()
        let (index, _) = try buildIndex(in: directory)
        index.close()
        let url = directory.appending(HeadwordIndex.fileName)
        try SQLiteDatabase(url: url, readOnly: false).execute("PRAGMA user_version = 99")
        #expect(throws: DictKitError.self) { try HeadwordIndex(url: url) }
    }

    @Test func cancellingDuringSynonymsStopsPromptlyAndRemovesPartialIndex() throws {
        let directory = try TemporaryDirectory()
        let url = directory.appending(HeadwordIndex.fileName)
        let source = FakeSource(synonymCount: 10000)
        #expect(throws: DictKitError.cancelled) {
            try HeadwordIndex.build(
                at: url,
                from: source,
                isCancelled: { source.synonymsRead > 0 }
            )
        }
        #expect(source.synonymsRead == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func opensIndexInsideDirectoryWithSpecialURICharacters() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.appending("dir #1 ?special")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: HeadwordIndex.fileName)
        let result = try HeadwordIndex.build(at: url, from: FakeSource(entries: [("apple", EntryLocation(offset: 0, size: 5))]))
        #expect(result.entryCount == 1)
        let index = try HeadwordIndex(url: url)
        #expect(try index.exact("apple").count == 1)
    }
}

/// Given entries plus `synonymCount` synonyms of the first one, counting how many synonyms the
/// build read.
private final class FakeSource: DictionarySource {
    let metadata = DictionaryMetadata(name: "Fake")
    private let entries: [(String, EntryLocation)]
    private let synonymCount: Int
    private(set) var synonymsRead = 0

    init(entries: [(String, EntryLocation)] = [("word", EntryLocation(offset: 0, size: 1))], synonymCount: Int = 0) {
        self.entries = entries
        self.synonymCount = synonymCount
    }

    func enumerateEntries(_ body: (String, EntryLocation) throws -> Void) throws {
        for (word, location) in entries {
            try body(word, location)
        }
    }

    func enumerateSynonyms(_ body: (String, Int) throws -> Void) throws {
        for index in 0 ..< synonymCount {
            synonymsRead += 1
            try body("form\(index)", 0)
        }
    }

    func definition(at _: EntryLocation) throws -> Definition {
        Definition(parts: [])
    }
}
