@testable import DictKit
import Foundation
import Testing

struct KeyNormalizerTests {
    @Test(arguments: [
        ("Café", "cafe"),
        ("  ice   cream ", "ice cream"),
        ("ＡＢＣ", "abc"),
        ("Straße", "strasse"),
        ("Ñandú", "nandu"),
        ("كَتَبَ", "كتب"),
        ("שָׁלוֹם", "שלום"),
        ("हिंदी", "हिंदी"),
        ("", ""),
    ])
    func folds(input: String, expected: String) {
        #expect(KeyNormalizer.key(for: input) == expected)
    }

    @Test(arguments: ["한국어", "がっこう", "パン", "أب", "ஔ"])
    func composedAndDecomposedTextShareAKey(word: String) {
        // Compare bytes, as SQLite does: Swift's == already treats the two forms as equal.
        let composed = KeyNormalizer.key(for: word.precomposedStringWithCanonicalMapping)
        let decomposed = KeyNormalizer.key(for: word.decomposedStringWithCanonicalMapping)
        #expect(Array(composed.utf8) == Array(decomposed.utf8))
    }

    @Test func computesExclusivePrefixUpperBounds() {
        #expect(KeyNormalizer.upperBound(forPrefix: "caf") == "cag")
        #expect(KeyNormalizer.upperBound(forPrefix: "a\u{D7FF}") == "a\u{E000}")
        #expect(KeyNormalizer.upperBound(forPrefix: "a\u{10FFFF}") == "b")
        #expect(KeyNormalizer.upperBound(forPrefix: "\u{10FFFF}") == nil)
        #expect(KeyNormalizer.upperBound(forPrefix: "") == nil)
    }
}
