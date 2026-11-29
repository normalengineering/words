@testable import DictKit
import Foundation

/// A throwaway library plus helpers that build StarDict archives and install them.
struct LibraryFixture {
    typealias Contents = (name: String, entries: [(String, String)], synonyms: [(String, Int)])

    let directory: TemporaryDirectory
    let library: DictionaryLibrary

    init() throws {
        directory = try TemporaryDirectory()
        library = DictionaryLibrary(root: directory.appending("Library"))
    }

    func makeArchive(_ dictionaries: [Contents]) throws -> URL {
        var members: [(path: String, data: Data)] = []
        for (index, dictionary) in dictionaries.enumerated() {
            let folder = directory.appending("build-\(UUID().uuidString)")
            var writer = StarDictWriter(name: dictionary.name, text: dictionary.entries)
            writer.synonyms = dictionary.synonyms
            writer.dictzipChunkLength = 128
            try writer.write(to: folder, baseName: "dict\(index)")
            let tar = try StarDictWriter.tarFolder(folder, prefix: "pack/dict\(index)")
            members += try TarMembers.parse(tar)
        }
        let archive = directory.appending("pack-\(UUID().uuidString).tar.gz")
        try StarDictWriter.gzip(StarDictWriter.tar(members)).write(to: archive)
        return archive
    }

    func install(_ archive: URL, id: String? = nil) async throws -> [InstalledDictionary] {
        let installer = DictionaryInstaller(library: library)
        let staged = try await installer.stage(DictionaryInstaller.Request(
            sources: [archive],
            preferredID: id.map { DictionaryID($0) },
            languages: DictionaryLanguages(from: "en", to: "en")
        ))
        return try library.commit(staged)
    }

    static let english: Contents = (
        "English",
        [
            ("run", "To move quickly on foot."),
            ("Run", "A surname."),
            ("runaway", "Someone who has run away."),
            ("run-down", "In poor condition."),
            ("rune", "A letter of an ancient alphabet."),
            ("café", "A small restaurant."),
            ("go", "To move from one place to another."),
            ("colour", "The property of reflecting light."),
        ],
        [("color", 7)]
    )

    static let thesaurus: Contents = ("Thesaurus", [("run", "sprint, dash"), ("rune", "glyph")], [])
}

/// Splits a tar built by `StarDictWriter.tar` back into members, to nest folders into one archive.
enum TarMembers {
    static func parse(_ tar: Data) throws -> [(path: String, data: Data)] {
        var members: [(path: String, data: Data)] = []
        var offset = 0
        let bytes = [UInt8](tar)
        while offset + 512 <= bytes.count, !bytes[offset ..< offset + 512].allSatisfy({ $0 == 0 }) {
            let name = String(decoding: bytes[offset ..< offset + 100].prefix { $0 != 0 }, as: UTF8.self)
            let sizeText = String(decoding: bytes[offset + 124 ..< offset + 135], as: UTF8.self)
            let size = Int(sizeText, radix: 8) ?? 0
            let start = offset + 512
            members.append((path: name, data: Data(bytes[start ..< start + size])))
            offset = start + (size + 511) / 512 * 512
        }
        return members
    }
}
