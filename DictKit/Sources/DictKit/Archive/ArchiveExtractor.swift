import Foundation
import ZIPFoundation

enum ArchiveLimits {
    static let maxExtractedBytes: UInt64 = 8 * 1024 * 1024 * 1024
    /// For data decompressed into memory, like a gzipped `.idx`, where running out of memory would
    /// end the app instead of failing the install.
    static let maxInMemoryBytes: UInt64 = 512 * 1024 * 1024
    static let maxEntries = 100_000
}

/// Extracts dictionary downloads and imports. Detects the container from magic bytes rather than
/// the file name, and rejects paths that would escape the destination.
enum ArchiveExtractor {
    enum Kind: Equatable {
        case zip, gzip, xz, tar, bzip2, other
    }

    static func kind(of url: URL) throws -> Kind {
        let handle = try FileHandle(forReadingFrom: url)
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
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: looseFiles, withIntermediateDirectories: true)

        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue {
            try fileManager.copyItem(at: source, to: destination.appending(path: source.lastPathComponent))
            return
        }

        let sourceKind = try kind(of: source)
        switch sourceKind {
        case .zip:
            try extractZip(source, into: destination, limit: limit)
        case .tar:
            try TarReader.extract(source, into: destination, limit: limit)
        case .gzip, .xz:
            if sourceKind == .gzip, !isTarballName(source), try DictzipReader(url: source) != nil {
                // A lone dictzip file (e.g. "words.dict.dz"): keep it compressed for random access.
                try fileManager.copyItem(at: source, to: looseFiles.appending(path: source.lastPathComponent))
                return
            }
            let decompressed = scratch.appending(path: UUID().uuidString)
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: decompressed) }
            if sourceKind == .gzip {
                try Gzip.decompress(file: source, to: decompressed, limit: limit)
            } else {
                try XZ.decompress(file: source, to: decompressed, limit: limit)
            }
            if try kind(of: decompressed) == .tar {
                try TarReader.extract(decompressed, into: destination, limit: limit)
            } else {
                let name = source.deletingPathExtension().lastPathComponent
                try fileManager.moveItem(at: decompressed, to: looseFiles.appending(path: name))
            }
        case .bzip2:
            throw DictKitError.unsupportedArchive("bzip2")
        case .other:
            try fileManager.copyItem(at: source, to: looseFiles.appending(path: source.lastPathComponent))
        }
    }

    private static func isTarballName(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz")
    }

    private static func extractZip(
        _ source: URL,
        into destination: URL,
        limit: UInt64 = ArchiveLimits.maxExtractedBytes
    ) throws {
        let archive: Archive
        do {
            archive = try Archive(url: source, accessMode: .read)
        } catch {
            throw DictKitError.malformed("unreadable zip archive")
        }
        var total: UInt64 = 0
        var count = 0
        for entry in archive {
            if Task.isCancelled { throw DictKitError.cancelled }
            count += 1
            guard count <= ArchiveLimits.maxEntries else { throw DictKitError.archiveTooLarge }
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
            guard entry.uncompressedSize <= limit - total else { throw DictKitError.archiveTooLarge }
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try extractZipFile(entry, from: archive, to: target, totalBytes: &total, limit: limit)
        }
    }

    private static func extractZipFile(
        _ entry: Entry,
        from archive: Archive,
        to target: URL,
        totalBytes: inout UInt64,
        limit: UInt64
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
            guard chunkSize <= limit - totalBytes else { throw DictKitError.archiveTooLarge }
            totalBytes += chunkSize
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
