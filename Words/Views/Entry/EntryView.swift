import DictKit
import DictKitUI
import SwiftData
import SwiftUI
import UIKit

/// A word's definitions from every enabled dictionary, in priority order.
struct EntryView: View {
    let word: String

    @Environment(LibraryService.self) private var library
    @Environment(NavigationCoordinator.self) private var navigation
    @Environment(\.modelContext) private var modelContext
    @Environment(\.lookUp) private var lookUp
    @Environment(\.openURL) private var openURL
    @AppStorage(AppSettings.keepsHistory) private var keepsHistory = true
    @Query private var saved: [SavedWord]
    @State private var response: LookupResponse?
    /// The response's page, built once per lookup instead of on every view update.
    @State private var html = ""
    @State private var recordedWord: String?
    private let pronouncer = Pronouncer.shared
    @State private var webLink: WebLink?

    private var displayWord: String { response?.word ?? word }
    private var isSaved: Bool { saved.contains { $0.word == displayWord } }
    private var language: String? { response?.results.first?.languages.from }
    private var firstDefinition: Definition? { response?.results.first?.entries.first?.definition }
    private var lookupKey: EntryLookupKey {
        EntryLookupKey(word: word, engineRevision: library.engineRevision)
    }

    var body: some View {
        content
            .navigationTitle(displayWord)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task(id: lookupKey) { await load() }
            .sheet(item: $webLink) { link in
                SafariView(url: link.url).ignoresSafeArea()
            }
    }

    @ViewBuilder
    private var content: some View {
        if let response {
            if response.isEmpty {
                ContentUnavailableView {
                    Label("No Results for “\(response.query)”", systemImage: "magnifyingglass")
                } description: {
                    Text("None of your dictionaries have this word.")
                } actions: {
                    Button("Search Wiktionary") { openWiktionary() }
                        .capsuleButtonStyle(prominent: true)
                    Button("Get More Dictionaries") { navigation.presentCatalog() }
                }
            } else {
                DefinitionPage(
                    word: response.word,
                    html: html,
                    library: library.library,
                    onLookUp: { lookUp($0) },
                    onOpenURL: { url in
                        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                            webLink = WebLink(url: url)
                        } else {
                            openURL(url)
                        }
                    }
                )
                .accessibilityIdentifier("entry.definitions")
            }
        } else {
            ProgressView()
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if response?.isEmpty == false {
                if pronouncer.canPronounce(language: language) {
                    Button {
                        pronouncer.pronounce(displayWord, language: language)
                    } label: {
                        Label("Pronounce", systemImage: "speaker.wave.2")
                    }
                }
                Button {
                    SavedWord.toggle(displayWord, definition: firstDefinition, in: modelContext)
                } label: {
                    Label(isSaved ? "Remove from Saved" : "Save", systemImage: isSaved ? "star.fill" : "star")
                }
                .accessibilityIdentifier("entry.save")
                Menu {
                    ShareLink(item: shareText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.string = displayWord
                    } label: {
                        Label("Copy Word", systemImage: "doc.on.doc")
                    }
                    Button {
                        UIPasteboard.general.string = shareText
                    } label: {
                        Label("Copy Definition", systemImage: "text.quote")
                    }
                    Button {
                        openWiktionary()
                    } label: {
                        Label("Search Wiktionary", systemImage: "safari")
                    }
                } label: {
                    Label("More", systemImage: Symbols.more)
                }
            }
        }
    }

    private var shareText: String {
        guard let firstDefinition else { return displayWord }
        return "\(displayWord)\n\n\(DefinitionRenderer.plainText(for: firstDefinition))"
    }

    private func load() async {
        let response = await library.engine.lookup(word)
        guard !Task.isCancelled else { return }
        html = response.isEmpty ? "" : EntryPage.html(for: response)
        self.response = response
        if keepsHistory, !response.isEmpty, recordedWord != response.word {
            recordedWord = response.word
            HistoryEntry.record(response.word, in: modelContext)
        }
    }

    private func openWiktionary() {
        webLink = AppLinks.wiktionary(displayWord, language: language).map(WebLink.init)
    }
}

private struct EntryLookupKey: Hashable {
    var word: String
    var engineRevision: Int
}
