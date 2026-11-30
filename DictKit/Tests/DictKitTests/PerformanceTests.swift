@testable import DictKit
import Foundation
import Testing

/// Opt-in: `DICTKIT_PERF=1 swift test --filter PerformanceTests`. Builds a large synthetic
/// dictionary and reports install and query times against the targets in the plan.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DICTKIT_PERF"] != nil))
struct PerformanceTests {
    @Test func largeDictionaryInstallsAndSearchesQuickly() async throws {
        let directory = try TemporaryDirectory()
        let count = 300_000
        let syllables = ["ka", "lo", "mi", "ne", "ru", "sa", "te", "vo", "zi", "bé", "dü", "fo"]
        var entries: [(String, String)] = []
        entries.reserveCapacity(count)
        for index in 0 ..< count {
            var word = ""
            var value = index
            repeat {
                word += syllables[value % syllables.count]
                value /= syllables.count
            } while value > 0
            entries.append((word, "Definition number \(index) for \(word)."))
        }

        var writer = StarDictWriter(name: "Large", text: entries)
        writer.dictzipChunkLength = 58315
        let source = directory.appending("source")
        try writer.write(to: source)

        let library = DictionaryLibrary(root: directory.appending("Library"))
        let installStart = ContinuousClock.now
        let staged = try await DictionaryInstaller(library: library).stage(.init(sources: [source]))
        try library.commit(staged)
        let installTime = ContinuousClock.now - installStart

        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())
        let queries = ["k", "ka", "kalo", "mine", "bé", "du", "zz", "samiru"]
        let searchStart = ContinuousClock.now
        for query in queries {
            _ = await engine.suggestions(for: query)
        }
        let perQuery = (ContinuousClock.now - searchStart) / queries.count

        let lookupStart = ContinuousClock.now
        let response = await engine.lookup(entries[123_456].0)
        let lookupTime = ContinuousClock.now - lookupStart

        print("Install \(count) entries: \(installTime); suggestions: \(perQuery)/query; lookup: \(lookupTime)")
        #expect(!response.isEmpty)
        #expect(perQuery < .milliseconds(16))
        #expect(lookupTime < .milliseconds(100))
    }
}
