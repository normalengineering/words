import Compression
import Foundation

/// xz decoding through Apple's Compression framework, whose LZMA decoder reads the xz container.
enum XZ {
    static let magic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]

    @discardableResult
    static func decompress(file source: URL, to destination: URL, limit: UInt64 = ArchiveLimits.maxExtractedBytes) throws -> UInt64 {
        let input = try FileHandle.openReadingNoFollow(at: source)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        // Once the output is open, a failure removes it, so a partial file can't pass for a whole
        // one. Registered only now so a destination this call didn't open is never touched.
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: destination) } }
        defer { try? output.close() }

        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        guard compression_stream_init(streamPointer, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else {
            throw DictKitError.decompressionFailed("xz init")
        }
        defer { compression_stream_destroy(streamPointer) }

        let chunkSize = 256 * 1024
        let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outBuffer.deallocate() }
        var written: UInt64 = 0

        var inputFinished = false
        while true {
            if Task.isCancelled { throw DictKitError.cancelled }
            let chunk = inputFinished ? Data() : (try input.read(upToCount: chunkSize) ?? Data())
            if chunk.isEmpty { inputFinished = true }

            let status: compression_status = try chunk.withUnsafeBytes { (inBytes: UnsafeRawBufferPointer) in
                streamPointer.pointee.src_ptr = inBytes.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(outBuffer)
                streamPointer.pointee.src_size = inBytes.count
                var status = COMPRESSION_STATUS_OK
                repeat {
                    streamPointer.pointee.dst_ptr = outBuffer
                    streamPointer.pointee.dst_size = chunkSize
                    let flags = inputFinished ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    status = compression_stream_process(streamPointer, flags)
                    let produced = chunkSize - streamPointer.pointee.dst_size
                    if produced > 0 {
                        let count = UInt64(produced)
                        guard count <= limit - written else { throw DictKitError.archiveTooLarge }
                        written += count
                        try output.write(contentsOf: Data(bytes: outBuffer, count: produced))
                    }
                    guard status != COMPRESSION_STATUS_ERROR else { throw DictKitError.decompressionFailed("xz data") }
                } while status == COMPRESSION_STATUS_OK
                    && (streamPointer.pointee.src_size > 0 || streamPointer.pointee.dst_size == 0)
                return status
            }

            if status == COMPRESSION_STATUS_END {
                let hasTrailing = try streamPointer.pointee.src_size > 0
                    || (!inputFinished && input.read(upToCount: 1)?.isEmpty == false)
                guard !hasTrailing else {
                    throw DictKitError.decompressionFailed("trailing bytes after xz stream")
                }
                if Task.isCancelled { throw DictKitError.cancelled }
                succeeded = true
                return written
            }
            if inputFinished { throw DictKitError.decompressionFailed("truncated xz stream") }
        }
    }
}
