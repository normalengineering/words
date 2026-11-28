import Foundation
import zlib

/// gzip and raw-deflate decoding on top of the system zlib.
enum Gzip {
    static let magic: [UInt8] = [0x1F, 0x8B]

    /// Decompresses a gzip file (including multi-member files) into `destination`, returning the
    /// number of bytes written.
    @discardableResult
    static func decompress(
        file source: URL,
        to destination: URL,
        limit: UInt64 = ArchiveLimits.maxExtractedBytes,
        chunkSize: Int = 256 * 1024
    ) throws -> UInt64 {
        let input = try FileHandle.openReadingNoFollow(at: source)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        // Once the output is open, a failure removes it, so a partial file can't pass for a whole
        // one. Registered only now so a destination this call didn't open is never touched.
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: destination) } }
        defer { try? output.close() }

        var stream = z_stream()
        // 15 + 32: auto-detect gzip or zlib headers.
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw DictKitError.decompressionFailed("zlib init")
        }
        defer { inflateEnd(&stream) }

        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var written: UInt64 = 0
        var atMemberEnd = false

        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            if Task.isCancelled { throw DictKitError.cancelled }
            try chunk.withUnsafeBytes { (inBytes: UnsafeRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(mutating: inBytes.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(inBytes.count)
                while true {
                    if atMemberEnd {
                        // Concatenated gzip members are valid; start the next one once there's input
                        // for it, which may only arrive with the next chunk.
                        guard stream.avail_in > 0 else { return }
                        inflateReset(&stream)
                        atMemberEnd = false
                    }
                    let status = outBuffer.withUnsafeMutableBytes { outBytes -> Int32 in
                        stream.next_out = outBytes.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(chunkSize)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0 {
                        let count = UInt64(produced)
                        guard count <= limit - written else { throw DictKitError.archiveTooLarge }
                        written += count
                        try output.write(contentsOf: outBuffer[0 ..< produced])
                    }
                    switch status {
                    case Z_STREAM_END:
                        atMemberEnd = true
                    case Z_OK, Z_BUF_ERROR:
                        // Read the next chunk once this one is used up and zlib has no output left.
                        if stream.avail_in == 0, stream.avail_out > 0 { return }
                        if status == Z_BUF_ERROR, produced == 0 { return }
                    default:
                        throw DictKitError.decompressionFailed("zlib status \(status)")
                    }
                }
            }
        }
        guard atMemberEnd else { throw DictKitError.decompressionFailed("truncated stream") }
        if Task.isCancelled { throw DictKitError.cancelled }
        succeeded = true
        return written
    }

    /// Decompresses a gzip payload held in memory.
    static func decompress(_ data: Data, limit: UInt64 = ArchiveLimits.maxInMemoryBytes) throws -> Data {
        try inflateAll(data, windowBits: 15 + 32, limit: limit)
    }

    /// Inflates one raw-deflate block that may not be the end of its stream (dictzip chunks end in a
    /// full flush, not a final block).
    static func inflateRaw(_ data: Data, expectedSize: Int) throws -> Data {
        try inflateAll(data, windowBits: -15, limit: UInt64(max(expectedSize, 1) * 4), allowsTruncatedStream: true)
    }

    private static func inflateAll(
        _ data: Data,
        windowBits: Int32,
        limit: UInt64,
        allowsTruncatedStream: Bool = false
    ) throws -> Data {
        guard data.count <= Int(uInt.max) else { throw DictKitError.archiveTooLarge }
        var stream = z_stream()
        guard inflateInit2_(&stream, windowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw DictKitError.decompressionFailed("zlib init")
        }
        defer { inflateEnd(&stream) }

        var result = Data()
        let chunkSize = 64 * 1024
        var outBuffer = [UInt8](repeating: 0, count: chunkSize)
        var lastDataType: Int32 = 0

        try data.withUnsafeBytes { (inBytes: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: inBytes.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(inBytes.count)
            while true {
                let status = outBuffer.withUnsafeMutableBytes { outBytes -> Int32 in
                    stream.next_out = outBytes.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_SYNC_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                result.append(contentsOf: outBuffer[0 ..< produced])
                guard UInt64(result.count) <= limit else { throw DictKitError.archiveTooLarge }
                if status == Z_OK { lastDataType = stream.data_type }

                switch status {
                case Z_STREAM_END:
                    if windowBits > 0, stream.avail_in > 0 {
                        inflateReset(&stream)
                        continue
                    }
                    if allowsTruncatedStream, stream.avail_in > 0 {
                        throw DictKitError.decompressionFailed("trailing bytes in deflate chunk")
                    }
                    return
                case Z_OK where stream.avail_in > 0 || produced > 0:
                    break
                case Z_OK, Z_BUF_ERROR:
                    // Dictzip chunks end in a Z_FULL_FLUSH empty stored block (00 00 FF FF) at a
                    // byte-aligned block boundary rather than a final DEFLATE block.
                    let atFullFlush = stream.avail_in == 0
                        && (lastDataType & 128) != 0
                        && (lastDataType & 63) == 0
                        && data.suffix(4) == Data([0x00, 0x00, 0xFF, 0xFF])
                    if allowsTruncatedStream, atFullFlush { return }
                    throw DictKitError.decompressionFailed("truncated stream")
                default:
                    throw DictKitError.decompressionFailed("zlib status \(status)")
                }
            }
        }
        return result
    }
}
