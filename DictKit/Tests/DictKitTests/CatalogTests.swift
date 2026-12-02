@testable import DictKit
import Foundation
import Testing

struct CatalogTests {
    @Test func catalogDropsEntriesThisVersionCannotInstall() throws {
        let tooLongID = String(repeating: "a", count: DictionaryID.maxInstallableLength + 1)
        let maxValidID = String(repeating: "b", count: DictionaryID.maxInstallableLength)
        let json = """
        {"version": 1, "dictionaries": [
          {"id": "wikt-en", "name": "Hostless", "collection": "Wiktionary", "format": "stardict", "url": "https:/dict.tar.gz"},
          {"id": "empty-host", "name": "EmptyHost", "collection": "Wiktionary", "format": "stardict", "url": "https:///dict.tar.gz"},
          {"id": "\(tooLongID)", "name": "TooLong", "collection": "Wiktionary", "format": "stardict", "url": "https://example.org/long.tar.gz"},
          {"id": "wikt-en", "name": "English", "collection": "Wiktionary", "format": "stardict", "url": "https://example.org/en.tar.gz", "from": "en", "to": "en"},
          {"id": "\(maxValidID)", "name": "MaxValid", "collection": "Wiktionary", "format": "stardict", "url": "https://example.org/max.tar.gz"},
          {"id": "wikt-en", "name": "Duplicate", "collection": "Wiktionary", "format": "stardict", "url": "https://example.org/dup.tar.gz"},
          {"id": "insecure", "name": "HTTP", "collection": "Other", "format": "stardict", "url": "http://example.org/in.tar.gz"},
          {"id": "local", "name": "File", "collection": "Other", "format": "stardict", "url": "file:///etc/passwd"},
          {"id": "mdict-x", "name": "X", "collection": "Other", "format": "mdict", "url": "https://example.org/x.mdx"},
          {"id": "../evil", "name": "Evil", "collection": "Other", "format": "stardict", "url": "https://example.org/e.tar.gz"},
          {"id": "pack_1", "name": "Member", "collection": "Other", "format": "stardict", "url": "https://example.org/p.tar.gz"}
        ]}
        """
        let catalog = try Catalog.decode(Data(json.utf8))
        #expect(catalog.dictionaries.map(\.id) == ["wikt-en", maxValidID])
        let entry = try #require(catalog.dictionaries.first)
        #expect(entry.name == "English")
        #expect(entry.isWiktionary)
        #expect(entry.matches(languageCodes: ["en"]))
        #expect(!entry.matches(languageCodes: ["fr"]))
    }

    @Test func matchesNormalizesReaderLanguageCodes() {
        let url = URL(string: "https://example.org/dict.tar.gz")!
        let portuguese = CatalogEntry(id: "pt", name: "Portuguese", collection: "Wiktionary", from: "pt", url: url)
        #expect(portuguese.matches(languageCodes: ["pt"]))
        #expect(portuguese.matches(languageCodes: ["pt-BR"]))
        #expect(portuguese.matches(languageCodes: ["PT_PT"]))
        #expect(!portuguese.matches(languageCodes: ["es-ES"]))

        let bilingual = CatalogEntry(id: "en-pt", name: "English-Portuguese", collection: "FreeDict", from: "en", to: "pt", url: url)
        #expect(bilingual.matches(languageCodes: ["en-US", "pt-BR"]))
        #expect(!bilingual.matches(languageCodes: ["pt-BR"]))

        let norwegian = CatalogEntry(id: "no", name: "Norwegian", collection: "Wiktionary", from: "no", url: url)
        #expect(norwegian.matches(languageCodes: ["nb-NO"]))
    }

    @Test func catalogDropsEntriesItCannotRead() throws {
        let json = """
        {"version": 1, "dictionaries": [
          {"id": "wikt-en", "name": "English", "collection": "Wiktionary", "format": "stardict", "url": "https://example.org/en.tar.gz"},
          {"id": "odd", "name": "Odd", "collection": "Other", "format": "stardict", "url": "https://example.org/o.tar.gz", "size": "12MB"},
          "not an entry",
          {"id": "../evil", "name": "Evil"}
        ]}
        """
        #expect(try Catalog.decode(Data(json.utf8)).dictionaries.map(\.id) == ["wikt-en"])
    }

    @Test func catalogTreatsNegativeCountsAsUnknown() throws {
        let json = """
        {"version": 1, "dictionaries": [
          {"id": "neg", "name": "Negative", "collection": "Other", "format": "stardict", "url": "https://example.org/n.tar.gz", "size": -1, "entries": -9223372036854775808},
          {"id": "ok", "name": "OK", "collection": "Other", "format": "stardict", "url": "https://example.org/k.tar.gz", "size": 10, "entries": 0}
        ]}
        """
        let entries = try Catalog.decode(Data(json.utf8)).dictionaries
        #expect(entries.map(\.id) == ["neg", "ok"])
        #expect(entries[0].size == nil && entries[0].entries == nil)
        #expect(entries[1].size == 10 && entries[1].entries == 0)
    }

    @Test func catalogKeepsLanguageNamesAndToleratesBadOnes() throws {
        let entry = #"{"id": "a", "name": "A", "collection": "Other", "format": "stardict", "url": "https://example.org/a.tar.gz"}"#
        let named = #"{"version": 1, "dictionaries": [\#(entry)], "languageNames": {"acw": "Hijazi Arabic"}}"#
        #expect(try Catalog.decode(Data(named.utf8)).languageNames == ["acw": "Hijazi Arabic"])
        let malformed = #"{"version": 1, "dictionaries": [\#(entry)], "languageNames": ["acw"]}"#
        let catalog = try Catalog.decode(Data(malformed.utf8))
        #expect(catalog.languageNames.isEmpty && catalog.dictionaries.count == 1)
    }

    @Test func catalogsCompareByGenerationDate() {
        let older = Catalog(generated: "2026-11-01T00:00:00Z", dictionaries: [])
        let newer = Catalog(generated: "2026-11-12T08:30:00Z", dictionaries: [])
        #expect(newer.isNewer(than: older))
        #expect(!older.isNewer(than: newer))
        #expect(!older.isNewer(than: older))
        #expect(older.isNewer(than: Catalog(dictionaries: [])), "An undated catalog is the oldest")
    }

    @Test func installRequestLeavesLanguagesNilWhenCatalogOmitsThem() async throws {
        let fixture = try LibraryFixture()
        let url = URL(string: "https://example.org/en-de.tar.gz")!
        let archive = try fixture.makeArchive([(name: "English-German (en-de)", entries: [("cat", "Katze")], synonyms: [])])

        let undatedLanguages = CatalogEntry(
            id: "en-de",
            name: "English-German (en-de)",
            collection: "FreeDict",
            url: url
        )
        let request = undatedLanguages.installRequest(for: archive)
        #expect(request.languages == nil)

        let staged = try await DictionaryInstaller(library: fixture.library).stage(request)
        let installed = try fixture.library.commit(staged)
        #expect(installed.first?.manifest.languages == DictionaryLanguages(from: "en", to: "de"))

        let explicit = CatalogEntry(
            id: "override",
            name: "English-German (en-de)",
            collection: "FreeDict",
            from: "fr",
            url: url
        )
        #expect(explicit.installRequest(for: archive).languages == DictionaryLanguages(from: "fr", to: nil))
    }
}
