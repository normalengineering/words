import Foundation

/// Bounds-checked big-endian reads over untrusted bytes. Every read throws instead of trapping.
struct ByteReader {
    private let bytes: UnsafeRawBufferPointer
    private(set) var position: Int = 0

    init(_ bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
    }

    var isAtEnd: Bool { position >= bytes.count }
    var remaining: Int { bytes.count - position }

    mutating func readUInt8() throws -> UInt8 {
        guard position < bytes.count else { throw DictKitError.malformed("unexpected end of data") }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func readUInt32() throws -> UInt32 {
        try readInteger(byteCount: 4)
    }

    mutating func readUInt64() throws -> UInt64 {
        try readInteger(byteCount: 8)
    }

    /// Reads a NUL-terminated UTF-8 string and skips the terminator.
    mutating func readCString(maxLength: Int = 4096) throws -> String {
        guard maxLength >= 0 else { throw DictKitError.malformed("invalid string length") }
        let start = position
        let maxSpan = maxLength < Int.max ? maxLength + 1 : Int.max
        let limit = start + min(remaining, maxSpan)
        var end = start
        while end < limit, bytes[end] != 0 {
            end += 1
        }
        guard end < limit else { throw DictKitError.malformed("unterminated string") }
        position = end + 1
        return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start ..< end]), as: UTF8.self)
    }

    /// Reads bytes up to a NUL terminator (skipping it), or to the end of the data if none exists.
    mutating func readBytesToTerminatorOrEnd() -> Data {
        let start = position
        var end = start
        while end < bytes.count, bytes[end] != 0 {
            end += 1
        }
        position = min(end + 1, bytes.count)
        return Data(UnsafeRawBufferPointer(rebasing: bytes[start ..< end]))
    }

    /// Reads a NUL-terminated string, or to the end of the data when there is no terminator.
    mutating func readStringToTerminatorOrEnd() -> String {
        String(decoding: readBytesToTerminatorOrEnd(), as: UTF8.self)
    }

    mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining else { throw DictKitError.malformed("length exceeds data") }
        defer { position += count }
        return Data(UnsafeRawBufferPointer(rebasing: bytes[position ..< position + count]))
    }

    mutating func readRemaining() -> Data {
        defer { position = bytes.count }
        return Data(UnsafeRawBufferPointer(rebasing: bytes[position...]))
    }

    private mutating func readInteger<T: FixedWidthInteger>(byteCount: Int) throws -> T {
        guard remaining >= byteCount else { throw DictKitError.malformed("unexpected end of data") }
        var value: T = 0
        for index in 0 ..< byteCount {
            value = value << 8 | T(bytes[position + index])
        }
        position += byteCount
        return value
    }
}
