import Darwin
import Foundation
import ZIPFoundation

enum ArchiveLimits {
    static let maxExtractedBytes: UInt64 = 8 * 1024 * 1024 * 1024
    /// For data decompressed into memory, like a gzipped `.idx`, where running out of memory would
    /// end the app instead of failing the install.
    static let maxInMemoryBytes: UInt64 = 512 * 1024 * 1024
    static let maxEntries = 100_000
}

/// Shared byte and entry budget enforced across every source extracted in a single install request.
struct ExtractionBudget: Sendable {
    var remainingBytes: UInt64
    var remainingEntries: Int

    init(
        bytes: UInt64 = ArchiveLimits.maxExtractedBytes,
        entries: Int = ArchiveLimits.maxEntries
    ) {
        self.remainingBytes = bytes
        self.remainingEntries = entries
    }

    mutating func consumeEntry() throws {
        guard remainingEntries > 0 else { throw DictKitError.archiveTooLarge }
        remainingEntries -= 1
    }

    mutating func consumeBytes(_ count: UInt64) throws {
        guard count <= remainingBytes else { throw DictKitError.archiveTooLarge }
        remainingBytes -= count
    }

    func checkBytes(_ count: UInt64) throws {
        guard count <= remainingBytes else { throw DictKitError.archiveTooLarge }
    }
}

/// Extracts dictionary downloads and imports. Detects the container from magic bytes rather than
/// the file name, and rejects paths that would escape the destination.
enum ArchiveExtractor {
    enum Kind: Equatable {
        case zip, gzip, xz, tar, bzip2, other
    }

    static func kind(of url: URL) throws -> Kind {
        let handle = try FileHandle.openReadingNoFollow(at: url)
        defer { try? handle.close() }
        let header = [UInt8](try handle.read(upToCount: 512) ?? Data())
        if header.starts(with: [0x50, 0x4B, 0x03, 0x04])
            || header.starts(with: [0x50, 0x4B, 0x05, 0x06]) { return .zip }
        if header.starts(with: Gzip.magic) { return .gzip }
        if header.starts(with: XZ.magic) { return .xz }
        if header.starts(with: [0x42, 0x5A, 0x68]) { return .bzip2 }
        if TarReader.isTar(header) { return .tar }
        return .other
    }

    /// Extracts `source` into `destination`. Files that aren't archives go to `looseFiles`, a
    /// folder shared by every source of one install, so picking a `.ifo`, `.idx` and `.dict.dz`
    /// separately still yields one dictionary.
    static func extract(
        _ source: URL,
        into destination: URL,
        looseFiles: URL,
        scratch: URL,
        limit: UInt64 = ArchiveLimits.maxExtractedBytes
    ) throws {
        var budget = ExtractionBudget(bytes: limit)
        try extract(source, into: destination, looseFiles: looseFiles, scratch: scratch, budget: &budget)
    }

