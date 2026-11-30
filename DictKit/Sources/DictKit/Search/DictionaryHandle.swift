import Foundation

/// Owns one dictionary's index connection and file handles. Each handle is its own actor so
/// dictionaries are searched in parallel.
actor DictionaryHandle {
    nonisolated let dictionary: InstalledDictionary
    private let index: HeadwordIndex
    private let source: any DictionarySource
    private static let maxEntriesPerLookup = 24

    init(dictionary: InstalledDictionary) throws {
        guard let format = FormatRegistry.format(dictionary.manifest.format) else {
            throw DictKitError.unsupportedArchive(dictionary.manifest.format)
        }
        self.dictionary = dictionary
        let openedIndex = try HeadwordIndex(url: dictionary.folder.appending(path: HeadwordIndex.fileName))
        do {
            source = try format.open(folder: dictionary.folder)
        } catch {
            openedIndex.close()
            throw error
        }
        index = openedIndex
    }

    /// Releases the index connection before the dictionary's files are deleted or replaced.
    func close() {
        index.close()
    }

    func prefix(_ key: String, limit: Int) -> [HeadwordIndex.Hit] {
        guard !key.isEmpty, limit > 0 else { return [] }
        // Include all exact-key spellings so small limits never drop an exact spelling before ranking.
        var seen = Set<String>()
        var hits: [HeadwordIndex.Hit] = []
        if let exact = try? index.exact(key) {
            for match in exact where seen.insert(match.term).inserted {
                hits.append(HeadwordIndex.Hit(word: match.term, key: key))
            }
        }
        if let prefixed = try? index.prefix(key, limit: limit) {
            for hit in prefixed where seen.insert(hit.word).inserted {
                hits.append(hit)
            }
        }
        return hits
    }

    func containsKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        return ((try? index.prefix(key, limit: 1)) ?? []).contains { $0.key == key }
    }

    /// A random entry that passes `WordOfTheDayFilter`, chosen deterministically from `seed`.
    /// Returns `nil` when no eligible candidate exists so callers can try the next dictionary.
    func randomWord(seed: UInt64) -> (word: String, definition: Definition)? {
        guard let count = try? index.entryCount(), count > 0 else { return nil }
        var generator = SplitMix64(seed: seed)

        func candidate(_ ordinal: Int) -> (word: String, definition: Definition)? {
            guard let entry = try? index.entry(at: ordinal),
                  WordOfTheDayFilter.isGoodWord(entry.word),
                  let definition = try? source.definition(at: entry.location),
                  WordOfTheDayFilter.isGoodDefinition(definition)
            else { return nil }
            return (entry.word, definition)
        }

        // Random probes first; then scan the entire dictionary so eligible entries past the first
        // few thousand ordinals are never missed, checking cancellation periodically.
        for _ in 0 ..< 64 {
            if Task.isCancelled { return nil }
            if let found = candidate(Int(generator.next() % UInt64(count))) { return found }
        }
        let start = Int(generator.next() % UInt64(count))
        for step in 0 ..< count {
            if step.isMultiple(of: 64), Task.isCancelled { return nil }
            if let found = candidate((start + step) % count) { return found }
        }
        return nil
    }

    func entries(forKey key: String, preferring word: String) -> [LookupEntry] {
        entries(for: [(word: word, key: key)])
    }

    /// Returns entries matching any of `words`, deduplicated by `EntryLocation` across all
    /// candidate words. When multiple matches point to the same entry (e.g. a synonym for `"no."`
    /// and the headword `"no"`), keeps the stronger match while preserving word priority order.
    func entries(for words: [(word: String, key: String)]) -> [LookupEntry] {
        var bestByLocation: [EntryLocation: (wordIndex: Int, score: Int, match: HeadwordIndex.Match)] = [:]
        for (wordIndex, item) in words.enumerated() where !item.key.isEmpty {
            guard let matches = try? index.exact(item.key) else { continue }
            for match in matches {
                let score = Ranker.matchScore(match, word: item.word)
                if let existing = bestByLocation[match.location] {
                    if (score, match.headword, match.term) < (existing.score, existing.match.headword, existing.match.term) {
                        bestByLocation[match.location] = (wordIndex, score, match)
                    }
                } else {
                    bestByLocation[match.location] = (wordIndex, score, match)
                }
            }
        }
        let ranked = bestByLocation.values
            .sorted { lhs, rhs in
                (lhs.wordIndex, lhs.score, lhs.match.headword, lhs.match.term, lhs.match.location.offset, lhs.match.location.size)
                    < (rhs.wordIndex, rhs.score, rhs.match.headword, rhs.match.term, rhs.match.location.offset, rhs.match.location.size)
            }
            .prefix(Self.maxEntriesPerLookup)

        return ranked.compactMap { candidate in
            guard let definition = try? source.definition(at: candidate.match.location) else { return nil }
            return LookupEntry(
                headword: candidate.match.headword,
                matchedTerm: candidate.match.term,
                isSynonym: candidate.match.isSynonym,
                definition: definition
            )
        }
    }
}

enum Ranker {
    /// Suggestion order: exact spelling, then same letters ignoring case, then same key
    /// (ignoring accents), then everything else alphabetically by key.
    static func tier(word: String, key: String, query: String, queryKey: String) -> Int {
        if word == query { return 0 }
        if word.lowercased() == query.lowercased() { return 1 }
        if key == queryKey { return 2 }
        return 3
    }

    static func matchScore(_ match: HeadwordIndex.Match, word: String) -> Int {
        var score = match.term == word ? 0 : match.term.lowercased() == word.lowercased() ? 1 : 2
        if match.isSynonym { score += 3 }
        return score
    }
}
