import Foundation

/// Streams a POSIX/GNU tar file to disk. Supports regular files, directories, GNU long names and
/// PAX `path`/`size` records; links and devices are skipped.
enum TarReader {
    private static let blockSize = 512

    static func isTar(_ header: [UInt8]) -> Bool {
        guard header.count >= blockSize else { return false }
        if Array(header[257 ..< 262]) == Array("ustar".utf8) { return true }
        return header[0] != 0 && hasValidChecksum(header)
    }

    static func extract(
        _ source: URL,
        into destination: URL,
        limit: UInt64 = ArchiveLimits.maxExtractedBytes
    ) throws {
        var budget = ExtractionBudget(bytes: limit)
        try extract(source, into: destination, budget: &budget)
    }

    static func extract(
        _ source: URL,
        into destination: URL,
        budget: inout ExtractionBudget
    ) throws {
        let input = try FileHandle.openReadingNoFollow(at: source)
        defer { try? input.close() }
        let fileLength = try input.seekToEnd()
        try input.seek(toOffset: 0)
        let fileManager = FileManager.default

        var pendingLongName: String?
        var pendingSize: UInt64?
        var hasPendingExtension = false

        while let block = try input.read(upToCount: blockSize), !block.isEmpty {
            guard block.count == blockSize else {
                throw DictKitError.malformed("truncated tar header")
            }
            let header = [UInt8](block)
            if header.allSatisfy({ $0 == 0 }) { break }
            guard hasValidChecksum(header) else {
                throw DictKitError.malformed("invalid tar checksum")
            }
            if Task.isCancelled { throw DictKitError.cancelled }
            try budget.consumeEntry()

            let type = header[156]

            switch type {
            case UInt8(ascii: "L"), UInt8(ascii: "x"):
                guard let headerSize = parseSize(header[124 ..< 136]) else { throw DictKitError.malformed("tar size") }
                let payload = try readPayload(input, size: headerSize, fileLength: fileLength)
                hasPendingExtension = true
                if type == UInt8(ascii: "L") {
                    pendingLongName = String(decoding: payload.prefix { $0 != 0 }, as: UTF8.self)
                } else {
                    let records = try parsePAXRecords(payload)
                    if let path = records.path { pendingLongName = path }
                    if let size = records.size { pendingSize = size }
                }
                continue
            case UInt8(ascii: "g"):
                guard let headerSize = parseSize(header[124 ..< 136]) else { throw DictKitError.malformed("tar size") }
                let payload = try readPayload(input, size: headerSize, fileLength: fileLength)
                let records = try parsePAXRecords(payload)
                if records.path != nil || records.size != nil {
                    throw DictKitError.unsupportedArchive("global PAX overrides")
                }
                continue
            default:
                break
            }

            let size: UInt64
            if let overridden = pendingSize {
                size = overridden
            } else {
                guard let parsed = parseSize(header[124 ..< 136]) else { throw DictKitError.malformed("tar size") }
                size = parsed
            }
            pendingSize = nil
            let name = pendingLongName ?? headerName(header)
            pendingLongName = nil
            hasPendingExtension = false

            switch type {
            case UInt8(ascii: "5"):
                let components = try ArchiveExtractor.pathComponents(of: name)
                if !components.isEmpty {
                    let target = components.reduce(destination) { $0.appending(path: $1) }
                    try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
                }
                try skip(input, size: size, fileLength: fileLength)
            case UInt8(ascii: "0"), 0, UInt8(ascii: "7"):
                let target = try ArchiveExtractor.safeDestination(for: name, in: destination)
                try budget.consumeBytes(size)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try copy(input, size: size, fileLength: fileLength, to: target)
            case UInt8(ascii: "S"):
                throw DictKitError.unsupportedArchive("GNU sparse tar")
            default:
                try skip(input, size: size, fileLength: fileLength)
            }
        }
        guard !hasPendingExtension else {
            throw DictKitError.malformed("dangling tar extension header")
        }
    }

    private static func hasValidChecksum(_ header: [UInt8]) -> Bool {
        guard header.count >= blockSize,
              let stored = parseUnsignedOctal(header[148 ..< 156], allowEmpty: false)
        else { return false }
        var unsignedSum: UInt64 = 0
        var signedSum: Int64 = 0
        for (index, byte) in header[0 ..< blockSize].enumerated() {
            if (148 ..< 156).contains(index) {
                unsignedSum += 32
                signedSum += 32
            } else {
                unsignedSum += UInt64(byte)
                signedSum += Int64(Int8(bitPattern: byte))
            }
        }
        return stored == unsignedSum || (signedSum >= 0 && stored == UInt64(signedSum))
    }

