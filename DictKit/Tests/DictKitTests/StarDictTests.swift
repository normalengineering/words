@testable import DictKit
import Foundation
import Testing

struct StarDictInfoTests {
    @Test func parsesStandardFields() throws {
        let info = try StarDictInfo.parse("""
        StarDict's dict ifo file
        version=3.0.0
        bookname=Wiktionary English
        wordcount=42
        synwordcount=7
        idxoffsetbits=64
        sametypesequence=h
        author=Someone
        description=Line one<br>Line <b>two</b>
        """)
        #expect(info.bookName == "Wiktionary English")
        #expect(info.wordCount == 42)
        #expect(info.synonymCount == 7)
        #expect(info.indexOffsetBits == 64)
        #expect(info.sameTypeSequence == "h")
        #expect(info.description == "Line one\nLine two")
    }

    @Test func toleratesBOMAndWindowsAndCRLineEndings() throws {
        let info = try StarDictInfo.parse("\u{FEFF}StarDict's dict ifo file\r\nbookname=Test\r\nwordcount=1\r\n")
        #expect(info.bookName == "Test")
        #expect(info.indexOffsetBits == 32)

        let crInfo = try StarDictInfo.parse("StarDict's dict ifo file\rbookname=CR Test\rwordcount=2\r")
        #expect(crInfo.bookName == "CR Test")
        #expect(crInfo.wordCount == 2)
    }

    @Test func rejectsFilesWithoutMagicOrName() {
        #expect(throws: DictKitError.self) { try StarDictInfo.parse("bookname=Test") }
        #expect(throws: DictKitError.self) { try StarDictInfo.parse("StarDict's dict ifo file\nwordcount=1") }
        #expect(throws: DictKitError.self) {
            try StarDictInfo.parse("StarDict's dict ifo file\nbookname=Test\nidxoffsetbits=48")
        }
        #expect(throws: DictKitError.self) {
            try StarDictInfo.parse("StarDict's dict ifo file\nbookname=Test\nidxoffsetbits=abc")
        }
    }
}

struct StarDictSourceTests {
    private let words = [("apple", "A round fruit."), ("banana", "A long yellow fruit."), ("cherry", "A small red fruit.")]

    @Test(arguments: [32, 64])
    func readsEntriesAndDefinitions(offsetBits: Int) throws {
        let directory = try TemporaryDirectory()
        var writer = StarDictWriter(text: words)
        writer.offsetBits = offsetBits
        try writer.write(to: directory.url)

        let source = try StarDictSource(folder: directory.url)
        var read: [(String, EntryLocation)] = []
        try source.enumerateEntries { read.append(($0, $1)) }

        #expect(read.map(\.0) == ["apple", "banana", "cherry"])
        #expect(try source.definition(at: read[1].1) == Definition(parts: [.plainText("A long yellow fruit.")]))
        #expect(source.metadata.entryCount == 3)
    }

    @Test func readsGzippedIndexAndSynonyms() throws {
        let directory = try TemporaryDirectory()
        var writer = StarDictWriter(text: words)
        writer.gzipIndex = true
        writer.synonyms = [("pomme", 0), ("bad-ordinal", 99)]
        try writer.write(to: directory.url)

        let source = try StarDictSource(folder: directory.url)
        var synonyms: [(String, Int)] = []
        try source.enumerateSynonyms { synonyms.append(($0, $1)) }
        #expect(synonyms.map(\.0) == ["pomme", "bad-ordinal"])
        #expect(synonyms[0].1 == 0)
    }

    @Test func readsDictzipAcrossChunkBoundaries() throws {
        let directory = try TemporaryDirectory()
        let long = (0 ..< 40).map { ("word\($0)", String(repeating: "definition \($0) ", count: 9)) }
        var writer = StarDictWriter(text: long)
        writer.dictzipChunkLength = 64
        try writer.write(to: directory.url)

        let source = try StarDictSource(folder: directory.url)
        var locations: [EntryLocation] = []
        try source.enumerateEntries { _, location in locations.append(location) }
        for (index, location) in locations.enumerated() {
            #expect(try source.definition(at: location) == Definition(parts: [.plainText(long[index].1)]))
        }
    }

