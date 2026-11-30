import Foundation
import NaturalLanguage

/// Searches every enabled dictionary in parallel and merges the results in priority order.
public actor SearchEngine {
    private var handles: [DictionaryHandle] = []
    public private(set) var unavailableDictionaries: [DictionaryID] = []

    public init() {}

    public var dictionaryCount: Int { handles.count }

    /// Opens enabled dictionaries in the given order, reusing handles that haven't changed and
    /// closing the rest.
    public func setDictionaries(_ dictionaries: [InstalledDictionary]) async {
        let existing = Dictionary(handles.map { ($0.dictionary.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seenIDs = Set<DictionaryID>()
        var next: [DictionaryHandle] = []
        var unavailable: [DictionaryID] = []
        for dictionary in dictionaries where dictionary.isEnabled && seenIDs.insert(dictionary.id).inserted {
            if let handle = existing[dictionary.id],
               handle.dictionary.manifest == dictionary.manifest,
               handle.dictionary.folder.standardizedFileURL == dictionary.folder.standardizedFileURL {
                next.append(handle)
            } else if let handle = try? DictionaryHandle(dictionary: dictionary) {
                next.append(handle)
            } else {
                unavailable.append(dictionary.id)
            }
        }
        let dropped = handles.filter { handle in !next.contains { $0 === handle } }
        handles = next
        unavailableDictionaries = unavailable
        for handle in dropped {
            await handle.close()
        }
    }

    /// Stops searching these dictionaries and closes their files. Call before deleting or
    /// replacing a dictionary's folder.
    public func close(_ ids: Set<DictionaryID>) async {
        let dropped = handles.filter { ids.contains($0.dictionary.id) }
        handles.removeAll { ids.contains($0.dictionary.id) }
        unavailableDictionaries.removeAll { ids.contains($0) }
        for handle in dropped {
            await handle.close()
        }
    }

    public func suggestions(for query: String, limit: Int = 50) async -> [Suggestion] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryKey = KeyNormalizer.key(for: query)
        guard !queryKey.isEmpty, limit > 0, !Task.isCancelled else { return [] }

        let perDictionary = await collect { handle in await handle.prefix(queryKey, limit: limit) }
        guard !Task.isCancelled else { return [] }

        var merged: [String: (key: String, ids: [DictionaryID])] = [:]
        for (handle, hits) in perDictionary {
            let dictionaryID = handle.dictionary.id
            for hit in hits {
                var entry = merged[hit.word] ?? (hit.key, [])
                if entry.ids.last != dictionaryID {
                    entry.ids.append(dictionaryID)
                }
                merged[hit.word] = entry
            }
        }

        return merged
            .map { word, value in
                (tier: Ranker.tier(word: word, key: value.key, query: query, queryKey: queryKey), key: value.key, word: word, ids: value.ids)
            }
            .sorted { ($0.tier, $0.key, $0.word) < ($1.tier, $1.key, $1.word) }
            .prefix(limit)
            .map { Suggestion(word: $0.word, dictionaryIDs: $0.ids) }
    }

    /// Looks a word up in every enabled dictionary: as given, then without surrounding punctuation
    /// (for selected text), then as its base form (via NaturalLanguage), so "running" or "went"
    /// still finds an entry.
    public func lookup(_ text: String) async -> LookupResponse {
        // As given first: headwords like "e.g.", "C++" or "-ism" are only themselves with their punctuation.
        let given = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = Self.unquoted(text)
        guard !given.isEmpty, !Task.isCancelled else {
            return LookupResponse(query: query, word: query, results: [])
        }
        let exact = await results(for: [given])
        guard !Task.isCancelled else { return LookupResponse(query: query, word: query, results: []) }
        if !exact.isEmpty {
            // Selected "no." may mean the abbreviation "No." or the word "no": show both.
            let both = query == given ? exact : await results(for: [given, query])
            guard !Task.isCancelled else { return LookupResponse(query: query, word: query, results: []) }
            return LookupResponse(query: given, word: given, results: both)
        }
        // Then without quotes and sentence punctuation, keeping symbols ("“C++”" → "C++"), then
        // without any surrounding punctuation or symbols.
        let cleaned = Self.clean(text)
        let languages = handles.compactMap(\.dictionary.manifest.languages.from)
        var tried: Set = [given]
        for candidate in [query, cleaned] + Self.baseForms(of: cleaned, languages: languages) where tried.insert(candidate).inserted {
            guard !Task.isCancelled else { return LookupResponse(query: query, word: query, results: []) }
            let results = await results(for: [candidate])
            if !results.isEmpty {
                return LookupResponse(query: query, word: candidate, results: results)
            }
        }
        return LookupResponse(query: query, word: query, results: [])
    }

    /// A word picked at random from the highest-priority dictionary with eligible entries. It
    /// stays the same all day for a given `variant` (default `0`) and changes at midnight, when
    /// `variant` increments (for shuffling), or when a different dictionary moves to the top.
    public func wordOfTheDay(
        on date: Date = .now,
        calendar: Calendar = .current,
        variant: Int = 0
    ) async -> WordOfTheDay? {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        let dayKey = "\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)"
        let normalizedVariant = max(0, variant)
        let snapshot = handles
        for handle in snapshot {
            guard !Task.isCancelled else { return nil }
            let seedInput = normalizedVariant == 0
                ? "\(dayKey)|\(handle.dictionary.id.rawValue)"
                : "\(dayKey)|\(handle.dictionary.id.rawValue)|\(normalizedVariant)"
            let seed = StableHash.fnv1a(seedInput)
            guard let (word, definition) = await handle.randomWord(seed: seed) else { continue }
            return WordOfTheDay(
                word: word,
                dictionaryID: handle.dictionary.id,
                dictionaryName: handle.dictionary.name,
                languages: handle.dictionary.manifest.languages,
                definition: definition
            )
        }
        return nil
    }

    /// Picks the next deterministic Word of the Day variant after `variant`, advancing until a
    /// word different from `currentWord` is found (up to 16 attempts) so shuffling in the app or a
    /// widget stays strictly reproducible from `(date, returnedVariant)`.
    public func nextWordOfTheDay(
        on date: Date = .now,
        calendar: Calendar = .current,
        after variant: Int,
        excluding currentWord: String? = nil
    ) async -> (word: WordOfTheDay, variant: Int)? {
        let excludedKey = currentWord.map(KeyNormalizer.key(for:)).flatMap { $0.isEmpty ? nil : $0 }
        var candidateVariant = max(0, variant)
        var fallback: (word: WordOfTheDay, variant: Int)?
        for _ in 0 ..< 16 {
            guard !Task.isCancelled else { return nil }
            candidateVariant = candidateVariant == Int.max ? 1 : candidateVariant + 1
            guard let word = await wordOfTheDay(on: date, calendar: calendar, variant: candidateVariant) else {
                return nil
            }
            if excludedKey == nil || KeyNormalizer.key(for: word.word) != excludedKey {
                return (word, candidateVariant)
            }
            fallback = (word, candidateVariant)
        }
        return fallback
    }

    /// The base form of `text` when only that is in the dictionaries ("running" → "run"), for
    /// "Did you mean" when a search has no prefix matches.
    public func baseForm(of text: String) async -> String? {
        let query = Self.clean(text)
        guard !query.isEmpty, !Task.isCancelled else { return nil }
        let languages = handles.compactMap(\.dictionary.manifest.languages.from)
        for candidate in Self.baseForms(of: query, languages: languages) {
            guard !Task.isCancelled else { return nil }
            let key = KeyNormalizer.key(for: candidate)
            guard !key.isEmpty else { continue }
            let found = await collect { handle in await handle.containsKey(key) ? [true] : [] }
            if found.contains(where: { !$0.values.isEmpty }) { return candidate }
        }
        return nil
    }

    /// Each dictionary's entries for these words, the first word's first, deduplicated by entry location.
    private func results(for words: [String]) async -> [LookupResult] {
        let wordKeys = words.compactMap { word -> (word: String, key: String)? in
            let key = KeyNormalizer.key(for: word)
            return key.isEmpty ? nil : (word, key)
        }
        guard !wordKeys.isEmpty, !Task.isCancelled else { return [] }
        let perDictionary = await collect { handle in
            await handle.entries(for: wordKeys)
        }
        return perDictionary.compactMap { handle, entries in
            guard !entries.isEmpty else { return nil }
            let dictionary = handle.dictionary
            return LookupResult(
                dictionaryID: dictionary.id,
                dictionaryName: dictionary.name,
                languages: dictionary.manifest.languages,
                entries: entries
            )
        }
    }

    /// Runs `body` on every handle concurrently, returning each handle with its results in
    /// priority order. The handles are the ones it ran on: `setDictionaries` or `close` can change
    /// `handles` while this waits.
    private func collect<T: Sendable>(
        _ body: @escaping @Sendable (DictionaryHandle) async -> [T]
    ) async -> [(handle: DictionaryHandle, values: [T])] {
        let handles = handles
        guard !handles.isEmpty else { return [] }
        let results = await withTaskGroup(of: (Int, [T]).self) { group in
            for (index, handle) in handles.enumerated() {
                group.addTask { (index, await body(handle)) }
            }
            var results = Array(repeating: [T](), count: handles.count)
            for await (index, value) in group {
                results[index] = value
            }
            return results
        }
        return Array(zip(handles, results)).map { (handle: $0, values: $1) }
    }

    private static let quotesAndSentencePunctuation = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\"'“”‘’«»‹›„‚()[]{}.,;:!?…"))

    /// Strips whitespace, quotes and sentence punctuation from selected text, keeping symbols
    /// that can be part of a word ("“C++,”" → "C++").
    static func unquoted(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: quotesAndSentencePunctuation)
        return trimmed.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    /// Strips whitespace and surrounding punctuation from selected text ("“Hello,”" → "Hello").
    static func clean(_ text: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        let trimmed = text.trimmingCharacters(in: trimSet)
        return trimmed.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    /// Lemmas for `word`, trying each dictionary language as a hint because a single word is too
    /// short for reliable language detection.
    static func baseForms(of word: String, languages: [String]) -> [String] {
        guard !word.contains(" "), word.count > 2 else { return [] }
        var hints: [NLLanguage?] = [nil]
        for code in languages where !code.isEmpty {
            let language = NLLanguage(rawValue: code)
            if !hints.contains(language), hints.count < 4 { hints.append(language) }
        }

        var seen: Set = [word.lowercased()]
        var forms: [String] = []
        for hint in hints {
            let tagger = NLTagger(tagSchemes: [.lemma])
            tagger.string = word
            if let hint { tagger.setLanguage(hint, range: word.startIndex ..< word.endIndex) }
            tagger.enumerateTags(in: word.startIndex ..< word.endIndex, unit: .word, scheme: .lemma) { tag, _ in
                if let lemma = tag?.rawValue, !lemma.isEmpty, seen.insert(lemma.lowercased()).inserted {
                    forms.append(lemma)
                }
                return true
            }
        }
        for candidate in EnglishInflections.candidates(for: word) where seen.insert(candidate.lowercased()).inserted {
            forms.append(candidate)
        }
        return forms
    }
}

/// Suffix rules for English inflections ("running" → "run", "studies" → "study"). NaturalLanguage
/// lemmas don't always resolve a lone word, and candidates are only used when they exist in a
/// dictionary, so over-generating is harmless.
enum EnglishInflections {
    static func candidates(for word: String) -> [String] {
        let word = word.lowercased()
        guard word.count > 3, word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return [] }
        var candidates: [String] = []
        func add(_ candidate: some StringProtocol) {
            let candidate = String(candidate)
            if candidate.count >= 2, candidate != word, !candidates.contains(candidate) { candidates.append(candidate) }
        }
        func addStem(_ stem: Substring) {
            // Two letters is too short to be a stem: "ring" isn't "re", nor "seed" "see".
            guard stem.count >= 3 else { return }
            add(stem)
            add(stem + "e")
            // Doubled final consonant: "running" → "run", "stopped" → "stop".
            if let last = stem.last, stem.dropLast().last == last, !"aeiou".contains(last) { add(stem.dropLast()) }
        }

        for (suffix, replacement) in [("ies", "y"), ("ied", "y"), ("ier", "y"), ("iest", "y"), ("ily", "y"), ("ves", "f")]
            where word.hasSuffix(suffix) {
            add(word.dropLast(suffix.count) + replacement)
        }
        for suffix in ["ing", "ed", "est", "er"] where word.hasSuffix(suffix) {
            addStem(word.dropLast(suffix.count))
        }
        if word.hasSuffix("es") { add(word.dropLast(2)) }
        if word.hasSuffix("s"), !word.hasSuffix("ss") { add(word.dropLast()) }
        if word.hasSuffix("ly") { add(word.dropLast(2)) }
        return candidates
    }
}
