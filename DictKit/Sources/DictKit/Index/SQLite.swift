import Foundation
import SQLite3

/// A minimal SQLite wrapper: just what the headword index needs. Not thread-safe; each connection
/// belongs to one actor.
///
/// Statements keep their connection alive, so statements are always finalized before the
/// connection closes, whatever order Swift releases them in. Close explicitly before deleting or
/// replacing the database file.
final class SQLiteDatabase {
    private(set) var handle: OpaquePointer?

    init(url: URL, readOnly: Bool) throws {
        let flags = readOnly
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        // Read-only indexes never change after they're built, so skip locking entirely.
        let path: String
        if readOnly {
            var components = URLComponents()
            components.scheme = "file"
            components.host = ""
            components.path = url.path
            components.queryItems = [URLQueryItem(name: "immutable", value: "1")]
            guard let uri = components.string else {
                throw DictKitError.database("invalid database path")
            }
            path = uri
        } else {
            path = url.path
        }

        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            close()
            throw DictKitError.database(message)
        }
    }

    deinit {
        close()
    }

    var isOpen: Bool { handle != nil }

    /// Closes the connection. `sqlite3_close_v2` defers until any remaining statements are
    /// finalized instead of failing.
    func close() {
        guard let handle else { return }
        sqlite3_close_v2(handle)
        self.handle = nil
    }

    func execute(_ sql: String) throws {
        guard isOpen else { throw DictKitError.database("closed") }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(error)
            throw DictKitError.database(message)
        }
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        guard let handle else { throw DictKitError.database("closed") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DictKitError.database(String(cString: sqlite3_errmsg(handle)))
        }
        return SQLiteStatement(statement: statement, connection: self)
    }

    func scalarInt(_ sql: String) throws -> Int {
        let statement = try prepare(sql)
        guard try statement.step() else { return 0 }
        return Int(statement.int64(0))
    }
}

final class SQLiteStatement {
    private var statement: OpaquePointer?
    /// Strong, so the connection can't close underneath this statement.
    private let connection: SQLiteDatabase
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    fileprivate init(statement: OpaquePointer, connection: SQLiteDatabase) {
        self.statement = statement
        self.connection = connection
    }

    deinit {
        finalize()
    }

    func finalize() {
        guard let statement else { return }
        sqlite3_finalize(statement)
        self.statement = nil
    }

    func bind(_ value: String, at index: Int32) throws {
        guard let statement, connection.isOpen else { throw DictKitError.database("closed") }
        let utf8 = Array(value.utf8)
        guard utf8.count <= Int(Int32.max) else { throw DictKitError.database("value too large") }
        let status = utf8.withUnsafeBytes { bytes in
            sqlite3_bind_text(
                statement,
                index,
                bytes.bindMemory(to: CChar.self).baseAddress,
                Int32(bytes.count),
                Self.transient
            )
        }
        guard status == SQLITE_OK else {
            throw DictKitError.database(String(cString: sqlite3_errmsg(connection.handle)))
        }
    }

    func bind(_ value: Int64, at index: Int32) throws {
        guard let statement, connection.isOpen else { throw DictKitError.database("closed") }
        guard sqlite3_bind_int64(statement, index, value) == SQLITE_OK else {
            throw DictKitError.database(String(cString: sqlite3_errmsg(connection.handle)))
        }
    }

    /// Returns true while rows are available.
    func step() throws -> Bool {
        guard let statement, connection.isOpen else { throw DictKitError.database("closed") }
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw DictKitError.database(String(cString: sqlite3_errmsg(connection.handle)))
        }
    }

    func reset() {
        guard let statement else { return }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    func text(_ column: Int32) -> String {
        guard let statement, let pointer = sqlite3_column_text(statement, column) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }

    func int64(_ column: Int32) -> Int64 {
        guard let statement else { return 0 }
        return sqlite3_column_int64(statement, column)
    }
}
