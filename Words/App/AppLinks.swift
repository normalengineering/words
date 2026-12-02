import DictKit
import Foundation

enum AppLinks {
    static let catalog = URL(string: "https://raw.githubusercontent.com/normalengineering/words/main/Words/Resources/catalog.json")!
    static let sourceCode = URL(string: "https://github.com/normalengineering/words")!
    /// The subject tells our shared inbox which app it's about.
    static let contact = URL(string: "mailto:info@normalengineering.org?subject=Words")!

    /// The word on Wiktionary, in the given language's edition.
    static func wiktionary(_ word: String, language: String?) -> URL? {
        let base = DictionaryLanguages.base(language ?? "")
        let edition = base.isEmpty ? Locale.current.language.languageCode?.identifier ?? "en" : base
        let title = word.replacingOccurrences(of: " ", with: "_")
        guard let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "https://\(edition).wiktionary.org/wiki/\(encoded)")
    }
}
