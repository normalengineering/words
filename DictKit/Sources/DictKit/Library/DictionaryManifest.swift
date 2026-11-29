import Foundation

public struct DictionaryID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    /// A folder-safe identifier derived from a dictionary name, with a short random suffix.
    static func make(from name: String) -> DictionaryID {
        let slug = name
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }
            .joined()
            .split(separator: "-")
            .joined(separator: "-")
        let suffix = UUID().uuidString.prefix(6).lowercased()
        return DictionaryID("\(slug.prefix(40).isEmpty ? "dictionary" : String(slug.prefix(40)))-\(suffix)")
    }

    /// APFS/POSIX directory entries cap at 255 UTF-8 bytes; ASCII folder-safe IDs are 1 byte each.
    static let maxFolderLength = 255
    /// Leaves room for multi-dictionary archive suffixes (`_1`, `_2`, ...).
    static let maxInstallableLength = 240

    /// Whether an install can ask for this ID, as catalog entries do. Members of a multi-dictionary
    /// archive get `_1`, `_2`…, so `_` is kept for them and requested IDs can't contain it. IDs are
    /// lowercase, like generated ones, so two can't name the same folder on a case-insensitive disk.
    var isInstallable: Bool {
        isFolderSafe
            && rawValue.utf8.count <= Self.maxInstallableLength
            && !rawValue.contains("_")
            && rawValue == rawValue.lowercased()
    }

    /// Starts with a letter or digit, so it's never `.`, `..` or a hidden folder the library
    /// would skip, fits in a single filesystem path component, and contains only ASCII letters,
    /// digits, `-`, `_` and `.`.
    var isFolderSafe: Bool {
        guard rawValue.utf8.count <= Self.maxFolderLength,
              let first = rawValue.first, first.isASCII, first.isLetter || first.isNumber
        else { return false }
        return rawValue.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }
}

public struct DictionaryLanguages: Codable, Sendable, Hashable {
    /// Headword language, as a BCP-47 code ("en", "de", "zh-Hans").
    public var from: String?
    /// Definition language.
    public var to: String?

    public init(from: String? = nil, to: String? = nil) {
        self.from = from
        self.to = to
    }

    /// The language without its script or region: "zh-Hans" and "zh_TW" are both "zh". Norwegian
    /// Bokmål is "no": iOS reports "nb", while dictionaries and Wiktionary use "no".
    public static func base(_ code: String) -> String {
        let base = String(code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
        return base == "nb" ? "no" : base
    }
}

public struct DictionaryOrigin: Codable, Sendable, Hashable {
    public var catalogID: String?
    public var collection: String?
    public var downloadURL: URL?
    public var homepage: URL?

    public init(catalogID: String? = nil, collection: String? = nil, downloadURL: URL? = nil, homepage: URL? = nil) {
        self.catalogID = catalogID
        self.collection = collection
        self.downloadURL = downloadURL
        self.homepage = homepage
    }
}

/// Stored as `manifest.json` in each installed dictionary's folder.
public struct DictionaryManifest: Codable, Sendable, Hashable, Identifiable {
    public var id: DictionaryID
    public var format: String
    public var metadata: DictionaryMetadata
    public var languages: DictionaryLanguages
    public var license: String?
    public var origin: DictionaryOrigin?
    public var installedAt: Date
    public var sizeInBytes: Int64
    public var entryCount: Int
    public var synonymCount: Int

    public var name: String { metadata.name }
}

public struct InstalledDictionary: Sendable, Hashable, Identifiable {
    public var manifest: DictionaryManifest
    public var isEnabled: Bool
    public var folder: URL

    public var id: DictionaryID { manifest.id }
    public var name: String { manifest.name }
}
