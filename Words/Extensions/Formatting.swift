import DictKit
import Foundation

extension DictionaryLanguages {
    /// "English", "German → English", or nil when unknown.
    var displayName: String? {
        let from = Self.name(for: from)
        let to = Self.name(for: to)
        switch (from.isEmpty, to.isEmpty) {
        case (true, _): return nil
        case (false, true): return from
        case (false, false):
            guard from != to else { return from }
            let arrow = Locale.current.language.characterDirection == .rightToLeft ? "←" : "→"
            return "\(from) \(arrow) \(to)"
        }
    }

    /// English names from the catalog, kept current by `CatalogService`.
    static var catalogNames: [String: String] = [:]

    /// The language's name in the user's language ("de" → "German"), or "" for no code. iOS has no
    /// name for many historical and regional languages ("acw"), so those use the catalog's.
    static func name(for code: String?) -> String {
        guard let code, !code.isEmpty else { return "" }
        if let name = Locale.current.localizedString(forLanguageCode: code), name != code { return name }
        return catalogNames[code] ?? code
    }

    /// "German → English · 12,345 words · 4.5 MB", leaving out whatever isn't known.
    fileprivate func summary(entries: Int?, size: Int64?) -> String {
        var parts: [String] = []
        if let displayName { parts.append(displayName) }
        if let entries { parts.append(String(localized: "\(entries) words")) }
        if let size { parts.append(size.formattedFileSize) }
        return parts.joined(separator: " · ")
    }
}

extension CatalogEntry {
    /// "German → English · 12,345 words · 4.5 MB"
    var summary: String {
        languages.summary(entries: entries, size: size)
    }
}

extension InstalledDictionary {
    /// "English · 1,234 words · 34 MB"
    var summary: String {
        manifest.languages.summary(entries: manifest.entryCount, size: manifest.sizeInBytes)
    }
}

extension Int64 {
    /// A byte count the way Files and Settings show sizes: "4.5 MB".
    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
