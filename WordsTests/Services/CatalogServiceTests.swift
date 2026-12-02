import DictKit
import Foundation
@testable import Words
import Testing

@MainActor
struct CatalogServiceTests {
    private func service(_ entries: [CatalogEntry]) -> CatalogService {
        CatalogService(bundled: Catalog(dictionaries: entries), cacheURL: nil, remoteURL: nil)
    }

    /// `loadBundled()` falls back to an empty catalog, and decoding drops entries the app can't
    /// install, so a broken or drifting `catalog.json` would otherwise go unnoticed.
    @Test func bundledCatalogDecodesEveryEntry() throws {
        let url = try #require(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let rawCount = try #require(raw["dictionaries"] as? [Any]).count

        let catalog = CatalogService(bundled: CatalogService.loadBundled(), cacheURL: nil, remoteURL: nil)
        #expect(rawCount > 0)
        #expect(catalog.entries.count == rawCount)
        #expect(catalog.starter(for: ["en"]) != nil)
    }

    @Test func everyBundledLanguageHasAName() {
        let catalog = CatalogService(bundled: CatalogService.loadBundled(), cacheURL: nil, remoteURL: nil)
        let unnamed = catalog.languageGroups.filter { $0.name == $0.code }.map(\.code)
        #expect(unnamed.isEmpty)
        #expect(DictionaryLanguages.name(for: "acw") == "Hijazi Arabic")
    }

    @Test func suggestionsMatchReaderLanguagesWithWiktionaryFirst() {
        let catalog = service([
            .fixture(id: "freedict-en-fr", name: "English–French", collection: "FreeDict", from: "en", to: "fr"),
            .fixture(id: "wikt-de", name: "German", from: "de", to: "de"),
            .fixture(id: "gcide", name: "GCIDE", collection: "Other", entries: 108_000),
            .fixture(id: "wikt-en-small", name: "English Small", entries: 1_000),
            .fixture(id: "wikt-en-big", name: "English Big", entries: 800_000),
        ])

        let english = catalog.suggested(for: ["en"]).map(\.id)
        #expect(english.prefix(2) == ["wikt-en-big", "wikt-en-small"])
        #expect(english.contains("gcide"))
        #expect(!english.contains("wikt-de"))
        #expect(!english.contains("freedict-en-fr"), "Needs both languages")
        #expect(catalog.suggested(for: ["en", "fr"]).map(\.id).contains("freedict-en-fr"))
    }

    @Test func starterSkipsLargeDownloads() {
        let largeEntries = (1 ... 8).map { index in
            CatalogEntry.fixture(id: "huge-\(index)", size: 90_000_000, entries: 2_000_000 - index)
        }
        let catalog = service(largeEntries + [
            .fixture(id: "small", size: 20_000_000, entries: 400_000),
        ])
        #expect(catalog.starter(for: ["en"])?.id == "small")
    }

    @Test func starterNeedsAKnownSize() {
        let catalog = service([
            .fixture(id: "unknown", size: nil, entries: 900_000),
            .fixture(id: "known", size: 20_000_000, entries: 400_000),
        ])
        #expect(catalog.suggested(for: ["en"]).map(\.id) == ["unknown", "known"])
        #expect(catalog.starter(for: ["en"])?.id == "known")
    }

    @Test func groupsByHeadwordLanguageAndSearchesLanguageNames() {
        let catalog = service([
            .fixture(id: "a", name: "Deutsch", from: "de", to: "de"),
            .fixture(id: "b", name: "German–English", collection: "FreeDict", from: "de", to: "en"),
            .fixture(id: "c", name: "Proto-Norse", collection: "Other", from: nil, to: "en"),
        ])
        let groups = catalog.languageGroups
        #expect(groups.first { $0.code == "de" }?.entries.map(\.id) == ["a", "b"])
        #expect(groups.contains { $0.code.isEmpty })

        let germanName = DictionaryLanguages.name(for: "de")
        #expect(Set(catalog.search(germanName).map(\.id)) == ["a", "b"])
        #expect(catalog.search("FreeDict").map(\.id) == ["b"])
    }
}
