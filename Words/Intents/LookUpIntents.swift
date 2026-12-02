import AppIntents
import DictKit
import Foundation

/// Opens the app on a word. Works from Siri, Shortcuts, Spotlight and the Action button.
struct LookUpWordIntent: AppIntent {
    static let title: LocalizedStringResource = "Look Up Word"
    static let description = IntentDescription("Opens a word in your dictionaries.")
    static let openAppWhenRun = true

    @Parameter(title: "Word", requestValueDialog: "Which word?")
    var word: String

    @Dependency private var navigation: NavigationCoordinator

    static var parameterSummary: some ParameterSummary {
        Summary("Look up \(\.$word)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        navigation.lookUp(word)
        return .result()
    }
}

/// Returns a definition as text without opening the app, for Siri answers and automations.
struct GetDefinitionIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Definition"
    static let description = IntentDescription("Returns the definition of a word from your first dictionary that has it.")

    @Parameter(title: "Word", requestValueDialog: "Which word?")
    var word: String

    @Dependency private var library: LibraryService

    static var parameterSummary: some ParameterSummary {
        Summary("Get the definition of \(\.$word)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        if !library.hasLoaded {
            await library.reload()
        } else {
            await library.waitForEngineSync()
        }
        guard !library.enabledDictionaries.isEmpty else {
            return .result(value: "", dialog: "You don't have any dictionaries turned on yet.")
        }
        let response = await library.engine.lookup(word)
        guard let result = response.results.first, let entry = result.entries.first else {
            return .result(value: "", dialog: "I couldn't find “\(response.query)” in your dictionaries.")
        }
        let definition = DefinitionRenderer.plainText(for: entry.definition)
        let spoken = definition.count > 400 ? String(definition.prefix(400)) + "…" : definition
        return .result(value: definition, dialog: "\(response.word): \(spoken)")
    }
}

struct DictionaryShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LookUpWordIntent(),
            phrases: [
                "Look up a word in \(.applicationName)",
                "Define a word with \(.applicationName)",
            ],
            shortTitle: "Look Up Word",
            systemImageName: "character.book.closed"
        )
        AppShortcut(
            intent: GetDefinitionIntent(),
            phrases: ["Get a definition from \(.applicationName)"],
            shortTitle: "Get Definition",
            systemImageName: "text.book.closed"
        )
    }
}
