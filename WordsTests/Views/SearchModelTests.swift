import DictKit
import Foundation
@testable import Words
import Testing

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct SearchModelTests {
    /// A harness with the fixture dictionary installed and searchable.
    private func withFixture(_ body: (LibraryHarness) async throws -> Void) async throws {
        try await withHarness { harness in
            await harness.service.start()
            await harness.service.importFiles([try harness.makeFixture()])
            try #require(await waitUntil { harness.service.dictionaries.count == 1 })
            await harness.service.waitForEngineSync()
            try await body(harness)
        }
    }

    @Test func suggestsPrefixMatchesAndBaseForms() async throws {
        try await withFixture { harness in
            let model = SearchModel()

            await model.update(for: " ap ", engine: harness.service.engine)
            #expect(model.query == "ap")
            #expect(model.suggestions.map(\.word) == ["apple", "apricot"])
            #expect(model.baseForm == nil)

            await model.update(for: "running", engine: harness.service.engine)
            #expect(model.suggestions.isEmpty)
            #expect(model.baseForm == "run")

            await model.update(for: "", engine: harness.service.engine)
            #expect(model.query.isEmpty)
            #expect(model.suggestions.isEmpty)
        }
    }

    /// Search re-runs the same query when the dictionaries change, so results never outlive the
    /// dictionary they came from.
    @Test func sameQueryReflectsDictionaryChanges() async throws {
        try await withFixture { harness in
            let model = SearchModel()
            await model.update(for: "pe", engine: harness.service.engine)
            #expect(model.suggestions.map(\.word) == ["pear"])

            let dictionary = try #require(harness.service.dictionaries.first)
            harness.service.setEnabled(false, for: dictionary.id)
            await harness.service.waitForEngineSync()
            await model.update(for: "pe", engine: harness.service.engine)
            #expect(model.suggestions.isEmpty)
        }
    }
}

struct AppLinksTests {
    @Test func wiktionaryUsesTheDictionaryLanguageEdition() {
        #expect(AppLinks.wiktionary("ice cream", language: "en")?.absoluteString == "https://en.wiktionary.org/wiki/ice_cream")
        #expect(AppLinks.wiktionary("café", language: "fr-CA")?.absoluteString == "https://fr.wiktionary.org/wiki/caf%C3%A9")
    }

    @Test func wiktionaryFallsBackToTheDeviceLanguage() {
        let edition = Locale.current.language.languageCode?.identifier ?? "en"
        #expect(AppLinks.wiktionary("run", language: nil)?.host() == "\(edition).wiktionary.org")
    }
}
