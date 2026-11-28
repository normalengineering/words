import Foundation

/// A per-dictionary SQLite index of headwords and synonyms, keyed by `KeyNormalizer` keys.
/// Definitions stay in the dictionary's own files; the index stores where to find them.
final class HeadwordIndex {
    static let schemaVersion = 1
    static let fileName = "index.sqlite"

    struct Hit: Equatable {
        var word: String
        var key: String
    }

    struct Match: Equatable {
        var term: String
        var headword: String
        var location: EntryLocation
        var isSynonym: Bool
    }

    struct BuildResult: Equatable {
        var entryCount: Int
        var synonymCount: Int
        var sampleWords: [String]
    }

    private let database: SQLiteDatabase
    private let prefixStatement: SQLiteStatement
    private let unboundedPrefixStatement: SQLiteStatement
    private let exactStatement: SQLiteStatement
    private let entryStatement: SQLiteStatement
    private var cachedEntryCount: Int?

    init(url: URL) throws {
        database = try SQLiteDatabase(url: url, readOnly: true)
        guard try database.scalarInt("PRAGMA user_version") == Self.schemaVersion else {
            throw DictKitError.database("index version mismatch")
        }
        prefixStatement = try database.prepare("""
            SELECT DISTINCT word, key FROM term
            WHERE key >= ?1 AND key < ?2
            ORDER BY key, word
            LIMIT ?3
            """)
        unboundedPrefixStatement = try database.prepare("""
            SELECT DISTINCT word, key FROM term
            WHERE key >= ?1
            ORDER BY key, word
            LIMIT ?2
            """)
        exactStatement = try database.prepare("""
            SELECT term.word, entry.word, entry.offset, entry.size, term.synonym
            FROM term JOIN entry ON entry.id = term.entry
            WHERE term.key = ?1
            ORDER BY term.synonym, entry.id
            """)
        entryStatement = try database.prepare("SELECT word, offset, size FROM entry WHERE id = ?1")
    }

    /// Entries are numbered 0..<entryCount, in dictionary file order.
    func entryCount() throws -> Int {
        if let cachedEntryCount { return cachedEntryCount }
        let count = try database.scalarInt("SELECT coalesce(max(id) + 1, 0) FROM entry")
        cachedEntryCount = count
        return count
    }

    func entry(at ordinal: Int) throws -> (word: String, location: EntryLocation)? {
        defer { entryStatement.reset() }
        try entryStatement.bind(Int64(ordinal), at: 1)
        guard try entryStatement.step() else { return nil }
        return (
            entryStatement.text(0),
            EntryLocation(offset: UInt64(max(0, entryStatement.int64(1))), size: UInt32(clamping: entryStatement.int64(2)))
        )
    }

    /// Finalizes statements and closes the connection. Call before the index file is deleted or
    /// replaced; afterwards every query throws.
    func close() {
        cachedEntryCount = nil
        prefixStatement.finalize()
        unboundedPrefixStatement.finalize()
        exactStatement.finalize()
        entryStatement.finalize()
        database.close()
    }

    /// Headwords whose key starts with `key`, in key order.
    func prefix(_ key: String, limit: Int) throws -> [Hit] {
        guard database.isOpen else { throw DictKitError.database("closed") }
        guard limit > 0 else { return [] }
        let upperBound = KeyNormalizer.upperBound(forPrefix: key)
        let statement = upperBound != nil ? prefixStatement : unboundedPrefixStatement
        defer { statement.reset() }
        try statement.bind(key, at: 1)
        if let upperBound {
            try statement.bind(upperBound, at: 2)
            try statement.bind(Int64(limit), at: 3)
        } else {
            try statement.bind(Int64(limit), at: 2)
        }
        var hits: [Hit] = []
        while try statement.step() {
            hits.append(Hit(word: statement.text(0), key: statement.text(1)))
        }
        return hits
    }

    /// Every entry whose headword or synonym has exactly this key.
    func exact(_ key: String) throws -> [Match] {
        defer { exactStatement.reset() }
        try exactStatement.bind(key, at: 1)
        var matches: [Match] = []
        while try exactStatement.step() {
            matches.append(Match(
                term: exactStatement.text(0),
                headword: exactStatement.text(1),
                location: EntryLocation(
                    offset: UInt64(max(0, exactStatement.int64(2))),
                    size: UInt32(clamping: exactStatement.int64(3))
                ),
                isSynonym: exactStatement.int64(4) != 0
            ))
        }
        return matches
    }

