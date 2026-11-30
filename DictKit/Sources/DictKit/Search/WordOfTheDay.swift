import Foundation

/// Skips entries that make poor daily words: inflections ("plural of …"), abbreviations,
/// proper nouns, phrases, very short or long words, and senses the dictionary itself labels
/// vulgar, offensive, archaic or obsolete.
enum WordOfTheDayFilter {
    private static let formOfPhrases = [
        "plural of", "alternative form", "alternative spelling", "alternative of", "obsolete form",
        "obsolete spelling", "archaic form", "archaic spelling", "misspelling of", "third-person",
        "present participle", "past participle", "simple past", "past tense", "inflection of",
        "form of", "abbreviation of", "initialism of", "acronym of", "comparative of",
        "superlative of", "eye dialect", "nonstandard", "synonym of",
    ]
    private static let excludedLabels = [
        "vulgar", "offensive", "derogatory", "pejorative", "slur", "obscene", "profanity",
        "obsolete", "archaic",
    ]

    static func isGoodWord(_ word: String) -> Bool {
        let hasCase = word.contains { $0.isUppercase || $0.isLowercase }
        guard let first = word.first,
              first.isLetter, !first.isUppercase,
              word.count >= (hasCase ? 4 : 1), word.count <= 14,
              word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" }),
              word.last?.isLetter == true
        else { return false }
        return true
    }

    static func isGoodDefinition(_ definition: Definition) -> Bool {
        let text = DefinitionRenderer.plainText(for: definition)
        guard text.count >= 25 else { return false }
        let lowered = text.lowercased()
        let openingEnd = lowered.index(lowered.startIndex, offsetBy: min(160, lowered.count))
        return !formOfPhrases.contains { containsWholePhrase($0, in: lowered, upTo: openingEnd) }
            && !excludedLabels.contains { containsWholePhrase($0, in: lowered, upTo: lowered.endIndex) }
    }

    static func isGood(word: String, definition: Definition) -> Bool {
        isGoodWord(word) && isGoodDefinition(definition)
    }

    private static func containsWholePhrase(_ phrase: String, in text: String, upTo limit: String.Index) -> Bool {
        var searchStart = text.startIndex
        while searchStart < limit,
              let range = text.range(of: phrase, range: searchStart ..< text.endIndex),
              range.lowerBound < limit {
            let beforeOK = range.lowerBound == text.startIndex
                || !isWordChar(text[text.index(before: range.lowerBound)])
            let afterOK = range.upperBound == text.endIndex
                || !isWordChar(text[range.upperBound])
            if beforeOK && afterOK { return true }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    private static func isWordChar(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

/// A small, fast PRNG with a fixed algorithm, so a seed always gives the same sequence.
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// `hashValue` is randomized per launch; this isn't.
enum StableHash {
    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }
}