    @Test func parsesMixedTypesWithoutSameTypeSequence() throws {
        var raw = Data("t".utf8) + Data("ˈæpəl".utf8) + Data([0])
        raw += Data("h".utf8) + Data("<b>apple</b>".utf8) + Data([0])
        raw += Data("P".utf8)
        var size = Data()
        size.appendBigEndian(UInt32(4))
        raw += size + Data([0x89, 0x50, 0x4E, 0x47])

        let definition = try StarDictDefinitionParser.parse(raw, sameTypeSequence: nil)
        #expect(definition.parts == [.phonetic("ˈæpəl"), .html("<b>apple</b>"), .image(Data([0x89, 0x50, 0x4E, 0x47]))])
    }

    @Test func parsesSameTypeSequenceWithSeveralParts() throws {
        let raw = Data("ˈæpəl".utf8) + Data([0]) + Data("a fruit".utf8)
        let definition = try StarDictDefinitionParser.parse(raw, sameTypeSequence: "tm")
        #expect(definition.parts == [.phonetic("ˈæpəl"), .plainText("a fruit")])
    }

    @Test func localeFieldAcceptsUTF8AndRejectsInvalidBytes() throws {
        let utf8 = Data("café".utf8)
        #expect(try StarDictDefinitionParser.parse(utf8, sameTypeSequence: "l").parts == [.plainText("café")])

        let cp1252 = Data([0x63, 0x61, 0x66, 0xE9]) // "café" in Windows-1252
        #expect(throws: DictKitError.malformed("unsupported non-UTF-8 locale text")) {
            _ = try StarDictDefinitionParser.parse(cp1252, sameTypeSequence: "l")
        }
        #expect(throws: DictKitError.malformed("unsupported non-UTF-8 locale text")) {
            _ = try StarDictDefinitionParser.parse(Data("l".utf8) + cp1252 + Data([0]), sameTypeSequence: nil)
        }
    }

    @Test func corruptIndexThrowsInsteadOfCrashing() throws {
        let directory = try TemporaryDirectory()
        try StarDictWriter(text: words).write(to: directory.url)
        let indexURL = directory.appending("test.idx")
        let index = try Data(contentsOf: indexURL)

        for length in stride(from: 1, to: index.count, by: 3) {
            try index.prefix(length).write(to: indexURL)
            let source = try StarDictSource(folder: directory.url)
            var locations: [EntryLocation] = []
            do {
                try source.enumerateEntries { _, location in locations.append(location) }
            } catch is DictKitError {
                // Expected for most truncations.
            }
            for location in locations {
                _ = try? source.definition(at: location)
            }
        }
    }

    @Test(arguments: [16, 1])
    func outOfRangeLocationsThrow(chunkLength: Int) throws {
        let directory = try TemporaryDirectory()
        var writer = StarDictWriter(text: words)
        writer.dictzipChunkLength = chunkLength
        try writer.write(to: directory.url)
        let source = try StarDictSource(folder: directory.url)
        #expect(throws: DictKitError.self) { try source.definition(at: EntryLocation(offset: 10_000, size: 5)) }
        #expect(throws: DictKitError.self) { try source.definition(at: EntryLocation(offset: UInt64.max - 2, size: 5)) }
        // With one-byte chunks the chunk index itself is beyond Int.
        #expect(throws: DictKitError.self) { try source.definition(at: EntryLocation(offset: UInt64(Int64.max), size: 5)) }
    }

    @Test func oversizedDefinitionsAndInfoFilesThrow() throws {
        let directory = try TemporaryDirectory()
        try StarDictWriter(text: words).write(to: directory.url)
        let source = try StarDictSource(folder: directory.url)
        #expect(throws: DictKitError.malformed("definition is too large")) {
            try source.definition(at: EntryLocation(offset: 0, size: StarDictSource.maxDefinitionBytes + 1))
        }

        let ifo = directory.appending("test.ifo")
        try (Data(contentsOf: ifo) + Data(repeating: 0x20, count: StarDictSource.maxInfoBytes)).write(to: ifo)
        #expect(throws: DictKitError.malformed(".ifo is too large")) { try StarDictSource(folder: directory.url) }
    }
}

