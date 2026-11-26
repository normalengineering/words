import Foundation

/// Random access into `.dict` data, either plain or dictzip-compressed (gzip with an `RA` chunk
/// table in the header, so any range can be read by inflating only the chunks it covers).
protocol RandomAccessReader: AnyObject {
    func read(offset: UInt64, size: Int) throws -> Data
}

final class PlainFileReader: RandomAccessReader {
    private let handle: FileHandle
    private let length: UInt64

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        length = try handle.seekToEnd()
    }

    deinit { try? handle.close() }

    func read(offset: UInt64, size: Int) throws -> Data {
        guard size >= 0 else { throw DictKitError.malformed("negative entry size") }
        guard offset <= length, UInt64(size) <= length - offset else {
            throw DictKitError.malformed("entry outside dictionary data")
        }
        if size == 0 { return Data() }
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: size) ?? Data()
        guard data.count == size else {
            throw DictKitError.malformed("truncated dictionary data")
        }
        return data
    }
}

final class DictzipReader: RandomAccessReader {
    struct Header: Equatable {
        var chunkLength: Int
        /// File offset of each compressed chunk, plus one trailing offset marking the end.
        var chunkOffsets: [UInt64]
    }

    private let handle: FileHandle
    private let header: Header
    private var cache: [Int: Data] = [:]
    private var cacheOrder: [Int] = []
    private let cacheLimit = 16

    /// Returns nil when the file is a gzip file without a dictzip chunk table.
    init?(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        var keepOpen = false
        defer { if !keepOpen { try? handle.close() } }
        let prefix = try handle.read(upToCount: 200 * 1024) ?? Data()
        guard let header = try Self.parseHeader(prefix) else { return nil }
        let fileLength = try handle.seekToEnd()
        guard let lastOffset = header.chunkOffsets.last,
              lastOffset <= fileLength,
              fileLength - lastOffset >= 8
        else {
            throw DictKitError.malformed("truncated dictzip file")
        }
        self.handle = handle
        self.header = header
        keepOpen = true
    }

    deinit { try? handle.close() }

    func read(offset: UInt64, size: Int) throws -> Data {
        guard size >= 0 else { throw DictKitError.malformed("negative entry size") }
        guard size > 0 else { return Data() }
        guard offset <= UInt64.max - UInt64(size) else { throw DictKitError.malformed("entry outside dictionary data") }
        let chunkLength = UInt64(header.chunkLength)
        // Bounds-check while still unsigned: narrowing a huge chunk index to Int would trap.
        let lastChunk = (offset + UInt64(size) - 1) / chunkLength
        guard lastChunk < UInt64(header.chunkOffsets.count - 1) else {
            throw DictKitError.malformed("entry outside dictionary data")
        }
        let first = Int(offset / chunkLength)
        let last = Int(lastChunk)

        var data = Data()
        for index in first ... last {
            data.append(try chunk(at: index))
        }
        let start = Int(offset - UInt64(first) * chunkLength)
        guard start + size <= data.count else { throw DictKitError.malformed("entry outside dictionary data") }
        return data.subdata(in: start ..< start + size)
    }

    private func chunk(at index: Int) throws -> Data {
        if let cached = cache[index] { return cached }
        let start = header.chunkOffsets[index]
        let end = header.chunkOffsets[index + 1]
        let compressedSize = Int(end - start)
        try handle.seek(toOffset: start)
        let compressed = try handle.read(upToCount: compressedSize) ?? Data()
        guard compressed.count == compressedSize else {
            throw DictKitError.malformed("truncated dictzip chunk")
        }
        let inflated = try Gzip.inflateRaw(compressed, expectedSize: header.chunkLength)
        let isLastChunk = index == header.chunkOffsets.count - 2
        if isLastChunk {
            guard inflated.count <= header.chunkLength else {
                throw DictKitError.malformed("dictzip chunk exceeds declared length")
            }
        } else {
            guard inflated.count == header.chunkLength else {
                throw DictKitError.malformed("dictzip chunk length mismatch")
            }
        }

        cache[index] = inflated
        cacheOrder.append(index)
        if cacheOrder.count > cacheLimit {
            cache[cacheOrder.removeFirst()] = nil
        }
        return inflated
    }

    static func parseHeader(_ data: Data) throws -> Header? {
        try data.withUnsafeBytes { bytes -> Header? in
            var reader = ByteReader(bytes)
            guard try reader.readUInt8() == 0x1F, try reader.readUInt8() == 0x8B, try reader.readUInt8() == 8 else {
                throw DictKitError.malformed("not a gzip file")
            }
            let flags = try reader.readUInt8()
            _ = try reader.readBytes(6) // mtime, xfl, os
            guard flags & 0x04 != 0 else { return nil } // FEXTRA

            let extraLength = Int(try reader.readUInt16LE())
            guard extraLength <= reader.remaining else {
                throw DictKitError.malformed("truncated gzip extra field")
            }
            let extraEnd = reader.position + extraLength
            var header: Header?
            while reader.position < extraEnd {
                guard extraEnd - reader.position >= 4 else {
                    throw DictKitError.malformed("truncated gzip extra subfield")
                }
                let si1 = try reader.readUInt8()
                let si2 = try reader.readUInt8()
                let fieldLength = Int(try reader.readUInt16LE())
                guard fieldLength <= extraEnd - reader.position else {
                    throw DictKitError.malformed("gzip extra subfield exceeds extra section")
                }
                let fieldEnd = reader.position + fieldLength
                if si1 == UInt8(ascii: "R"), si2 == UInt8(ascii: "A") {
                    guard fieldLength >= 6 else {
                        throw DictKitError.malformed("truncated dictzip RA subfield")
                    }
                    let version = try reader.readUInt16LE()
                    guard version == 1 else {
                        throw DictKitError.malformed("unsupported dictzip version \(version)")
                    }
                    let chunkLength = Int(try reader.readUInt16LE())
                    let chunkCount = Int(try reader.readUInt16LE())
                    guard chunkLength > 0 else { throw DictKitError.malformed("dictzip chunk length") }
                    guard chunkCount * 2 <= fieldLength - 6 else {
                        throw DictKitError.malformed("dictzip RA chunk table exceeds subfield")
                    }
                    var sizes: [Int] = []
                    sizes.reserveCapacity(chunkCount)
                    for _ in 0 ..< chunkCount {
                        sizes.append(Int(try reader.readUInt16LE()))
                    }
                    header = Header(chunkLength: chunkLength, chunkOffsets: sizes.map(UInt64.init))
                }
                if reader.position < fieldEnd {
                    _ = try reader.readBytes(fieldEnd - reader.position)
                }
            }
            guard var header else { return nil }

            if flags & 0x08 != 0 { _ = try reader.readCString(maxLength: 65536) } // FNAME
            if flags & 0x10 != 0 { _ = try reader.readCString(maxLength: 65536) } // FCOMMENT
            if flags & 0x02 != 0 { _ = try reader.readBytes(2) } // FHCRC

            var offset = UInt64(reader.position)
            var offsets: [UInt64] = [offset]
            offsets.reserveCapacity(header.chunkOffsets.count + 1)
            for size in header.chunkOffsets {
                offset += size
                offsets.append(offset)
            }
            header.chunkOffsets = offsets
            return header
        }
    }
}

extension ByteReader {
    mutating func readUInt16LE() throws -> UInt16 {
        let low = try readUInt8()
        let high = try readUInt8()
        return UInt16(high) << 8 | UInt16(low)
    }
}
