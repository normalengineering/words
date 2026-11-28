import Foundation

/// The `.ifo` file: a magic first line followed by `key=value` lines.
struct StarDictInfo: Equatable {
    static let magic = "StarDict's dict ifo file"

    var version: String
    var bookName: String
    var wordCount: Int
    var synonymCount: Int
    var indexOffsetBits: Int
    var sameTypeSequence: String?
    var author: String?
    var email: String?
    var website: String?
    var description: String?
    var date: String?

    static func parse(_ text: String) throws -> StarDictInfo {
        var lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { String($0) }
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces.union(["\u{FEFF}"])) == magic else {
            throw DictKitError.malformed("missing .ifo header")
        }
        lines.removeFirst()

        var values: [String: String] = [:]
        for line in lines {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            values[key] = value
        }

        guard let bookName = values["bookname"], !bookName.isEmpty else {
            throw DictKitError.malformed("missing bookname")
        }
        let version = values["version"] ?? "2.4.2"
        let offsetBits: Int
        if let rawBits = values["idxoffsetbits"], !rawBits.isEmpty {
            guard let parsed = Int(rawBits), parsed == 32 || parsed == 64 else {
                throw DictKitError.malformed("idxoffsetbits")
            }
            offsetBits = parsed
        } else {
            offsetBits = 32
        }

        let wordCount = Int(values["wordcount"] ?? "").flatMap { $0 >= 0 ? $0 : nil } ?? 0
        let synonymCount = Int(values["synwordcount"] ?? "").flatMap { $0 >= 0 ? $0 : nil } ?? 0

        return StarDictInfo(
            version: version,
            bookName: bookName,
            wordCount: wordCount,
            synonymCount: synonymCount,
            indexOffsetBits: offsetBits,
            sameTypeSequence: values["sametypesequence"].flatMap { $0.isEmpty ? nil : $0 },
            author: values["author"].nonEmpty,
            email: values["email"].nonEmpty,
            website: values["website"].nonEmpty,
            description: values["description"].nonEmpty.map(Self.plainDescription),
            date: values["date"].nonEmpty
        )
    }

    /// Descriptions use `<br>` for line breaks and sometimes other light HTML.
    private static func plainDescription(_ text: String) -> String {
        text
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension String? {
    var nonEmpty: String? {
        guard let self, !self.isEmpty else { return nil }
        return self
    }
}
