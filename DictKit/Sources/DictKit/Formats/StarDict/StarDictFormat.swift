import Foundation

/// StarDict, the most widely used open dictionary format: `.ifo` metadata, `.idx` headword
/// index, `.dict` or dictzip `.dict.dz` definitions, an optional `.syn` synonym file and an
/// optional `res/` resource folder.
public enum StarDictFormat: DictionaryFormat {
    public static let identifier = "stardict"

    static let indexExtensions = [".idx", ".idx.gz"]
    static let dataExtensions = [".dict.dz", ".dict", ".dict.gz"]
    static let synonymExtensions = [".syn", ".syn.gz"]

    public static func locate(in directory: URL) throws -> [DictionaryFileSet] {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var sets: [DictionaryFileSet] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "ifo" {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let folder = url.deletingLastPathComponent()
            let base = url.deletingPathExtension().lastPathComponent
            let siblings = (try? fileManager.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]
            )) ?? []

            func sibling(_ extensions: [String]) -> URL? {
                for ext in extensions {
                    if let match = siblings.first(where: {
                        $0.lastPathComponent.caseInsensitiveCompare(base + ext) == .orderedSame
                            && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    }) {
                        return match
                    }
                }
                return nil
            }

            guard let index = sibling(indexExtensions), let data = sibling(dataExtensions) else { continue }
            var files = [url, index, data]
            if let synonyms = sibling(synonymExtensions) { files.append(synonyms) }

            let resourceDir = siblings.first {
                $0.lastPathComponent.caseInsensitiveCompare("res") == .orderedSame
                    && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            sets.append(DictionaryFileSet(format: identifier, files: files, resourceDirectory: resourceDir))
        }
        return sets.sorted { $0.files[0].path < $1.files[0].path }
    }

    public static func prepare(folder: URL) throws {
        let fileManager = FileManager.default
        let files = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let name = file.lastPathComponent.lowercased()
            let isGzipData = name.hasSuffix(".dict.gz")
            let isPlainGzipDictzip = try name.hasSuffix(".dict.dz") && DictzipReader(url: file) == nil
            guard isGzipData || isPlainGzipDictzip else { continue }
            // No chunk table means no random access: decompress once at install time.
            let output = file.deletingPathExtension()
            guard !fileManager.fileExists(atPath: output.path) else {
                throw DictKitError.malformed("duplicate dictionary data file")
            }
            try Gzip.decompress(file: file, to: output)
            try fileManager.removeItem(at: file)
        }
    }

    public static func open(folder: URL) throws -> any DictionarySource {
        try StarDictSource(folder: folder)
    }
}

final class StarDictSource: DictionarySource {
    /// Sizes come from untrusted files, so cap what's read into memory. Real `.ifo` files are a
    /// few KB and real definitions, even with pictures or sound, a few MB.
    static let maxInfoBytes = 1 << 20
    static let maxDefinitionBytes: UInt32 = 64 << 20

    let info: StarDictInfo
    private let indexURL: URL
    private let synonymURL: URL?
    private let reader: any RandomAccessReader

    init(folder: URL) throws {
        let files = try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let ifo = files.first(where: { $0.pathExtension.lowercased() == "ifo" }) else {
            throw DictKitError.missingFile(".ifo")
        }
        let base = ifo.deletingPathExtension().lastPathComponent
        func file(_ extensions: [String]) -> URL? {
            for ext in extensions {
                if let match = files.first(where: { $0.lastPathComponent.caseInsensitiveCompare(base + ext) == .orderedSame }) {
                    return match
                }
            }
            return nil
        }

        guard let ifoSize = try ifo.resourceValues(forKeys: [.fileSizeKey]).fileSize, ifoSize <= Self.maxInfoBytes else {
            throw DictKitError.malformed(".ifo is too large")
        }
        let ifoData = try Data(contentsOf: ifo)
        info = try StarDictInfo.parse(String(decoding: ifoData, as: UTF8.self))
        guard let indexURL = file(StarDictFormat.indexExtensions) else { throw DictKitError.missingFile(".idx") }
        self.indexURL = indexURL
        synonymURL = file(StarDictFormat.synonymExtensions)

        if let dictzip = file([".dict.dz"]) {
            guard let reader = try DictzipReader(url: dictzip) else {
                throw DictKitError.malformed(".dict.dz has no chunk table")
            }
            self.reader = reader
        } else if let plain = file([".dict"]) {
            reader = try PlainFileReader(url: plain)
        } else {
            throw DictKitError.missingFile(".dict")
        }
    }