    static func build(
        at url: URL,
        from source: any DictionarySource,
        progress: (Double) -> Void = { _ in },
        isCancelled: () -> Bool = { false }
    ) throws -> BuildResult {
        try? FileManager.default.removeItem(at: url)
        var succeeded = false
        let database = try SQLiteDatabase(url: url, readOnly: false)
        defer {
            database.close()
            if !succeeded { try? FileManager.default.removeItem(at: url) }
        }
        try database.execute("""
            PRAGMA journal_mode = OFF;
            PRAGMA synchronous = OFF;
            PRAGMA locking_mode = EXCLUSIVE;
            PRAGMA temp_store = FILE; -- the key index's sort spills to disk instead of growing in memory
            PRAGMA cache_size = -65536;
            CREATE TABLE entry (id INTEGER PRIMARY KEY, word TEXT NOT NULL, offset INTEGER NOT NULL, size INTEGER NOT NULL);
            CREATE TABLE term (key TEXT NOT NULL, word TEXT NOT NULL, entry INTEGER NOT NULL, synonym INTEGER NOT NULL);
            BEGIN;
            """)

        let insertEntry = try database.prepare("INSERT INTO entry (id, word, offset, size) VALUES (?1, ?2, ?3, ?4)")
        let insertTerm = try database.prepare("INSERT INTO term (key, word, entry, synonym) VALUES (?1, ?2, ?3, ?4)")
        defer {
            insertEntry.finalize()
            insertTerm.finalize()
        }

        let expected = max(source.metadata.entryCount ?? 0, 1)
        let sampleStride = max(expected / 300, 1)
        var entryCount = 0
        var synonymCount = 0
        var sampleWords: [String] = []

        @discardableResult
        func addTerm(_ word: String, entry: Int, synonym: Bool) throws -> Bool {
            let key = KeyNormalizer.key(for: word)
            guard !key.isEmpty else { return false }
            try insertTerm.bind(key, at: 1)
            try insertTerm.bind(word, at: 2)
            try insertTerm.bind(Int64(entry), at: 3)
            try insertTerm.bind(synonym ? 1 : 0, at: 4)
            _ = try insertTerm.step()
            insertTerm.reset()
            return true
        }

        try source.enumerateEntries { word, location in
            if entryCount % 4096 == 0 {
                guard !isCancelled() else { throw DictKitError.cancelled }
                progress(min(Double(entryCount) / Double(expected), 1) * 0.85)
            }
            // SQLite integers are signed; a larger offset can only come from a damaged file.
            guard let offset = Int64(exactly: location.offset) else { throw DictKitError.malformed("entry offset") }
            try insertEntry.bind(Int64(entryCount), at: 1)
            try insertEntry.bind(word, at: 2)
            try insertEntry.bind(offset, at: 3)
            try insertEntry.bind(Int64(location.size), at: 4)
            _ = try insertEntry.step()
            insertEntry.reset()
            try addTerm(word, entry: entryCount, synonym: false)
            if entryCount % sampleStride == 0, sampleWords.count < 300 { sampleWords.append(word) }
            entryCount += 1
        }

        var synonymsRead = 0
        try source.enumerateSynonyms { word, ordinal in
            // Wiktionary dictionaries list millions of inflected forms here, so check this loop too.
            if synonymsRead % 4096 == 0, isCancelled() { throw DictKitError.cancelled }
            synonymsRead += 1
            guard ordinal >= 0, ordinal < entryCount else { return }
            if try addTerm(word, entry: ordinal, synonym: true) {
                synonymCount += 1
            }
        }

        guard !isCancelled() else { throw DictKitError.cancelled }
        progress(0.9)
        try database.execute("""
            COMMIT;
            CREATE INDEX term_key ON term (key, word);
            PRAGMA user_version = \(schemaVersion);
            """)
        guard !isCancelled() else { throw DictKitError.cancelled }
        succeeded = true
        progress(1)
        return BuildResult(entryCount: entryCount, synonymCount: synonymCount, sampleWords: sampleWords)
    }
}
