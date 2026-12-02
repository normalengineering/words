import DictKit
import DictKitUI
import SwiftUI

/// The share-sheet lookup: the selected word's definitions, with links and "Define" to follow
/// other words without leaving the app you were reading in.
struct LookUpView: View {
    let initialText: String
    let onDone: () -> Void

    @State private var engine = SearchEngine()
    @State private var library = DictionaryLibrary.shared(appGroup: SharedConstants.appGroup)
    @State private var path: [String] = []
    /// Nil until the dictionaries have been opened.
    @State private var hasDictionaries: Bool?
    /// Installed, but every one is turned off.
    @State private var isAllOff = false

    var body: some View {
        NavigationStack(path: $path) {
            page(for: initialText)
                .navigationDestination(for: String.self) { page(for: $0) }
        }
        .task {
            let dictionaries = library.dictionaries()
            await engine.setDictionaries(dictionaries)
            hasDictionaries = dictionaries.contains(where: \.isEnabled)
            isAllOff = !dictionaries.isEmpty && hasDictionaries == false
        }
    }

    private func page(for word: String) -> some View {
        LookUpPage(word: word, engine: engine, library: library, hasDictionaries: hasDictionaries, isAllOff: isAllOff, onDone: onDone) {
            path.append($0)
        }
    }
}

private struct LookUpPage: View {
    let word: String
    let engine: SearchEngine
    let library: DictionaryLibrary
    /// Nil until the dictionaries have been opened.
    let hasDictionaries: Bool?
    let isAllOff: Bool
    let onDone: () -> Void
    let onLookUp: (String) -> Void

    @Environment(\.openURL) private var openURL
    @State private var response: LookupResponse?
    /// The response's page, built once per lookup instead of on every view update.
    @State private var html = ""
    private let pronouncer = Pronouncer.shared

    var body: some View {
        content
            .navigationTitle(response?.word ?? word)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let response, !response.isEmpty,
                   let language = response.results.first?.languages.from,
                   pronouncer.canPronounce(language: language) {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            pronouncer.pronounce(response.word, language: language)
                        } label: {
                            Label("Pronounce", systemImage: "speaker.wave.2")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    CloseButton(action: onDone)
                }
            }
            // Runs once the dictionaries are open, and again for each new word.
            .task(id: hasDictionaries == true ? word : nil) {
                guard hasDictionaries == true else { return }
                let response = await engine.lookup(word)
                guard !Task.isCancelled else { return }
                html = response.isEmpty ? "" : EntryPage.html(for: response)
                self.response = response
            }
    }

    @ViewBuilder
    private var content: some View {
        if hasDictionaries == false, isAllOff {
            ContentUnavailableView(
                "Dictionaries Are Off",
                systemImage: "books.vertical",
                description: Text("Turn on a dictionary in the app's Library to search it.")
            )
        } else if hasDictionaries == false {
            ContentUnavailableView(
                "No Dictionaries",
                systemImage: "books.vertical",
                description: Text("Download Wiktionary or import dictionaries in the app.")
            )
        } else if let response {
            if response.isEmpty {
                ContentUnavailableView.search(text: response.query)
            } else {
                DefinitionPage(
                    word: response.word,
                    html: html,
                    library: library,
                    onLookUp: onLookUp,
                    onOpenURL: { openURL($0) }
                )
            }
        } else {
            ProgressView()
        }
    }
}
