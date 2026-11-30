@testable import DictKit
import Foundation
import Testing

/// End to end: archive → install → library → search engine.
struct LibrarySearchTests {
    private let fixture: LibraryFixture
    private var library: DictionaryLibrary { fixture.library }

    init() throws {
        fixture = try LibraryFixture()
    }

    @Test func suggestionsRankExactMatchesFirstAndMergeDictionaries() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let suggestions = await engine.suggestions(for: "run")
        #expect(suggestions.map(\.word) == ["run", "Run", "run-down", "runaway", "rune"])
        #expect(suggestions[0].dictionaryIDs == installed.map(\.id))

        let accented = await engine.suggestions(for: "CAFE")
        #expect(accented.map(\.word) == ["café"])

        // Exact-key spellings are included before limiting, so limit: 1 returns the exact spelling.
        #expect(await engine.suggestions(for: "run", limit: 1).map(\.word) == ["run"])
        #expect(await engine.suggestions(for: "Run", limit: 1).map(\.word) == ["Run"])
    }

    @Test func lookupReturnsDictionariesInPriorityOrder() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        try library.setOrder([installed[1].id, installed[0].id])
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let response = await engine.lookup("run")
        #expect(response.results.map(\.dictionaryName) == ["Thesaurus", "English"])
        let english = try #require(response.results.last)
        #expect(english.entries.map(\.headword) == ["run", "Run"])
        #expect(DefinitionRenderer.plainText(for: english.entries[0].definition) == "To move quickly on foot.")
    }

    @Test func lookupFollowsSynonymsAndCleansSelectedText() async throws {
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let response = await engine.lookup("“color,”")
        #expect(response.query == "color")
        let entry = try #require(response.results.first?.entries.first)
        #expect(entry.headword == "colour")
        #expect(entry.isSynonym)
    }

    @Test func lookupTriesTheWordAsGivenFirst() async throws {
        let symbols: LibraryFixture.Contents = (
            "Symbols",
            [
                ("e.g.", "For example."), ("C++", "A programming language."), ("C", "Another one."),
                ("-ism", "A doctrine."), ("No.", "Number."), ("no", "Not so."),
            ],
            []
        )
        _ = try await fixture.install(try fixture.makeArchive([symbols]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        for word in ["e.g.", "C++", "-ism"] {
            let response = await engine.lookup(word)
            #expect(response.word == word)
            #expect(response.results.first?.entries.first?.headword == word)
        }
        #expect(await engine.lookup("“C,”").word == "C", "Selected text still loses its punctuation")
        #expect(await engine.lookup("“C++”").word == "C++", "…but keeps symbols that are part of the word")
        #expect(await engine.lookup("no.").results.first?.entries.map(\.headword) == ["No.", "no"], "Both readings")
    }

    @Test func resultsKeepTheirDictionaryWhenTheListChangesMidSearch() async throws {
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        let engine = SearchEngine()
        let forward = library.dictionaries()
        await engine.setDictionaries(forward)
        let definitions = ["English": "To move quickly on foot.", "Thesaurus": "sprint, dash"]

        let expectedIDs = Set(forward.map(\.id))
        for round in 0 ..< 30 {
            async let lookup = engine.lookup("run")
            await engine.setDictionaries(round.isMultiple(of: 2) ? Array(forward.reversed()) : forward)
            let results = await lookup.results
            #expect(results.count == expectedIDs.count)
            #expect(Set(results.map(\.dictionaryID)) == expectedIDs)
            for result in results {
                #expect(DefinitionRenderer.plainText(for: result.entries[0].definition) == definitions[result.dictionaryName])
            }
        }
    }

    @Test func nonPositiveLimitsReturnNoSuggestions() async {
        #expect(await SearchEngine().suggestions(for: "run", limit: -1).isEmpty)
        #expect(await SearchEngine().suggestions(for: "run", limit: 0).isEmpty)
    }

    @Test func lookupFallsBackToBaseForm() async throws {
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let response = await engine.lookup("running")
        #expect(response.word == "run")
        #expect(response.resolvedFromInflection)

        let went = await engine.lookup("went")
        #expect(went.word == "go")

        #expect(await engine.baseForm(of: "running") == "run")
        #expect(await engine.baseForm(of: "   ") == nil)
    }

    @Test func disabledAndRemovedDictionariesAreNotSearched() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english, LibraryFixture.thesaurus]), id: "pack")
        let engine = SearchEngine()

        try library.setEnabled(false, for: installed[0].id)
        await engine.setDictionaries(library.dictionaries())
        #expect(await engine.lookup("run").results.map(\.dictionaryName) == ["Thesaurus"])

        await engine.close([installed[1].id])
        try library.remove(installed[1].id)
        await engine.setDictionaries(library.dictionaries())
        #expect(await engine.lookup("run").results.isEmpty)
        #expect(library.dictionaries().map(\.name) == ["English"])
    }

    @Test func closedDictionariesStopAnsweringAndCanBeDeleted() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())
        #expect(await engine.lookup("run").results.count == 1)

        await engine.close([installed[0].id])
        #expect(await engine.dictionaryCount == 0)
        #expect(await engine.lookup("run").results.isEmpty)
        try library.remove(installed[0].id)
        #expect(!FileManager.default.fileExists(atPath: installed[0].folder.path))
    }

    @Test func setDictionariesDeduplicatesIDsAndReopensMovedFolders() async throws {
        let installed = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]))
        let dict = try #require(installed.first)
        let engine = SearchEngine()

        // Duplicate dictionary IDs in the input list keep only the first occurrence.
        await engine.setDictionaries([dict, dict])
        #expect(await engine.dictionaryCount == 1)
        #expect(await engine.lookup("run").results.count == 1)

        // Relocating the dictionary folder with an identical manifest reopens a fresh handle.
        let movedFolder = fixture.directory.appending("relocated-\(dict.id.rawValue)")
        try FileManager.default.copyItem(at: dict.folder, to: movedFolder)
        let relocated = InstalledDictionary(manifest: dict.manifest, isEnabled: true, folder: movedFolder)
        await engine.setDictionaries([relocated])
        #expect(await engine.dictionaryCount == 1)
        try FileManager.default.removeItem(at: dict.folder)
        #expect(await engine.lookup("run").results.count == 1)
    }

    @Test func sameLocationPrefersExactMatchOverSynonym() async throws {
        // Entry 0 has headword "run" and synonym "RUN" (same normalized key "run", same location).
        let contents: LibraryFixture.Contents = (
            "SameLocation",
            [("run", "Primary headword definition.")],
            [("RUN", 0)]
        )
        let installed = try await fixture.install(try fixture.makeArchive([contents]))
        let handle = try DictionaryHandle(dictionary: try #require(installed.first))
        defer { Task { await handle.close() } }

        // Even when querying "RUN", exact-spelling synonym scores 3 while case-insensitive headword scores 1.
        let entries = await handle.entries(forKey: "run", preferring: "RUN")
        #expect(entries.count == 1)
        #expect(!entries[0].isSynonym)
        #expect(entries[0].headword == "run")

        // Empty keys never match.
        #expect(await !handle.containsKey(""))
        #expect(await handle.entries(forKey: "", preferring: "").isEmpty)
    }

    @Test func lookupDeduplicatesAcrossAsGivenAndUnquotedByEntryLocation() async throws {
        // Entry 0 has headword "no" AND synonym "no."; entry 1 has headword "No.".
        // Looking up "no." searches both "no." and "no", and must return each entry once,
        // keeping the exact headword match ("no") over the synonym ("no.") for entry 0.
        let contents: LibraryFixture.Contents = (
            "Punctuated",
            [("no", "A negative reply."), ("No.", "Abbreviation for number.")],
            [("no.", 0)]
        )
        _ = try await fixture.install(try fixture.makeArchive([contents]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let entries = try #require(await engine.lookup("no.").results.first?.entries)
        #expect(entries.map(\.headword) == ["No.", "no"])
        #expect(entries.allSatisfy { !$0.isSynonym })
        #expect(entries[1].matchedTerm == "no")
    }

    @Test func wordOfTheDayIsStableForADayAndSkipsPoorWords() async throws {
        var entries: [(String, String)] = [("serendipity", "The occurrence of events by chance in a happy way.")]
        for index in 0 ..< 200 {
            entries.append(("cats\(index)", "plural of cat, a small domesticated feline animal"))
            entries.append(("Paris\(index)", "The capital city of France, on the Seine."))
            entries.append(("ox", "A large bovine animal used as a draft animal."))
        }
        _ = try await fixture.install(try fixture.makeArchive([("Words", entries, [])]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let calendar = Calendar(identifier: .gregorian)
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 8)))
        let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 22)))
        let first = try #require(await engine.wordOfTheDay(on: morning, calendar: calendar))
        let second = try #require(await engine.wordOfTheDay(on: evening, calendar: calendar))
        #expect(first == second)
        #expect(first.word == "serendipity")
        #expect(first.summary == "The occurrence of events by chance in a happy way.")
        #expect(first.dictionaryName == "Words")
    }

    @Test func wordOfTheDayFallsThroughWhenTopDictionaryHasNoEligibleWords() async throws {
        let emptyDict: LibraryFixture.Contents = ("Empty", [], [])
        let ineligibleDict: LibraryFixture.Contents = (
            "Ineligible",
            [
                ("ox", "A large bovine animal used as a draft animal."),
                ("swearword", "(vulgar) A coarse or offensive expression not for daily display."),
            ],
            []
        )
        let realDict: LibraryFixture.Contents = (
            "Backup",
            [("serendipity", "The occurrence of events by chance in a happy way.")],
            []
        )
        let installed = try await fixture.install(try fixture.makeArchive([emptyDict, ineligibleDict, realDict]), id: "pack")
        try library.setOrder(installed.map(\.id))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let word = try #require(await engine.wordOfTheDay())
        #expect(word.word == "serendipity")
        #expect(word.dictionaryName == "Backup")

        // When no dictionary has any eligible word, return nil rather than a rejected entry.
        try library.setEnabled(false, for: installed[2].id)
        await engine.setDictionaries(library.dictionaries())
        #expect(await engine.wordOfTheDay() == nil)
    }

    @Test func wordOfTheDayCanShuffleDeterministically() async throws {
        let words: [(String, String)] = [
            ("serendipity", "The occurrence of events by chance in a happy way."),
            ("ephemeral", "Lasting for a very short period of time."),
            ("luminous", "Full of or shedding steady, bright natural light."),
            ("resilient", "Able to withstand or recover quickly from difficult conditions."),
            ("mellifluous", "Sweet or musical and pleasant to hear."),
        ]
        _ = try await fixture.install(try fixture.makeArchive([("Curated", words, [])]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let calendar = Calendar(identifier: .gregorian)
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 29)))
        let initial = try #require(await engine.wordOfTheDay(on: day, calendar: calendar))
        let shuffled = try #require(await engine.nextWordOfTheDay(on: day, calendar: calendar, after: 0, excluding: initial.word))
        #expect(shuffled.variant > 0)
        #expect(shuffled.word.word != initial.word)
        // Re-fetching the returned variant yields the exact same word (for app + widget sync).
        #expect(await engine.wordOfTheDay(on: day, calendar: calendar, variant: shuffled.variant) == shuffled.word)

        // Wrapping at Int.max never traps.
        let wrapped = try #require(await engine.nextWordOfTheDay(on: day, calendar: calendar, after: .max, excluding: initial.word))
        #expect(wrapped.variant >= 1)
    }

    @Test func wordOfTheDayMatchesLabelsAtWordBoundaries() {
        #expect(WordOfTheDayFilter.isGood(
            word: "slurry",
            definition: Definition(parts: [.plainText("A thick mixture of liquid and finely divided solids, called a slurry.")])
        ))
        #expect(WordOfTheDayFilter.isGood(
            word: "mild",
            definition: Definition(parts: [.plainText("Gentle, calm, and completely inoffensive in tone or character.")])
        ))
        #expect(!WordOfTheDayFilter.isGood(
            word: "coarser",
            definition: Definition(parts: [.plainText("(vulgar) A coarse or disrespectful expression used in speech.")])
        ))
        #expect(!WordOfTheDayFilter.isGood(
            word: "cats",
            definition: Definition(parts: [.plainText("plural of cat, a small domesticated feline animal.")])
        ))
    }

    @Test func wordOfTheDayFindsSingleEligibleWordInLargeDictionary() async throws {
        // Choose a fixed seed and place the sole eligible entry strictly beyond both the 64 random
        // probes and the first 4,000 sequential scan steps so any early cap would deterministically miss it.
        let count = 5000
        let seed: UInt64 = 42
        var generator = SplitMix64(seed: seed)
        var probed = Set<Int>()
        for _ in 0 ..< 64 {
            probed.insert(Int(generator.next() % UInt64(count)))
        }
        let start = Int(generator.next() % UInt64(count))
        let target = try #require((4100 ..< count).map { (start + $0) % count }.first { !probed.contains($0) })

        var entries = (0 ..< count).map { index in ("ox\(index)", "A short ineligible entry number \(index).") }
        entries[target] = ("serendipity", "The occurrence of events by chance in a happy way.")
        let installed = try await fixture.install(try fixture.makeArchive([("Sparse", entries, [])]))
        let handle = try DictionaryHandle(dictionary: try #require(installed.first))
        defer { Task { await handle.close() } }

        let found = try #require(await handle.randomWord(seed: seed))
        #expect(found.word == "serendipity")
    }

    @Test func wordOfTheDayChangesDailyAndNeedsADictionary() async throws {
        let engine = SearchEngine()
        #expect(await engine.wordOfTheDay() == nil)

        // "wordbac", "wordbad"…: letters only, so every entry is a good word.
        let letters = Array("abcdefghij")
        let entries = (0 ..< 500).map { number in
            ("word" + String(String(number).map { letters[Int(String($0))!] }), "A perfectly ordinary definition number \(number).")
        }
        _ = try await fixture.install(try fixture.makeArchive([("Many", entries, [])]))
        await engine.setDictionaries(library.dictionaries())

        let calendar = Calendar(identifier: .gregorian)
        var words = Set<String>()
        for day in 1 ... 10 {
            let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day)))
            if let word = await engine.wordOfTheDay(on: date, calendar: calendar)?.word { words.insert(word) }
        }
        #expect(words.count > 1)
    }

    @Test func cancelledLookupAndBaseFormReturnEmpty() async throws {
        _ = try await fixture.install(try fixture.makeArchive([LibraryFixture.english]))
        let engine = SearchEngine()
        await engine.setDictionaries(library.dictionaries())

        let task = Task { () -> (LookupResponse, String?) in
            withUnsafeCurrentTask { $0?.cancel() }
            let response = await engine.lookup("running")
            let base = await engine.baseForm(of: "running")
            return (response, base)
        }
        let (response, base) = await task.value
        #expect(response.isEmpty)
        #expect(base == nil)
    }
}