    static func extract(
        _ source: URL,
        into destination: URL,
        looseFiles: URL,
        scratch: URL,
        budget: inout ExtractionBudget
    ) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: looseFiles, withIntermediateDirectories: true)

        if try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw DictKitError.unsafeArchivePath(source.lastPathComponent)
        }

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue {
            try consumeDirectoryBudget(of: source, budget: &budget)
            try fileManager.copyItem(at: source, to: destination.appending(path: source.lastPathComponent))
            return
        }

        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw DictKitError.unsafeArchivePath(source.lastPathComponent)
        }
        let sourceKind = try kind(of: source)
        switch sourceKind {
        case .zip:
            let entriesBefore = budget.remainingEntries
            try extractZip(source, into: destination, budget: &budget)
            if budget.remainingEntries == entriesBefore {
                try budget.consumeEntry()
            }
        case .tar:
            let entriesBefore = budget.remainingEntries
            try TarReader.extract(source, into: destination, budget: &budget)
            if budget.remainingEntries == entriesBefore {
                try budget.consumeEntry()
            }
        case .gzip, .xz:
            if sourceKind == .gzip, !isTarballName(source), try DictzipReader(url: source) != nil {
                // A lone dictzip file (e.g. "words.dict.dz"): keep it compressed for random access.
                try budget.consumeEntry()
                try consumeFileSize(of: source, budget: &budget)
                try fileManager.copyItem(at: source, to: looseFiles.appending(path: source.lastPathComponent))
                return
            }
            guard budget.remainingEntries > 0 else { throw DictKitError.archiveTooLarge }
            let decompressed = scratch.appending(path: UUID().uuidString)
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: decompressed) }
            let decompressedBytes: UInt64
            if sourceKind == .gzip {
                decompressedBytes = try Gzip.decompress(file: source, to: decompressed, limit: budget.remainingBytes)
            } else {
                decompressedBytes = try XZ.decompress(file: source, to: decompressed, limit: budget.remainingBytes)
            }
            if try kind(of: decompressed) == .tar {
                let bytesBeforeTar = budget.remainingBytes
                let entriesBefore = budget.remainingEntries
                try TarReader.extract(decompressed, into: destination, budget: &budget)
                if budget.remainingEntries == entriesBefore {
                    try budget.consumeEntry()
                }
                let tarBytes = bytesBeforeTar - budget.remainingBytes
                if decompressedBytes > tarBytes {
                    try budget.consumeBytes(decompressedBytes - tarBytes)
                }
            } else {
                try budget.consumeEntry()
                try budget.consumeBytes(decompressedBytes)
                let name = source.deletingPathExtension().lastPathComponent
                let target = try safeLooseFileDestination(named: name, in: looseFiles)
                try fileManager.moveItem(at: decompressed, to: target)
            }
        case .bzip2:
            throw DictKitError.unsupportedArchive("bzip2")
        case .other:
            try budget.consumeEntry()
            try consumeFileSize(of: source, budget: &budget)
            try fileManager.copyItem(at: source, to: looseFiles.appending(path: source.lastPathComponent))
        }
    }

    private static func safeLooseFileDestination(named name: String, in looseFiles: URL) throws -> URL {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.unicodeScalars.contains("/"),
              !name.unicodeScalars.contains("\0")
        else {
            throw DictKitError.unsafeArchivePath(name)
        }
        return looseFiles.appending(path: name, directoryHint: .notDirectory)
    }

    private static func consumeFileSize(of url: URL, budget: inout ExtractionBudget) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values.fileSize, size > 0 {
            try budget.consumeBytes(UInt64(size))
        }
    }

    private static func consumeDirectoryBudget(of directory: URL, budget: inout ExtractionBudget) throws {
        if try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw DictKitError.unsafeArchivePath(directory.lastPathComponent)
        }
        try budget.consumeEntry()
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        ) else {
            throw DictKitError.malformed("could not inspect source directory")
        }
        for case let item as URL in enumerator {
            if Task.isCancelled { throw DictKitError.cancelled }
            try budget.consumeEntry()
            let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            guard values.isSymbolicLink != true,
                  values.isRegularFile == true || values.isDirectory == true
            else {
                throw DictKitError.unsafeArchivePath(item.lastPathComponent)
            }
            if values.isRegularFile == true, let size = values.fileSize, size > 0 {
                try budget.consumeBytes(UInt64(size))
            }
        }
    }

    private static func isTarballName(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz")
    }

    private static func extractZip(
        _ source: URL,
        into destination: URL,
        budget: inout ExtractionBudget
    ) throws {
        let archive: Archive
        do {
            archive = try Archive(url: source, accessMode: .read)
        } catch {
            throw DictKitError.malformed("unreadable zip archive")
        }
        for entry in archive {
            if Task.isCancelled { throw DictKitError.cancelled }
            try budget.consumeEntry()
            guard entry.type != .symlink else { continue }
            if entry.type == .directory {
                let components = try pathComponents(of: entry.path)
                guard !components.isEmpty else { continue }
                let target = components.reduce(destination) { $0.appending(path: $1) }
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            let target = try safeDestination(for: entry.path, in: destination)
            // Early rejection from archive metadata; actual written bytes are enforced below.
            try budget.checkBytes(entry.uncompressedSize)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try extractZipFile(entry, from: archive, to: target, budget: &budget)
        }
    }

    private static func extractZipFile(
        _ entry: Entry,
        from archive: Archive,
        to target: URL,
        budget: inout ExtractionBudget
    ) throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: target.path) else {
            throw DictKitError.malformed("duplicate archive entry")
        }
        guard fileManager.createFile(atPath: target.path, contents: nil) else {
            throw DictKitError.malformed("could not create extracted file")
        }
        var succeeded = false
        defer { if !succeeded { try? fileManager.removeItem(at: target) } }
        let output = try FileHandle(forWritingTo: target)
        var isClosed = false
        defer { if !isClosed { try? output.close() } }
        var entryBytes: UInt64 = 0
        let checksum = try archive.extract(entry) { chunk in
            if Task.isCancelled { throw DictKitError.cancelled }
            let chunkSize = UInt64(chunk.count)
            try budget.consumeBytes(chunkSize)
            entryBytes += chunkSize
            try output.write(contentsOf: chunk)
        }
        try output.close()
        isClosed = true
        guard entryBytes == entry.uncompressedSize else {
            throw DictKitError.malformed("zip entry size mismatch")
        }
        guard checksum == entry.checksum else {
            throw DictKitError.checksumMismatch
        }
        succeeded = true
    }

    /// Splits an archive member path on raw `/` and `\` Unicode scalars (not extended grapheme
    /// clusters) so combining marks after a slash cannot hide a path separator from POSIX APIs.
    static func pathComponents(of memberPath: String) throws -> [String] {
        let scalars = memberPath.unicodeScalars
        guard let first = scalars.first, first != "/", first != "\\" else {
            throw DictKitError.unsafeArchivePath(memberPath)
        }
        var components: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in scalars {
            if scalar == "\0" {
                throw DictKitError.unsafeArchivePath(memberPath)
            }
            if scalar == "/" || scalar == "\\" {
                if !current.isEmpty {
                    components.append(String(current))
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty {
            components.append(String(current))
        }
        if components.contains("..") {
            throw DictKitError.unsafeArchivePath(memberPath)
        }
        return components.filter { $0 != "." }
    }

    /// Resolves an archive member path inside `destination`, rejecting absolute paths and `..`.
    static func safeDestination(for memberPath: String, in destination: URL) throws -> URL {
        let components = try pathComponents(of: memberPath)
        guard !components.isEmpty else {
            throw DictKitError.unsafeArchivePath(memberPath)
        }
        return components.reduce(destination) { $0.appending(path: $1) }
    }
}

extension FileHandle {
    /// Opens an existing file for reading without following a symbolic link at the final component.
    static func openReadingNoFollow(at url: URL) throws -> FileHandle {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP {
                throw DictKitError.unsafeArchivePath(url.lastPathComponent)
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