struct StarDictFormatTests {
    private let words = [("apple", "A round fruit."), ("banana", "A long yellow fruit.")]

    @Test func locatesEachDictionaryWithItsResources() throws {
        let directory = try TemporaryDirectory()
        let fileManager = FileManager.default
        try StarDictWriter(text: words).write(to: directory.appending("one"), baseName: "one")
        try fileManager.createDirectory(at: directory.appending("one/res"), withIntermediateDirectories: true)

        // Extensions match whatever their case.
        let written = try StarDictWriter(text: words).write(to: directory.appending("written"), baseName: "two")
        let two = directory.appending("two")
        try fileManager.createDirectory(at: two, withIntermediateDirectories: true)
        for (from, to) in [("two.ifo", "two.ifo"), ("two.idx", "TWO.IDX"), ("two.dict", "two.dict")] {
            try fileManager.moveItem(at: written.appending(path: from), to: two.appending(path: to))
        }

        // No definitions file, so not a dictionary.
        let incomplete = try StarDictWriter(text: words).write(to: directory.appending("three"), baseName: "three")
        try fileManager.removeItem(at: incomplete.appending(path: "three.dict"))

        // Directory named ".ifo" must be ignored, not mistaken for a dictionary file.
        try fileManager.createDirectory(at: directory.appending("decoy/fake.ifo"), withIntermediateDirectories: true)

        let sets = try FormatRegistry.locateAll(in: directory.url)
        #expect(FormatRegistry.format(StarDictFormat.identifier) == StarDictFormat.self)
        #expect(sets.map { $0.files[0].lastPathComponent } == ["one.ifo", "two.ifo"])
        #expect(sets[0].resourceDirectory?.lastPathComponent == "res")
        #expect(sets[1].resourceDirectory == nil)
        #expect(sets[1].files.map(\.lastPathComponent).contains("TWO.IDX"))
    }

    @Test(arguments: ["test.dict.gz", "test.dict.dz"])
    func prepareDecompressesDataWithoutRandomAccess(name: String) throws {
        let directory = try TemporaryDirectory()
        try StarDictWriter(text: words).write(to: directory.url)
        let dict = directory.appending("test.dict")
        try StarDictWriter.gzip(Data(contentsOf: dict)).write(to: directory.appending(name))
        try FileManager.default.removeItem(at: dict)

        try StarDictFormat.prepare(folder: directory.url)
        #expect(FileManager.default.fileExists(atPath: dict.path))
        #expect(!FileManager.default.fileExists(atPath: directory.appending(name).path))

        let source = try StarDictSource(folder: directory.url)
        var locations: [EntryLocation] = []
        try source.enumerateEntries { _, location in locations.append(location) }
        #expect(try source.definition(at: locations[1]) == Definition(parts: [.plainText("A long yellow fruit.")]))
    }

    @Test func prepareKeepsDictzipCompressed() throws {
        let directory = try TemporaryDirectory()
        var writer = StarDictWriter(text: words)
        writer.dictzipChunkLength = 64
        try writer.write(to: directory.url)

        try StarDictFormat.prepare(folder: directory.url)
        #expect(FileManager.default.fileExists(atPath: directory.appending("test.dict.dz").path))
        #expect(!FileManager.default.fileExists(atPath: directory.appending("test.dict").path))
    }
}