    private static func headerName(_ header: [UInt8]) -> String {
        let name = cString(header[0 ..< 100])
        let isPOSIXUstar = Array(header[257 ..< 263]) == Array("ustar\0".utf8)
        let prefix = isPOSIXUstar ? cString(header[345 ..< 500]) : ""
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private static func cString(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func parseUnsignedOctal(_ bytes: ArraySlice<UInt8>, allowEmpty: Bool = true) -> UInt64? {
        let trimmed = bytes.drop { $0 == UInt8(ascii: " ") }
        let digits = trimmed.prefix { $0 != 0 && $0 != UInt8(ascii: " ") }
        let trailing = trimmed.dropFirst(digits.count).prefix { $0 != 0 }
        guard trailing.allSatisfy({ $0 == UInt8(ascii: " ") }) else { return nil }
        guard !digits.isEmpty else { return allowEmpty ? 0 : nil }
        var value: UInt64 = 0
        for byte in digits {
            guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "7") else { return nil }
            let (shifted, overflow) = value.multipliedReportingOverflow(by: 8)
            guard !overflow else { return nil }
            value = shifted + UInt64(byte - UInt8(ascii: "0"))
        }
        return value
    }

    private static func parseSize(_ bytes: ArraySlice<UInt8>) -> UInt64? {
        if let first = bytes.first, first & 0x80 != 0 {
            // GNU base-256 encoding for large files; reject negative two's-complement values.
            guard first & 0x40 == 0 else { return nil }
            var value: UInt64 = UInt64(first & 0x7F)
            for byte in bytes.dropFirst() {
                guard value <= UInt64.max >> 8 else { return nil }
                value = value << 8 | UInt64(byte)
            }
            return value
        }
        return parseUnsignedOctal(bytes)
    }

    private static func parsePAXRecords(_ payload: Data) throws -> (path: String?, size: UInt64?) {
        let bytes = [UInt8](payload)
        var index = 0
        var path: String?
        var size: UInt64?

        while index < bytes.count {
            guard let spaceIndex = bytes[index...].firstIndex(of: UInt8(ascii: " ")) else {
                throw DictKitError.malformed("invalid PAX record")
            }
            let lengthBytes = bytes[index ..< spaceIndex]
            guard !lengthBytes.isEmpty,
                  lengthBytes.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
                  let recordLength = Int(String(decoding: lengthBytes, as: UTF8.self)),
                  recordLength > (spaceIndex - index) + 1,
                  recordLength <= bytes.count - index
            else {
                throw DictKitError.malformed("invalid PAX record length")
            }
            let recordEnd = index + recordLength
            guard bytes[recordEnd - 1] == UInt8(ascii: "\n") else {
                throw DictKitError.malformed("unterminated PAX record")
            }
            let body = bytes[(spaceIndex + 1) ..< (recordEnd - 1)]
            guard let equalsIndex = body.firstIndex(of: UInt8(ascii: "=")),
                  equalsIndex > body.startIndex
            else {
                throw DictKitError.malformed("invalid PAX record")
            }
            let key = String(decoding: body[body.startIndex ..< equalsIndex], as: UTF8.self)
            let valueBytes = body[body.index(after: equalsIndex)...]
            let value = String(decoding: valueBytes, as: UTF8.self)
            if key.hasPrefix("GNU.sparse.") {
                throw DictKitError.unsupportedArchive("GNU sparse tar")
            } else if key == "path" {
                path = value
            } else if key == "size" {
                guard !valueBytes.isEmpty,
                      valueBytes.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
                      let parsed = UInt64(value)
                else {
                    throw DictKitError.malformed("invalid PAX size")
                }
                size = parsed
            }
            index = recordEnd
        }
        return (path, size)
    }

    private static func paddedSize(_ size: UInt64) throws -> UInt64 {
        let mask = UInt64(blockSize - 1)
        let (rounded, overflow) = size.addingReportingOverflow(mask)
        guard !overflow else { throw DictKitError.malformed("tar size overflow") }
        return rounded & ~mask
    }

    private static func readPayload(_ input: FileHandle, size: UInt64, fileLength: UInt64) throws -> Data {
        guard size <= 1024 * 1024 else { throw DictKitError.malformed("tar header record too large") }
        let padded = try paddedSize(size)
        let current = try input.offset()
        guard current <= fileLength, padded <= fileLength - current else {
            throw DictKitError.malformed("truncated tar extension record")
        }
        let data = try input.read(upToCount: Int(padded)) ?? Data()
        guard UInt64(data.count) == padded else {
            throw DictKitError.malformed("truncated tar extension record")
        }
        return data.prefix(Int(size))
    }

    private static func skip(_ input: FileHandle, size: UInt64, fileLength: UInt64) throws {
        guard size > 0 else { return }
        let padded = try paddedSize(size)
        let current = try input.offset()
        guard current <= fileLength, padded <= fileLength - current else {
            throw DictKitError.malformed("truncated tar file")
        }
        try input.seek(toOffset: current + padded)
    }

    private static func copy(_ input: FileHandle, size: UInt64, fileLength: UInt64, to target: URL) throws {
        let padded = try paddedSize(size)
        let current = try input.offset()
        guard current <= fileLength, padded <= fileLength - current else {
            throw DictKitError.malformed("truncated tar file")
        }
        let fileManager = FileManager.default
        guard fileManager.createFile(atPath: target.path, contents: nil) else {
            throw DictKitError.malformed("could not create extracted file")
        }
        var succeeded = false
        defer { if !succeeded { try? fileManager.removeItem(at: target) } }
        let output = try FileHandle(forWritingTo: target)
        var isClosed = false
        defer { if !isClosed { try? output.close() } }
        var remaining = size
        while remaining > 0 {
            if Task.isCancelled { throw DictKitError.cancelled }
            let chunk = try input.read(upToCount: Int(min(remaining, 1024 * 1024))) ?? Data()
            guard !chunk.isEmpty else { throw DictKitError.malformed("truncated tar file") }
            try output.write(contentsOf: chunk)
            remaining -= UInt64(chunk.count)
        }
        try output.close()
        isClosed = true
        let padding = padded - size
        if padding > 0 {
            try input.seek(toOffset: try input.offset() + padding)
        }
        succeeded = true
    }
}
