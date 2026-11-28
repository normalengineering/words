import Foundation

/// Turns a headword or query into the key the index is sorted by, so "Café", "cafe" and "ＣＡＦＥ"
/// all find each other. The original spelling is kept separately for display and ranking.
public enum KeyNormalizer {
    public static func key(for text: String) -> String {
        // Compose first: folding keeps whatever composition it's given, and decomposed Hangul or
        // kana (common in text from macOS and PDFs) would otherwise never match the composed form.
        let folded = text.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var result = ""
        result.reserveCapacity(folded.utf8.count)
        var pendingSpace = false
        for scalar in folded.unicodeScalars where !isVowelMark(scalar) {
            if scalar.properties.isWhitespace {
                pendingSpace = !result.isEmpty
                continue
            }
            if pendingSpace {
                result.append(" ")
                pendingSpace = false
            }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    /// Arabic harakat and Hebrew points, which `.diacriticInsensitive` keeps. Dictionaries often
    /// print them but people rarely type them. Marks in other scripts, like Hindi or Thai vowel
    /// signs, tell words apart, so they stay.
    private static func isVowelMark(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.properties.generalCategory == .nonspacingMark else { return false }
        switch scalar.value {
        case 0x064B ... 0x065F, 0x0670, 0x0591 ... 0x05C7: return true
        default: return false
        }
    }

    /// Smallest valid UTF-8 string strictly greater than every string starting with `prefix`,
    /// or `nil` when `prefix` is empty or consists only of `U+10FFFF` (SQLite compares UTF-8 bytes,
    /// which preserves Unicode scalar order).
    static func upperBound(forPrefix prefix: String) -> String? {
        var scalars = Array(prefix.unicodeScalars)
        while let last = scalars.popLast() {
            if last.value == 0x10FFFF { continue }
            let nextValue = last.value == 0xD7FF ? 0xE000 : last.value + 1
            if let next = Unicode.Scalar(nextValue) {
                scalars.append(next)
                return String(String.UnicodeScalarView(scalars))
            }
        }
        return nil
    }
}
