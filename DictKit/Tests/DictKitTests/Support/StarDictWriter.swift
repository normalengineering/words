@testable import DictKit
import Foundation
import zlib

/// Writes StarDict dictionaries for tests, so fixtures are generated instead of committed.
struct StarDictWriter {
    var name = "Test Dictionary"
    var entries: [(word: String, definition: Data)]
    var synonyms: [(word: String, entry: Int)] = []
    var sameTypeSequence: String? = "m"
    var offsetBits = 32
    /// Writes `.dict.dz` with this chunk length when set, plain `.dict` otherwise.
    var dictzipChunkLength: Int?
    var gzipIndex = false
    var extraInfo: [String: String] = [:]

    init(name: String = "Test Dictionary", text entries: [(String, String)]) {
        self.name = name
        self.entries = entries.map { ($0.0, Data($0.1.utf8)) }
    }

    init(name: String = "Test Dictionary", raw entries: [(String, Data)], sameTypeSequence: String?) {
        self.name = name
        self.entries = entries.map { ($0.0, $0.1) }
        self.sameTypeSequence = sameTypeSequence
    }

    @discardableResult
    func write(to folder: URL, baseName: String = "test") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var dict = Data()
        var index = Data()
        for entry in entries {
            index.append(contentsOf: Array(entry.word.utf8) + [0])
            if offsetBits == 64 {
                index.appendBigEndian(UInt64(dict.count))
            } else {
                index.appendBigEndian(UInt32(dict.count))
            }
            index.appendBigEndian(UInt32(entry.definition.count))
            dict.append(entry.definition)
        }

        var info = """
        StarDict's dict ifo file
        version=\(offsetBits == 64 ? "3.0.0" : "2.4.2")
        bookname=\(name)
        wordcount=\(entries.count)
        idxfilesize=\(index.count)
        """
        if offsetBits == 64 { info += "\nidxoffsetbits=64" }
        if let sameTypeSequence { info += "\nsametypesequence=\(sameTypeSequence)" }
        if !synonyms.isEmpty { info += "\nsynwordcount=\(synonyms.count)" }
        for (key, value) in extraInfo.sorted(by: { $0.key < $1.key }) { info += "\n\(key)=\(value)" }
        try Data((info + "\n").utf8).write(to: folder.appending(path: "\(baseName).ifo"))

        if gzipIndex {
            try Self.gzip(index).write(to: folder.appending(path: "\(baseName).idx.gz"))
        } else {
            try index.write(to: folder.appending(path: "\(baseName).idx"))
        }

        if let chunkLength = dictzipChunkLength {
            try Self.dictzip(dict, chunkLength: chunkLength).write(to: folder.appending(path: "\(baseName).dict.dz"))
        } else {
            try dict.write(to: folder.appending(path: "\(baseName).dict"))
        }

