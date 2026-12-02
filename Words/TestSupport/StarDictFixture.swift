import Foundation

/// A minimal StarDict dictionary on disk: HTML definitions, plain `.idx` and `.dict`. Used by
/// the unit tests and, through `UITestSupport`, the UI tests.
nonisolated enum StarDictFixture {
    static let entries: [(word: String, definition: String)] = [
        ("apple", "<b>noun</b><ol><li>The round fruit of a tree of the rose family.</li><li>See also <a href=\"bword://pear\">pear</a>.</li></ol>"),
        ("apricot", "<b>noun</b><ol><li>A juicy, soft fruit resembling a small peach.</li></ol>"),
        ("pear", "<b>noun</b><ol><li>A sweet yellowish- or brownish-green fruit.</li></ol>"),
        ("run", "<b>verb</b><ol><li>Move at a speed faster than a walk.</li></ol>"),
    ]

    static func write(to folder: URL, name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var dict = Data()
        var index = Data()
        for (word, definition) in entries {
            let bytes = Data(definition.utf8)
            index.append(Data(word.utf8) + Data([0]))
            for value in [UInt32(dict.count), UInt32(bytes.count)] {
                Swift.withUnsafeBytes(of: value.bigEndian) { index.append(contentsOf: $0) }
            }
            dict.append(bytes)
        }
        let info = "StarDict's dict ifo file\nversion=2.4.2\nbookname=\(name)\nwordcount=\(entries.count)\nidxfilesize=\(index.count)\nsametypesequence=h\n"
        try Data(info.utf8).write(to: folder.appending(path: "fixture.ifo"))
        try index.write(to: folder.appending(path: "fixture.idx"))
        try dict.write(to: folder.appending(path: "fixture.dict"))
    }
}
