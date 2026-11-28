import Foundation

/// A dictionary file format. Adding a format means adding one conformer and registering it in
/// `FormatRegistry`; installing, indexing, search and rendering stay unchanged.
public protocol DictionaryFormat: Sendable {
    static var identifier: String { get }

    /// Finds every dictionary of this format under `directory`, recursively.
    static func locate(in directory: URL) throws -> [DictionaryFileSet]

    /// Runs once after a dictionary's files are moved into their own folder, e.g. to decompress
    /// files that can't be read with random access.
    static func prepare(folder: URL) throws

    static func open(folder: URL) throws -> any DictionarySource
}

/// The files that make up one dictionary, as found inside an extracted archive.
public struct DictionaryFileSet: Sendable, Hashable {
    public var format: String
    public var files: [URL]
    public var resourceDirectory: URL?

    public init(format: String, files: [URL], resourceDirectory: URL? = nil) {
        self.format = format
        self.files = files
        self.resourceDirectory = resourceDirectory
    }
}

/// Read access to one dictionary's headwords and definitions. Not thread-safe: each instance is
/// owned by a single actor or task.
public protocol DictionarySource: AnyObject {
    var metadata: DictionaryMetadata { get }

    /// Calls `body` for every entry in file order. Entry ordinals start at 0 and are what
    /// `enumerateSynonyms` refers to.
    func enumerateEntries(_ body: (_ word: String, _ location: EntryLocation) throws -> Void) throws

    /// Calls `body` for every alternate spelling or synonym, with the ordinal of the entry it points to.
    func enumerateSynonyms(_ body: (_ word: String, _ entryOrdinal: Int) throws -> Void) throws

    func definition(at location: EntryLocation) throws -> Definition
}

public struct EntryLocation: Sendable, Hashable, Codable {
    public var offset: UInt64
    public var size: UInt32

    public init(offset: UInt64, size: UInt32) {
        self.offset = offset
        self.size = size
    }
}

public struct DictionaryMetadata: Sendable, Hashable, Codable {
    public var name: String
    public var author: String?
    public var description: String?
    public var website: String?
    public var date: String?
    public var version: String?
    public var entryCount: Int?
    public var synonymCount: Int?

    public init(
        name: String,
        author: String? = nil,
        description: String? = nil,
        website: String? = nil,
        date: String? = nil,
        version: String? = nil,
        entryCount: Int? = nil,
        synonymCount: Int? = nil
    ) {
        self.name = name
        self.author = author
        self.description = description
        self.website = website
        self.date = date
        self.version = version
        self.entryCount = entryCount
        self.synonymCount = synonymCount
    }
}

public struct Definition: Sendable, Hashable {
    public var parts: [DefinitionPart]

    public init(parts: [DefinitionPart]) {
        self.parts = parts
    }
}

public enum DefinitionPart: Sendable, Hashable {
    case plainText(String)
    case html(String)
    case xdxf(String)
    case pango(String)
    case phonetic(String)
    case wikiMarkup(String)
    /// Paths into the dictionary's resource folder, e.g. `img:pic/apple.png`.
    case resources([String])
    case image(Data)
    case audio(Data)
}
