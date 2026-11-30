import Foundation

public struct Suggestion: Hashable, Sendable, Identifiable {
    public var word: String
    /// Dictionaries containing this headword, in priority order.
    public var dictionaryIDs: [DictionaryID]

    public var id: String { word }

    public init(word: String, dictionaryIDs: [DictionaryID]) {
        self.word = word
        self.dictionaryIDs = dictionaryIDs
    }
}

public struct LookupEntry: Hashable, Sendable {
    public var headword: String
    /// The headword or synonym that matched the query.
    public var matchedTerm: String
    public var isSynonym: Bool
    public var definition: Definition

    public init(headword: String, matchedTerm: String, isSynonym: Bool, definition: Definition) {
        self.headword = headword
        self.matchedTerm = matchedTerm
        self.isSynonym = isSynonym
        self.definition = definition
    }
}

public struct LookupResult: Hashable, Sendable, Identifiable {
    public var dictionaryID: DictionaryID
    public var dictionaryName: String
    public var languages: DictionaryLanguages
    public var entries: [LookupEntry]

    public var id: DictionaryID { dictionaryID }

    public init(
        dictionaryID: DictionaryID,
        dictionaryName: String,
        languages: DictionaryLanguages,
        entries: [LookupEntry]
    ) {
        self.dictionaryID = dictionaryID
        self.dictionaryName = dictionaryName
        self.languages = languages
        self.entries = entries
    }
}

public struct LookupResponse: Hashable, Sendable {
    /// What the user asked for, cleaned of surrounding punctuation.
    public var query: String
    /// The word the results are for. Differs from `query` when only the base form was found
    /// (e.g. "running" → "run").
    public var word: String
    public var results: [LookupResult]

    public var isEmpty: Bool { results.isEmpty }
    public var resolvedFromInflection: Bool { word != query }

    public init(query: String, word: String, results: [LookupResult]) {
        self.query = query
        self.word = word
        self.results = results
    }
}

public struct WordOfTheDay: Hashable, Sendable {
    public var word: String
    public var dictionaryID: DictionaryID
    public var dictionaryName: String
    public var languages: DictionaryLanguages
    public var definition: Definition

    public init(
        word: String,
        dictionaryID: DictionaryID,
        dictionaryName: String,
        languages: DictionaryLanguages,
        definition: Definition
    ) {
        self.word = word
        self.dictionaryID = dictionaryID
        self.dictionaryName = dictionaryName
        self.languages = languages
        self.definition = definition
    }

    /// The definition as a few lines of plain text, without a repeated headword or pronunciation.
    public var summary: String {
        DefinitionRenderer.summary(for: definition, word: word)
    }

    /// The pronunciation the definition starts with, such as `/ˈæp.əl/`.
    public var pronunciation: String? {
        DefinitionRenderer.pronunciation(in: definition)
    }
}
