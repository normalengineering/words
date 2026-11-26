@testable import DictKit
import Foundation
import Testing
import ZIPFoundation

struct ArchiveTests {
    @Test func extractsTarGzWithNestedFolders() throws {
        let directory = try TemporaryDirectory()
        let tar = StarDictWriter.tar([
            (path: "./dict/a.ifo", data: Data("one".utf8)),
            (path: "dict/res/img.png", data: Data("two".utf8)),
        ])
        let archive = directory.appending("dict.tar.gz")
        try StarDictWriter.gzip(tar).write(to: archive)

        let output = directory.appending("out")
        try ArchiveExtractor.extract(archive, into: output, looseFiles: output, scratch: directory.appending("scratch"))
        #expect(try String(contentsOf: output.appending(path: "dict/a.ifo"), encoding: .utf8) == "one")
        #expect(try String(contentsOf: output.appending(path: "dict/res/img.png"), encoding: .utf8) == "two")
    }

    @Test func extractsTarXz() throws {
        let directory = try TemporaryDirectory()
        let tar = StarDictWriter.tar([(path: "x/a.ifo", data: Data(repeating: 65, count: 100_000))])
        let compressed = try (tar as NSData).compressed(using: .lzma) as Data
        #expect(compressed.starts(with: XZ.magic))
        let archive = directory.appending("dict.tar.xz")
        try compressed.write(to: archive)

        let output = directory.appending("out")
        try ArchiveExtractor.extract(archive, into: output, looseFiles: output, scratch: directory.appending("scratch"))
        #expect(try Data(contentsOf: output.appending(path: "x/a.ifo")).count == 100_000)

        // Trailing bytes after a complete XZ stream must fail instead of returning success.
        let trailingArchive = directory.appending("trailing.tar.xz")
        try (compressed + Data([0xDE, 0xAD])).write(to: trailingArchive)
        let trailingOut = directory.appending("trailing-out")
        #expect(throws: DictKitError.decompressionFailed("trailing bytes after xz stream")) {
            try XZ.decompress(file: trailingArchive, to: trailingOut)
        }
        #expect(!FileManager.default.fileExists(atPath: trailingOut.path))
    }

    @Test func extractsZip() throws {
        let directory = try TemporaryDirectory()
        let folder = directory.appending("source/dict")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: folder.appending(path: "a.ifo"))
        let archive = directory.appending("dict.zip")
        try FileManager.default.zipItem(at: folder, to: archive)

        let output = directory.appending("out")
        try ArchiveExtractor.extract(archive, into: output, looseFiles: output, scratch: directory.appending("scratch"))
        #expect(try String(contentsOf: output.appending(path: "dict/a.ifo"), encoding: .utf8) == "hello")
    }

    @Test(arguments: ["../escape.txt", "dict/../../escape.txt"])
    func rejectsPathsOutsideDestination(path: String) throws {
        let directory = try TemporaryDirectory()
        let archive = directory.appending("evil.tar")
        try StarDictWriter.tar([(path: path, data: Data("x".utf8))]).write(to: archive)

        #expect(throws: DictKitError.self) {
            try ArchiveExtractor.extract(archive, into: directory.appending("out"), looseFiles: directory.appending("out"), scratch: directory.appending("scratch"))
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appending("escape.txt").path))
    }

    @Test func rejectsAbsolutePathOutsideDestination() throws {
        let directory = try TemporaryDirectory()
        let absTarget = directory.appending("abs-escape.txt")
        let archive = directory.appending("abs-evil.tar")
        try StarDictWriter.tar([(path: absTarget.path, data: Data("x".utf8))]).write(to: archive)

        #expect(throws: DictKitError.self) {
            try ArchiveExtractor.extract(archive, into: directory.appending("out"), looseFiles: directory.appending("out"), scratch: directory.appending("scratch"))
        }
        #expect(!FileManager.default.fileExists(atPath: absTarget.path))
    }

    @Test func rejectsBzip2WithClearError() throws {
        let directory = try TemporaryDirectory()
        let archive = directory.appending("dict.tar.bz2")
        try Data("BZh91AY&SY".utf8).write(to: archive)
        #expect(throws: DictKitError.unsupportedArchive("bzip2")) {
            try ArchiveExtractor.extract(archive, into: directory.appending("out"), looseFiles: directory.appending("out"), scratch: directory.appending("scratch"))
        }
    }

    @Test func gzipRoundTripsMultipleMembers() throws {
        let joined = StarDictWriter.gzip(Data("hello ".utf8)) + StarDictWriter.gzip(Data("world".utf8))
        #expect(try Gzip.decompress(joined) == Data("hello world".utf8))
    }

    @Test func gzipFileDecodesEveryMemberWhateverTheReadSize() throws {
        let directory = try TemporaryDirectory()
        let first = StarDictWriter.gzip(Data("hello ".utf8))
        let source = directory.appending("joined.gz")
        try (first + StarDictWriter.gzip(Data(repeating: 120, count: 5000))).write(to: source)

        // A read that ends exactly where the first member ends, and output much bigger than a read.
        for chunkSize in [first.count, 7, 1 << 16] {
            let output = directory.appending("out-\(chunkSize)")
            try Gzip.decompress(file: source, to: output, chunkSize: chunkSize)
            #expect(try Data(contentsOf: output) == Data("hello ".utf8) + Data(repeating: 120, count: 5000), "chunk size \(chunkSize)")
        }
    }

    @Test func gzipRejectsTruncatedStreams() throws {
        let compressed = StarDictWriter.gzip(Data((0 ..< 20000).map { UInt8($0 % 251) }))
        let truncated = compressed.prefix(compressed.count - 12)
        #expect(throws: DictKitError.decompressionFailed("truncated stream")) { try Gzip.decompress(truncated) }

        let directory = try TemporaryDirectory()
        let source = directory.appending("truncated.gz")
        try truncated.write(to: source)
        let output = directory.appending("out")
        #expect(throws: DictKitError.decompressionFailed("truncated stream")) {
            try Gzip.decompress(file: source, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path), "No partial output is left behind")
    }

    @Test func failedDecompressionLeavesAnExistingDestinationAlone() throws {
        let directory = try TemporaryDirectory()
        let source = directory.appending("data.gz")
        try StarDictWriter.gzip(Data("hello".utf8)).write(to: source)
        let existing = directory.appending("existing")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: existing.appending(path: "file"))

        #expect(throws: (any Error).self) { try Gzip.decompress(file: source, to: existing) }
        #expect(FileManager.default.fileExists(atPath: existing.appending(path: "file").path))
    }

    @Test func dictzipHeaderAndRandomAccessReads() throws {
        let payload = Data((0 ..< 1000).map { UInt8(($0 * 37 + 13) % 251) })
        let dictzip = StarDictWriter.dictzip(payload, chunkLength: 300)
        let header = try #require(try DictzipReader.parseHeader(dictzip))
        #expect(header.chunkLength == 300)
        #expect(header.chunkOffsets.count == 5)
        #expect(try DictzipReader.parseHeader(StarDictWriter.gzip(payload)) == nil)

        let directory = try TemporaryDirectory()
        let file = directory.appending("sample.dict.dz")
        try dictzip.write(to: file)
        let reader = try #require(try DictzipReader(url: file))
        #expect(try reader.read(offset: 250, size: 120) == payload.subdata(in: 250 ..< 370))
        #expect(try reader.read(offset: 920, size: 80) == payload.subdata(in: 920 ..< 1000))
        #expect(try reader.read(offset: 0, size: 0).isEmpty)
        #expect(throws: DictKitError.self) { _ = try reader.read(offset: 0, size: -1) }
    }

    @Test func rejectsCombiningMarkAndNulPathTraversal() throws {
        let directory = try TemporaryDirectory()
        for hostile in ["..\u{002F}\u{0301}/escape.txt", "/\u{0301}etc/escape.txt", "dict/a\0b.ifo"] {
            #expect(throws: DictKitError.self) {
                _ = try ArchiveExtractor.safeDestination(for: hostile, in: directory.url)
            }
        }
    }

    @Test func zipSkipsRootDirectoryMarker() throws {
        let directory = try TemporaryDirectory()
        let archiveURL = directory.appending("root.zip")
        let archive = try Archive(url: archiveURL, accessMode: .create)
        try archive.addEntry(with: "./", type: .directory, uncompressedSize: Int64(0), provider: { _, _ in Data() })
        let payload = Data("ok".utf8)
        try archive.addEntry(with: "./dict/a.ifo", type: .file, uncompressedSize: Int64(payload.count), compressionMethod: .deflate) { position, size in
            payload.subdata(in: Int(position) ..< Int(position) + size)
        }

        let output = directory.appending("out")
        try ArchiveExtractor.extract(archiveURL, into: output, looseFiles: output, scratch: directory.appending("scratch"))
        #expect(try String(contentsOf: output.appending(path: "dict/a.ifo"), encoding: .utf8) == "ok")

        // An empty ZIP starts with EOCD (50 4B 05 06) and is recognized as .zip, not copied as a loose file.
        let emptyZipURL = directory.appending("empty.zip")
        _ = try Archive(url: emptyZipURL, accessMode: .create)
        #expect(try ArchiveExtractor.kind(of: emptyZipURL) == .zip)
        let emptyOut = directory.appending("empty-out")
        let emptyLoose = directory.appending("empty-loose")
        try ArchiveExtractor.extract(emptyZipURL, into: emptyOut, looseFiles: emptyLoose, scratch: directory.appending("empty-s"))
        #expect(!FileManager.default.fileExists(atPath: emptyLoose.appending(path: "empty.zip").path))
    }

    @Test func zipEnforcesDecodedByteBudgetAndVerifiesCRC() throws {
        let directory = try TemporaryDirectory()
        let archiveURL = directory.appending("payload.zip")
        let payload = Data(repeating: 65, count: 4096)
        do {
            let archive = try Archive(url: archiveURL, accessMode: .create)
            try archive.addEntry(with: "dict/a.ifo", type: .file, uncompressedSize: Int64(payload.count), compressionMethod: .deflate) { position, size in
                payload.subdata(in: Int(position) ..< Int(position) + size)
            }
        }

        // Patch uncompressedSize in both local header and central directory to 4 bytes so the
        // metadata preflight passes while actual DEFLATE output still exceeds the 512-byte limit.
        var lying = try Data(contentsOf: archiveURL)
        let fourBytes = Data([4, 0, 0, 0])
        let localSig = Data([0x50, 0x4B, 0x03, 0x04])
        let cdSig = Data([0x50, 0x4B, 0x01, 0x02])
        let localPos = try #require(lying.range(of: localSig)).lowerBound
        let cdPos = try #require(lying.range(of: cdSig)).lowerBound
        lying.replaceSubrange(localPos + 22 ..< localPos + 26, with: fourBytes)
        lying.replaceSubrange(cdPos + 24 ..< cdPos + 28, with: fourBytes)
        let lyingURL = directory.appending("lying.zip")
        try lying.write(to: lyingURL)

        let limitOut = directory.appending("limit-out")
        #expect(throws: DictKitError.archiveTooLarge) {
            try ArchiveExtractor.extract(lyingURL, into: limitOut, looseFiles: limitOut, scratch: directory.appending("s1"), limit: 512)
        }
        #expect(!FileManager.default.fileExists(atPath: limitOut.appending(path: "dict/a.ifo").path))

        // Even when total decoded bytes fit inside the budget, a lying uncompressedSize fails.
        let mismatchOut = directory.appending("mismatch-out")
        #expect(throws: DictKitError.malformed("zip entry size mismatch")) {
            try ArchiveExtractor.extract(lyingURL, into: mismatchOut, looseFiles: mismatchOut, scratch: directory.appending("s1b"))
        }
        #expect(!FileManager.default.fileExists(atPath: mismatchOut.appending(path: "dict/a.ifo").path))

        // Duplicate entry path refuses to clobber the first file.
        let dupURL = directory.appending("dup.zip")
        do {
            let dupArchive = try Archive(url: dupURL, accessMode: .create)
            let first = Data("first".utf8)
            let second = Data("second".utf8)
            try dupArchive.addEntry(with: "dict/a.ifo", type: .file, uncompressedSize: Int64(first.count), compressionMethod: .deflate) { pos, size in
                first.subdata(in: Int(pos) ..< Int(pos) + size)
            }
            try dupArchive.addEntry(with: "dict/a.ifo", type: .file, uncompressedSize: Int64(second.count), compressionMethod: .deflate) { pos, size in
                second.subdata(in: Int(pos) ..< Int(pos) + size)
            }
        }
        let dupOut = directory.appending("dup-out")
        #expect(throws: DictKitError.malformed("duplicate archive entry")) {
            try ArchiveExtractor.extract(dupURL, into: dupOut, looseFiles: dupOut, scratch: directory.appending("s1c"))
        }
        #expect(try String(contentsOf: dupOut.appending(path: "dict/a.ifo"), encoding: .utf8) == "first")

        // Corrupt the stored CRC32 in central directory + local header to verify mismatch rejection.
        var badCRC = try Data(contentsOf: archiveURL)
        badCRC[localPos + 14] ^= 0xFF
        badCRC[cdPos + 16] ^= 0xFF
        let badCRCURL = directory.appending("badcrc.zip")
        try badCRC.write(to: badCRCURL)

        let crcOut = directory.appending("crc-out")
        #expect(throws: DictKitError.checksumMismatch) {
            try ArchiveExtractor.extract(badCRCURL, into: crcOut, looseFiles: crcOut, scratch: directory.appending("s2"))
        }
        #expect(!FileManager.default.fileExists(atPath: crcOut.appending(path: "dict/a.ifo").path))
    }

    @Test func tarRejectsInvalidChecksumNegativeSizeOverflowAndTruncation() throws {
        let directory = try TemporaryDirectory()

        // Corrupt header checksum must be rejected even through ArchiveExtractor.extract.
        var badSum = StarDictWriter.tar([(path: "a.ifo", data: Data("ok".utf8))])
        badSum[0] = UInt8(ascii: "b")
        let badSumURL = directory.appending("badsum.tar")
        try badSum.write(to: badSumURL)
        #expect(throws: DictKitError.malformed("invalid tar checksum")) {
            try ArchiveExtractor.extract(badSumURL, into: directory.appending("o1"), looseFiles: directory.appending("o1-loose"), scratch: directory.appending("o1-s"))
        }

        // Negative octal size should throw, not trap.
        let negHeader = makeTarHeader(name: "a.ifo", sizeField: Data("-0000000001\0".utf8))
        let negURL = directory.appending("neg.tar")
        try (negHeader + Data(count: 1024)).write(to: negURL)
        #expect(throws: DictKitError.self) {
            try TarReader.extract(negURL, into: directory.appending("o2"))
        }

        // Trailing non-space garbage in an octal size field is rejected.
        let garbageOctal = makeTarHeader(name: "a.ifo", sizeField: Data("00012 abc  \0".utf8))
        let garbageURL = directory.appending("garbage-octal.tar")
        try (garbageOctal + Data(count: 1024)).write(to: garbageURL)
        #expect(throws: DictKitError.malformed("tar size")) {
            try TarReader.extract(garbageURL, into: directory.appending("o2b"))
        }

        // Regular file with root-only path is rejected, while root-only directory markers (".//") are skipped.
        let rootFile = makeTarHeader(name: "./", size: 0, typeFlag: UInt8(ascii: "0")) + Data(count: 1024)
        let rootFileURL = directory.appending("rootfile.tar")
        try rootFile.write(to: rootFileURL)
        #expect(throws: DictKitError.unsafeArchivePath("./")) {
            try TarReader.extract(rootFileURL, into: directory.appending("o2c"))
        }

        let rootDirTar = makeTarHeader(name: ".//", size: 0, typeFlag: UInt8(ascii: "5"))
            + StarDictWriter.tar([(path: "./dict/a.ifo", data: Data("ok".utf8))])
        let rootDirURL = directory.appending("rootdir.tar")
        try rootDirTar.write(to: rootDirURL)
        let rootDirOut = directory.appending("o2d")
        try TarReader.extract(rootDirURL, into: rootDirOut)
        #expect(try String(contentsOf: rootDirOut.appending(path: "dict/a.ifo"), encoding: .utf8) == "ok")

        // Base-256 size exceeding extraction budget throws archiveTooLarge without trapping.
        let hugeField = Data([0x80, 0x00, 0x00, 0x00, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        let hugeHeader = makeTarHeader(name: "a.ifo", sizeField: hugeField)
        let hugeURL = directory.appending("huge.tar")
        try (hugeHeader + Data(count: 1024)).write(to: hugeURL)
        #expect(throws: DictKitError.archiveTooLarge) {
            try TarReader.extract(hugeURL, into: directory.appending("o3"))
        }

        // Size near UInt64.max on a directory entry bypasses the file budget and exercises paddedSize overflow.
        let overflowField = Data([0x80, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF5])
        let overflowHeader = makeTarHeader(name: "dir", sizeField: overflowField, typeFlag: UInt8(ascii: "5"))
        let overflowURL = directory.appending("overflow.tar")
        try (overflowHeader + Data(count: 1024)).write(to: overflowURL)
        #expect(throws: DictKitError.malformed("tar size overflow")) {
            try TarReader.extract(overflowURL, into: directory.appending("o3b"))
        }

        // Dangling local PAX extension header (even with only ignored keys) followed by EOF fails.
        let ignoredPAX = paxRecord("mtime", "1700000000")
        let danglingPAX = makeTarHeader(name: "pax", size: ignoredPAX.count, typeFlag: UInt8(ascii: "x"))
            + pad512(ignoredPAX)
            + Data(count: 1024)
        let danglingURL = directory.appending("dangling.tar")
        try danglingPAX.write(to: danglingURL)
        #expect(throws: DictKitError.malformed("dangling tar extension header")) {
            try TarReader.extract(danglingURL, into: directory.appending("o3c"))
        }

        // Trailing partial header after a valid entry.
        var truncated = StarDictWriter.tar([(path: "a.ifo", data: Data("ok".utf8))])
        truncated = truncated.prefix(1024) + Data(repeating: 1, count: 100)
        let truncURL = directory.appending("trunc.tar")
        try truncated.write(to: truncURL)
        #expect(throws: DictKitError.self) {
            try TarReader.extract(truncURL, into: directory.appending("o4"))
        }
    }

    @Test func tarHandlesOldGnuHeaderPAXOverridesAndGlobalPAX() throws {
        let directory = try TemporaryDirectory()

        // Old GNU tar magic ("ustar  \0") with non-empty atime bytes at offset 345 must not be
        // treated as a POSIX ustar path prefix.
        let gnuPayload = Data("hello".utf8)
        let gnuHeader = makeTarHeader(
            name: "words.ifo",
            size: gnuPayload.count,
            magic: Data("ustar  \0".utf8),
            extraAt345: Data("14000000000\0".utf8)
        )
        let gnuTar = gnuHeader + gnuPayload + Data(count: 512 - gnuPayload.count) + Data(count: 1024)
        let gnuURL = directory.appending("gnu.tar")
        try gnuTar.write(to: gnuURL)
        let gnuOut = directory.appending("gnu-out")
        try TarReader.extract(gnuURL, into: gnuOut)
        #expect(try String(contentsOf: gnuOut.appending(path: "words.ifo"), encoding: .utf8) == "hello")

        // Local PAX header with repeated-path override and size override over a non-octal physical
        // size field, plus a second member whose effective PAX path contains a newline.
        let paxBody = Data("hello pax size override!".utf8)
        let paxRecords = paxRecord("path", "first/a.ifo")
            + paxRecord("path", "dir/final.ifo")
            + paxRecord("size", "\(paxBody.count)")
        let paxHeader = makeTarHeader(name: "pax", size: paxRecords.count, typeFlag: UInt8(ascii: "x"))
        let fileHeader = makeTarHeader(name: "ignored", sizeField: Data("placeholder\0".utf8), typeFlag: UInt8(ascii: "0"))
        let newlineBody = Data("newline path".utf8)
        let newlinePAX = paxRecord("path", "dir/a\nb.ifo")
        let newlinePAXHeader = makeTarHeader(name: "pax2", size: newlinePAX.count, typeFlag: UInt8(ascii: "x"))
        let newlineFileHeader = makeTarHeader(name: "ignored2", size: newlineBody.count, typeFlag: UInt8(ascii: "0"))
        let paxTar = paxHeader + pad512(paxRecords) + fileHeader + pad512(paxBody)
            + newlinePAXHeader + pad512(newlinePAX) + newlineFileHeader + pad512(newlineBody)
            + Data(count: 1024)
        let paxURL = directory.appending("pax.tar")
        try paxTar.write(to: paxURL)
        let paxOut = directory.appending("pax-out")
        try TarReader.extract(paxURL, into: paxOut)
        #expect(try String(contentsOf: paxOut.appending(path: "dir/final.ifo"), encoding: .utf8) == "hello pax size override!")
        #expect(try String(contentsOf: paxOut.appending(path: "dir/a\nb.ifo"), encoding: .utf8) == "newline path")

        // GNU PAX sparse members and legacy GNU 'S' sparse headers are both rejected.
        let sparsePAX = paxRecord("GNU.sparse.major", "1") + paxRecord("GNU.sparse.minor", "0")
        let sparseTar = makeTarHeader(name: "sparse-pax", size: sparsePAX.count, typeFlag: UInt8(ascii: "x"))
            + pad512(sparsePAX)
            + makeTarHeader(name: "sparse.dict", size: 0, typeFlag: UInt8(ascii: "0"))
            + Data(count: 1024)
        let sparseURL = directory.appending("sparse.tar")
        try sparseTar.write(to: sparseURL)
        #expect(throws: DictKitError.unsupportedArchive("GNU sparse tar")) {
            try TarReader.extract(sparseURL, into: directory.appending("sparse-out"))
        }

        let oldSparseTar = makeTarHeader(name: "old-sparse.dict", size: 0, typeFlag: UInt8(ascii: "S"))
            + Data(count: 1024)
        let oldSparseURL = directory.appending("old-sparse.tar")
        try oldSparseTar.write(to: oldSparseURL)
        #expect(throws: DictKitError.unsupportedArchive("GNU sparse tar")) {
            try TarReader.extract(oldSparseURL, into: directory.appending("old-sparse-out"))
        }

        // Framed PAX records lacking '=' or with an empty key are rejected.
        for badBody in ["8 bogus\n", "7 =val\n"] {
            let payload = Data(badBody.utf8)
            let badPAX = makeTarHeader(name: "bad-pax", size: payload.count, typeFlag: UInt8(ascii: "x"))
                + pad512(payload)
                + makeTarHeader(name: "a.ifo", size: 0, typeFlag: UInt8(ascii: "0"))
                + Data(count: 1024)
            let badPAXURL = directory.appending("bad-pax-\(badBody.count).tar")
            try badPAX.write(to: badPAXURL)
            #expect(throws: DictKitError.malformed("invalid PAX record")) {
                try TarReader.extract(badPAXURL, into: directory.appending("bad-pax-out-\(badBody.count)"))
            }
        }

        // Benign global PAX comment passes; global PAX path override is rejected.
        let benignG = paxRecord("comment", "commit-sha")
        let benignTar = makeTarHeader(name: "g", size: benignG.count, typeFlag: UInt8(ascii: "g"))
            + pad512(benignG)
            + StarDictWriter.tar([(path: "ok.ifo", data: Data("yes".utf8))])
        let benignURL = directory.appending("benign-g.tar")
        try benignTar.write(to: benignURL)
        let benignOut = directory.appending("benign-out")
        try TarReader.extract(benignURL, into: benignOut)
        #expect(try String(contentsOf: benignOut.appending(path: "ok.ifo"), encoding: .utf8) == "yes")

        let hostileG = paxRecord("path", "override.ifo")
        let hostileTar = makeTarHeader(name: "g", size: hostileG.count, typeFlag: UInt8(ascii: "g"))
            + pad512(hostileG)
            + Data(count: 1024)
        let hostileURL = directory.appending("hostile-g.tar")
        try hostileTar.write(to: hostileURL)
        #expect(throws: DictKitError.self) {
            try TarReader.extract(hostileURL, into: directory.appending("hostile-out"))
        }
    }

    @Test func dictzipAndPlainReadersValidateMalformedInputs() throws {
        // RA subfield claiming more chunk sizes than fit in fieldLength.
        var badRA = Data([0x1F, 0x8B, 0x08, 0x04, 0, 0, 0, 0, 0x02, 0x03])
        badRA.appendLittleEndian(UInt16(12)) // XLEN = 12
        badRA.append(contentsOf: [UInt8(ascii: "R"), UInt8(ascii: "A")])
        badRA.appendLittleEndian(UInt16(8)) // subfield length = 8 (room for 1 chunk, not 5)
        badRA.appendLittleEndian(UInt16(1)) // version
        badRA.appendLittleEndian(UInt16(300)) // chunkLength
        badRA.appendLittleEndian(UInt16(5)) // chunkCount = 5 (needs 10 bytes, only 2 left)
        badRA.appendLittleEndian(UInt16(10))
        badRA.append(Data(count: 16))
        #expect(throws: DictKitError.self) { _ = try DictzipReader.parseHeader(badRA) }

        // PlainFileReader rejects negative size and short read after external truncation.
        let directory = try TemporaryDirectory()
        let plainURL = directory.appending("plain.dict")
        try Data("abcdef".utf8).write(to: plainURL)
        let plain = try PlainFileReader(url: plainURL)
        #expect(throws: DictKitError.self) { _ = try plain.read(offset: 0, size: -1) }
        #expect(try plain.read(offset: 2, size: 0).isEmpty)
        try Data("ab".utf8).write(to: plainURL)
        #expect(throws: DictKitError.self) { _ = try plain.read(offset: 0, size: 6) }

        // Truncated dictzip file (missing gzip trailer) fails immediately on open.
        let payload = Data((0 ..< 700).map { UInt8($0 % 251) })
        let full = StarDictWriter.dictzip(payload, chunkLength: 300)
        let truncURL = directory.appending("trunc.dict.dz")
        try full.prefix(full.count - 4).write(to: truncURL)
        #expect(throws: DictKitError.malformed("truncated dictzip file")) {
            _ = try DictzipReader(url: truncURL)
        }

        // Raw-deflate chunk truncated before its full-flush marker is rejected.
        let header = try #require(try DictzipReader.parseHeader(full))
        let firstChunk = full.subdata(in: Int(header.chunkOffsets[0]) ..< Int(header.chunkOffsets[1]))
        #expect(throws: DictKitError.decompressionFailed("truncated stream")) {
            _ = try Gzip.inflateRaw(firstChunk.prefix(firstChunk.count - 3), expectedSize: 300)
        }
    }

    @Test func byteReaderCStringHandlesBoundaryMaxLengths() throws {
        let bytes = Data("hi\0".utf8)
        let word = try bytes.withUnsafeBytes { raw -> String in
            var reader = ByteReader(raw)
            return try reader.readCString(maxLength: .max)
        }
        #expect(word == "hi")

        let empty = Data([0])
        let emptyWord = try empty.withUnsafeBytes { raw -> String in
            var reader = ByteReader(raw)
            return try reader.readCString(maxLength: 0)
        }
        #expect(emptyWord == "")

        #expect(throws: DictKitError.self) {
            try bytes.withUnsafeBytes { raw in
                var reader = ByteReader(raw)
                _ = try reader.readCString(maxLength: 0)
            }
        }
    }

    private func makeTarHeader(
        name: String,
        size: Int = 0,
        sizeField: Data? = nil,
        typeFlag: UInt8 = UInt8(ascii: "0"),
        magic: Data = Data("ustar\000".utf8),
        extraAt345: Data? = nil
    ) -> Data {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ data: Data, at offset: Int) {
            header.replaceSubrange(offset ..< offset + data.count, with: data)
        }
        put(Data(name.utf8), at: 0)
        put(Data("0000644\0".utf8), at: 100)
        put(Data("0000000\0".utf8), at: 108)
        put(Data("0000000\0".utf8), at: 116)
        put(sizeField ?? Data(String(format: "%011o\0", size).utf8), at: 124)
        put(Data("00000000000\0".utf8), at: 136)
        put(Data("        ".utf8), at: 148)
        header[156] = typeFlag
        put(magic, at: 257)
        if let extraAt345 { put(extraAt345, at: 345) }
        let checksum = header.reduce(0) { $0 + Int($1) }
        put(Data((String(format: "%06o", checksum) + "\0 ").utf8), at: 148)
        return Data(header)
    }

    private func paxRecord(_ key: String, _ value: String) -> Data {
        let body = " \(key)=\(value)\n"
        var length = body.utf8.count + 1
        while "\(length)".utf8.count + body.utf8.count != length {
            length = "\(length)".utf8.count + body.utf8.count
        }
        return Data("\(length)\(body)".utf8)
    }

    private func pad512(_ data: Data) -> Data {
        let padding = (512 - data.count % 512) % 512
        return data + Data(count: padding)
    }
}