    var metadata: DictionaryMetadata {
        DictionaryMetadata(
            name: info.bookName,
            author: info.author ?? info.email,
            description: info.description,
            website: info.website,
            date: info.date,
            version: info.version,
            entryCount: info.wordCount,
            synonymCount: info.synonymCount
        )
    }

    func enumerateEntries(_ body: (String, EntryLocation) throws -> Void) throws {
        let data = try Self.load(indexURL)
        let is64Bit = info.indexOffsetBits == 64
        try data.withUnsafeBytes { bytes in
            var reader = ByteReader(bytes)
            while !reader.isAtEnd {
                let word = try reader.readCString()
                let offset = is64Bit ? try reader.readUInt64() : UInt64(try reader.readUInt32())
                let size = try reader.readUInt32()
                try body(word, EntryLocation(offset: offset, size: size))
            }
        }
    }

    func enumerateSynonyms(_ body: (String, Int) throws -> Void) throws {
        guard let synonymURL else { return }
        let data = try Self.load(synonymURL)
        try data.withUnsafeBytes { bytes in
            var reader = ByteReader(bytes)
            while !reader.isAtEnd {
                let word = try reader.readCString()
                let ordinal = try reader.readUInt32()
                try body(word, Int(ordinal))
            }
        }
    }

    func definition(at location: EntryLocation) throws -> Definition {
        guard location.size <= Self.maxDefinitionBytes else { throw DictKitError.malformed("definition is too large") }
        let data = try reader.read(offset: location.offset, size: Int(location.size))
        return try StarDictDefinitionParser.parse(data, sameTypeSequence: info.sameTypeSequence)
    }

    private static func load(_ url: URL) throws -> Data {
        guard let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              fileSize >= 0,
              UInt64(fileSize) <= ArchiveLimits.maxInMemoryBytes
        else {
            throw DictKitError.archiveTooLarge
        }
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        return data.starts(with: Gzip.magic) ? try Gzip.decompress(data) : data
    }
}

enum StarDictDefinitionParser {
    static func parse(_ data: Data, sameTypeSequence: String?) throws -> Definition {
        try data.withUnsafeBytes { bytes in
            var reader = ByteReader(bytes)
            var parts: [DefinitionPart] = []

            if let sequence = sameTypeSequence.map({ Array($0.utf8) }), !sequence.isEmpty {
                for (index, type) in sequence.enumerated() {
                    let isLast = index == sequence.count - 1
                    parts.append(try readPart(type: type, from: &reader, untilEnd: isLast))
                }
            } else {
                while !reader.isAtEnd {
                    let type = try reader.readUInt8()
                    parts.append(try readPart(type: type, from: &reader, untilEnd: false))
                }
            }
            return Definition(parts: parts.filter { !$0.isEmpty })
        }
    }

    private static func readPart(type: UInt8, from reader: inout ByteReader, untilEnd: Bool) throws -> DefinitionPart {
        if type >= UInt8(ascii: "A"), type <= UInt8(ascii: "Z") {
            let data: Data
            if untilEnd {
                data = reader.readRemaining()
            } else {
                data = try reader.readBytes(Int(try reader.readUInt32()))
            }
            switch type {
            case UInt8(ascii: "W"): return .audio(data)
            case UInt8(ascii: "P"): return .image(data)
            default: return .plainText("")
            }
        }

        if type == UInt8(ascii: "l") {
            let raw = untilEnd ? reader.readRemaining() : reader.readBytesToTerminatorOrEnd()
            guard let text = String(data: raw, encoding: .utf8) else {
                throw DictKitError.malformed("unsupported non-UTF-8 locale text")
            }
            return .plainText(text)
        }

        let text = untilEnd ? String(decoding: reader.readRemaining(), as: UTF8.self) : reader.readStringToTerminatorOrEnd()
        switch type {
        case UInt8(ascii: "h"): return .html(text)
        case UInt8(ascii: "g"): return .pango(text)
        case UInt8(ascii: "x"): return .xdxf(text)
        case UInt8(ascii: "t"): return .phonetic(text)
        case UInt8(ascii: "w"): return .wikiMarkup(text)
        case UInt8(ascii: "r"):
            let paths = text
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return .resources(paths)
        default: return .plainText(text) // m, y, k, n and unknown text types
        }
    }
}

private extension DefinitionPart {
    var isEmpty: Bool {
        switch self {
        case let .plainText(text), let .html(text), let .xdxf(text), let .pango(text),
             let .phonetic(text), let .wikiMarkup(text):
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .resources(paths): paths.isEmpty
        case let .image(data), let .audio(data): data.isEmpty
        }
    }
}
