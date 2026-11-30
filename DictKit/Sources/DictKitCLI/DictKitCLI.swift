import DictKit
import Foundation

/// Developer tool for trying real dictionaries without the app:
///
///     swift run dictkit install ~/Downloads/freedict-afr-eng.stardict.tar.xz
///     swift run dictkit search hond
///     swift run dictkit define hond
///
/// Uses `./.dictkit-library` unless `--library <dir>` is given.
@main
struct DictKitCLI {
    static func main() async {
        var libraryPath = ".dictkit-library"
        var showHTML = false
        var positional: [String] = []
        var parsingFlags = true

        var iterator = CommandLine.arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            if parsingFlags {
                switch argument {
                case "--":
                    parsingFlags = false
                    continue
                case "-h", "--help":
                    usage(exitCode: 0)
                case "--library":
                    guard let path = iterator.next(), !path.isEmpty else { usage(exitCode: 1) }
                    libraryPath = path
                    continue
                case "--html":
                    showHTML = true
                    continue
                default:
                    break
                }
            }
            positional.append(argument)
        }

        let library = DictionaryLibrary(root: URL(filePath: libraryPath, directoryHint: .isDirectory))
        guard let command = positional.first, !showHTML || command == "define" else { usage(exitCode: 1) }
        let rest = Array(positional.dropFirst())
        let clock = ContinuousClock()

        do {
            switch command {
            case "install":
                guard !rest.isEmpty else { usage(exitCode: 1) }
                let started = clock.now
                let staged = try await DictionaryInstaller(library: library).stage(
                    DictionaryInstaller.Request(sources: rest.map { URL(filePath: $0) })
                ) { phase in
                    if case let .indexing(fraction) = phase {
                        writeStderr(String(format: "\rIndexing %3.0f%%", fraction * 100))
                    }
                }
                let installed = try library.commit(staged)
                writeStderr("\n")
                for dictionary in installed {
                    print("Installed \(dictionary.name) [\(dictionary.id)] — \(dictionary.manifest.entryCount) entries, "
                        + "\(dictionary.manifest.synonymCount) synonyms, language \(dictionary.manifest.languages.from ?? "?"), "
                        + ByteCountFormatter.string(fromByteCount: dictionary.manifest.sizeInBytes, countStyle: .file))
                }
                let elapsed = started.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                print(String(format: "Took %.1fs", seconds))

            case "list":
                guard rest.isEmpty else { usage(exitCode: 1) }
                for dictionary in library.dictionaries() {
                    print("\(dictionary.isEnabled ? "●" : "○") \(dictionary.name) [\(dictionary.id)] \(dictionary.manifest.entryCount) entries")
                }

            case "remove":
                guard !rest.isEmpty else { usage(exitCode: 1) }
                for id in rest { try library.remove(DictionaryID(id)) }

            case "search":
                guard !rest.isEmpty else { usage(exitCode: 1) }
                let engine = SearchEngine()
                await engine.setDictionaries(library.dictionaries())
                await warnUnavailable(in: engine)
                let started = clock.now
                let suggestions = await engine.suggestions(for: rest.joined(separator: " "), limit: 20)
                let elapsed = started.duration(to: clock.now)
                let milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
                for suggestion in suggestions {
                    print("\(suggestion.word)  (\(suggestion.dictionaryIDs.count))")
                }
                print(String(format: "%d results in %.1f ms", suggestions.count, milliseconds))

            case "define":
                guard !rest.isEmpty else { usage(exitCode: 1) }
                let engine = SearchEngine()
                await engine.setDictionaries(library.dictionaries())
                await warnUnavailable(in: engine)
                let response = await engine.lookup(rest.joined(separator: " "))
                if showHTML {
                    print(EntryPage.html(for: response))
                    return
                }
                if response.isEmpty { print("No results for “\(response.query)”") }
                if response.resolvedFromInflection { print("(showing results for “\(response.word)”)") }
                for result in response.results {
                    print("\n== \(result.dictionaryName)")
                    for entry in result.entries {
                        print("-- \(entry.headword)")
                        print(DefinitionRenderer.plainText(for: entry.definition))
                    }
                }

            default:
                usage(exitCode: 1)
            }
        } catch {
            writeStderr("\nerror: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func warnUnavailable(in engine: SearchEngine) async {
        let unavailable = await engine.unavailableDictionaries
        guard !unavailable.isEmpty else { return }
        let ids = unavailable.map(\.rawValue).joined(separator: ", ")
        writeStderr("warning: failed to open dictionaries: \(ids)\n")
    }

    private static func writeStderr(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
    }

    static func usage(exitCode: Int32) -> Never {
        let message = "usage: dictkit [--library DIR] install <archive>… | list | remove <id>… | search <query> | define <word> [--html]\n"
        if exitCode == 0 {
            print(message, terminator: "")
        } else {
            writeStderr(message)
        }
        exit(exitCode)
    }
}
