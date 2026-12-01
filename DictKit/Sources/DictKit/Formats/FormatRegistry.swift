import Foundation

public enum FormatRegistry {
    public static let formats: [any DictionaryFormat.Type] = [StarDictFormat.self]

    static func format(_ identifier: String) -> (any DictionaryFormat.Type)? {
        formats.first { $0.identifier == identifier }
    }

    /// Every dictionary in `directory` and the files each one is made of.
    public static func locateAll(in directory: URL) throws -> [DictionaryFileSet] {
        try formats.flatMap { try $0.locate(in: directory) }
    }
}