        if !synonyms.isEmpty {
            var syn = Data()
            for synonym in synonyms {
                syn.append(contentsOf: Array(synonym.word.utf8) + [0])
                syn.appendBigEndian(UInt32(synonym.entry))
            }
            try syn.write(to: folder.appending(path: "\(baseName).syn"))
        }
        return folder
    }

    /// dictzip: deflate with a full flush every `chunkLength` bytes, chunk sizes in the `RA` field.
    static func dictzip(_ data: Data, chunkLength: Int) -> Data {
        var stream = z_stream()
        deflateInit2_(&stream, 9, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        defer { deflateEnd(&stream) }

        var chunks: [Data] = []
        let bytes = [UInt8](data)
        var start = 0
        repeat {
            let end = min(start + chunkLength, bytes.count)
            var input = Array(bytes[start ..< end])
            let isLast = end == bytes.count
            var output = Data()
            var buffer = [UInt8](repeating: 0, count: chunkLength * 2 + 1024)
            input.withUnsafeMutableBufferPointer { inPointer in
                stream.next_in = inPointer.baseAddress
                stream.avail_in = uInt(inPointer.count)
                repeat {
                    buffer.withUnsafeMutableBufferPointer { outPointer in
                        stream.next_out = outPointer.baseAddress
                        stream.avail_out = uInt(outPointer.count)
                        deflate(&stream, isLast ? Z_FINISH : Z_FULL_FLUSH)
                        output.append(outPointer.baseAddress!, count: outPointer.count - Int(stream.avail_out))
                    }
                } while stream.avail_out == 0
            }
            chunks.append(output)
            start = end
        } while start < bytes.count

        var header = Data([0x1F, 0x8B, 0x08, 0x04, 0, 0, 0, 0, 0x02, 0x03])
        let fieldLength = 6 + 2 * chunks.count
        header.appendLittleEndian(UInt16(4 + fieldLength))
        header.append(contentsOf: [UInt8(ascii: "R"), UInt8(ascii: "A")])
        header.appendLittleEndian(UInt16(fieldLength))
        header.appendLittleEndian(UInt16(1))
        header.appendLittleEndian(UInt16(chunkLength))
        header.appendLittleEndian(UInt16(chunks.count))
        for chunk in chunks { header.appendLittleEndian(UInt16(chunk.count)) }

        var result = header
        for chunk in chunks { result.append(chunk) }
        let crc = bytes.withUnsafeBufferPointer { crc32(0, $0.baseAddress, uInt($0.count)) }
        result.appendLittleEndian(UInt32(crc))
        result.appendLittleEndian(UInt32(truncatingIfNeeded: bytes.count))
        return result
    }

    static func gzip(_ data: Data) -> Data {
        var stream = z_stream()
        deflateInit2_(&stream, 6, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        defer { deflateEnd(&stream) }
        var input = [UInt8](data)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        input.withUnsafeMutableBufferPointer { inPointer in
            stream.next_in = inPointer.baseAddress
            stream.avail_in = uInt(inPointer.count)
            var status: Int32 = Z_OK
            repeat {
                buffer.withUnsafeMutableBufferPointer { outPointer in
                    stream.next_out = outPointer.baseAddress
                    stream.avail_out = uInt(outPointer.count)
                    status = deflate(&stream, Z_FINISH)
                    output.append(outPointer.baseAddress!, count: outPointer.count - Int(stream.avail_out))
                }
            } while status != Z_STREAM_END
        }
        return output
    }

    /// A ustar archive. Paths are written verbatim so tests can include hostile ones.
    static func tar(_ files: [(path: String, data: Data)]) -> Data {
        var archive = Data()
        for file in files {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ string: String, at offset: Int, length: Int) {
                let bytes = Array(string.utf8.prefix(length))
                header.replaceSubrange(offset ..< offset + bytes.count, with: bytes)
            }
            put(file.path, at: 0, length: 100)
            put("0000644", at: 100, length: 8)
            put("0000000", at: 108, length: 8)
            put("0000000", at: 116, length: 8)
            put(String(format: "%011o", file.data.count), at: 124, length: 12)
            put("00000000000", at: 136, length: 12)
            put("        ", at: 148, length: 8)
            header[156] = UInt8(ascii: "0")
            put("ustar", at: 257, length: 6)
            put("00", at: 263, length: 2)
            let checksum = header.reduce(0) { $0 + Int($1) }
            put(String(format: "%06o", checksum) + "\0 ", at: 148, length: 8)
            archive.append(contentsOf: header)
            archive.append(file.data)
            let padding = (512 - file.data.count % 512) % 512
            archive.append(Data(count: padding))
        }
        archive.append(Data(count: 1024))
        return archive
    }

    /// Every file in `folder`, as tar members under `prefix`.
    static func tarFolder(_ folder: URL, prefix: String) throws -> Data {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { (path: "\(prefix)/\($0.lastPathComponent)", data: try Data(contentsOf: $0)) }
        return tar(files)
    }
}

extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

/// A fresh temporary directory, removed when the test's scope ends.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "DictKitTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func appending(_ path: String) -> URL {
        url.appending(path: path)
    }
}
