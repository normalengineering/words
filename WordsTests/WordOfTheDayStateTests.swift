import DictKit
import Foundation
@testable import Words
import Testing

struct WordOfTheDayStateTests {
    @Test func shuffleLastsUntilTheNextDay() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "wotd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Source")
        try StarDictFixture.write(to: source, name: "Test Dictionary")
        let library = DictionaryLibrary(root: root.appending(path: "Dictionaries"))
        let request = DictionaryInstaller.Request(sources: [source], languages: DictionaryLanguages(from: "en", to: "en"))
        _ = try library.commit(try await DictionaryInstaller(library: library).stage(request))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let suite = "WordOfTheDayStateTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let today = Date.now
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: today))
        #expect(WordOfTheDayState.variant(on: today, in: defaults) == 0)

        let first = try #require(await engine.wordOfTheDay(on: today))
        await WordOfTheDayState.shuffle(using: engine, from: first.word, on: today, in: defaults)

        let variant = WordOfTheDayState.variant(on: today, in: defaults)
        #expect(variant > 0)
        #expect(await engine.wordOfTheDay(on: today, variant: variant)?.word != first.word)
        #expect(WordOfTheDayState.variant(on: tomorrow, in: defaults) == 0)
    }
}
