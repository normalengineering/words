import DictKit
import SwiftData
import SwiftUI

struct SearchView: View {
    @Environment(LibraryService.self) private var library
    @Environment(NavigationCoordinator.self) private var navigation
    @AppStorage(AppSettings.showsKeyboardOnLaunch) private var showsKeyboardOnLaunch = false
    @AppStorage(AppSettings.showsWordOfTheDay) private var showsWordOfTheDay = true
    @AppStorage(AppSettings.wordOfTheDayHiddenDay) private var hiddenDay = ""
    @AppStorage(AppSettings.wordOfTheDayVariant) private var shuffledVariant = 0
    @AppStorage(AppSettings.wordOfTheDayVariantDay) private var shuffledDay = ""
    @State private var model = SearchModel()
    @State private var webLink: WebLink?
    @State private var hasFocusedOnLaunch = false
    @FocusState private var isFieldFocused: Bool
    @State private var wordOfTheDay: WordOfTheDay?
    @State private var today = Calendar.current.startOfDay(for: .now)

    private var query: String {
        navigation.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.searchPath) {
            // The field sits outside `content` so switching between home, results and no results
            // never rebuilds it (which would drop keyboard focus mid-word).
            VStack(spacing: 0) {
                if !library.isEmpty, !library.isAllOff {
                    ProminentSearchField(
                        text: $navigation.searchQuery,
                        prompt: prompt,
                        isFocused: $isFieldFocused,
                        onSubmit: submit
                    )
                }
                content
                    .frame(maxHeight: .infinity)
            }
            .navigationTitle("Search")
            .settingsToolbar()
            .lookupDestination(path: $navigation.searchPath)
        }
        // Re-runs when the query changes or the dictionaries do (installed, reordered, turned off).
        .task(id: SearchKey(query: navigation.searchQuery, engineRevision: library.engineRevision)) {
            await model.update(for: navigation.searchQuery, engine: library.engine)
        }
        .onChange(of: library.hasLoaded, initial: true) { _, loaded in
            guard loaded, showsKeyboardOnLaunch, !hasFocusedOnLaunch, !library.isEmpty, !library.isAllOff,
                  navigation.searchPath.isEmpty, navigation.searchQuery.isEmpty, navigation.presentedLookup == nil
            else { return }
            hasFocusedOnLaunch = true
            isFieldFocused = true
        }
        .task(id: WordOfTheDayKey(
            day: today,
            engineRevision: library.engineRevision,
            variant: wordOfTheDayVariant,
            isShown: isWordOfTheDayShown
        )) {
            // Picking a word can scan a dictionary, so skip it while the card is off or hidden.
            guard isWordOfTheDayShown else {
                wordOfTheDay = nil
                return
            }
            let word = await library.engine.wordOfTheDay(variant: wordOfTheDayVariant)
            guard !Task.isCancelled else { return }
            wordOfTheDay = word
        }
        .task {
            // Posted at midnight, or on wake if the device slept through it, so an app left
            // open overnight still gets a new word.
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                today = Calendar.current.startOfDay(for: .now)
            }
        }
        .sheet(item: $webLink) { link in
            SafariView(url: link.url).ignoresSafeArea()
        }
    }

    private var prompt: Text {
        let count = library.enabledDictionaries.count
        return count > 1 ? Text("Search \(count) Dictionaries") : Text("Search")
    }

    @ViewBuilder
    private var content: some View {
        if library.isEmpty {
            EmptyLibraryView()
        } else if library.isAllOff {
            allOff
        } else if query.isEmpty {
            SearchHomeView(wordOfTheDay: isWordOfTheDayShown ? wordOfTheDay : nil, isSearching: isFieldFocused) {
                Task { await shuffleWordOfTheDay() }
            }
        } else if model.query == query, model.suggestions.isEmpty {
            noResults
        } else {
            results
        }
    }

    private var results: some View {
        List(model.suggestions) { suggestion in
            NavigationLink(value: LookupTarget(word: suggestion.word)) {
                SuggestionRow(suggestion: suggestion, showsSources: library.enabledDictionaries.count > 1)
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
    }

    private var noResults: some View {
        ContentUnavailableView {
            Label("No Results for “\(query)”", systemImage: "magnifyingglass")
        } description: {
            Text("Check the spelling, or look it up online.")
        } actions: {
            if let baseForm = model.baseForm {
                Button("Look Up “\(baseForm)”") {
                    navigation.searchPath.append(LookupTarget(word: baseForm))
                }
                .capsuleButtonStyle(prominent: true)
            }
            Button("Search Wiktionary") {
                let language = library.enabledDictionaries.first?.manifest.languages.from
                webLink = AppLinks.wiktionary(query, language: language).map(WebLink.init)
            }
            Button("Get More Dictionaries") {
                navigation.presentCatalog()
            }
        }
        .contentShape(.rect)
        .onTapGesture { isFieldFocused = false }
    }

    private var allOff: some View {
        ContentUnavailableView {
            Label("Dictionaries Are Off", systemImage: "books.vertical")
        } description: {
            Text("Turn on a dictionary in Library to search it.")
        } actions: {
            Button("Open Library") {
                navigation.selectedTab = .library
            }
        }
    }

    /// Word of the Day is on and wasn't hidden for today.
    private var isWordOfTheDayShown: Bool {
        showsWordOfTheDay && hiddenDay != WordOfTheDayCard.todayKey
    }

    /// Today's shuffle of Word of the Day. A shuffle from an earlier day doesn't carry over.
    private var wordOfTheDayVariant: Int {
        shuffledDay == WordOfTheDayCard.todayKey ? shuffledVariant : 0
    }

    /// Moves to the next word for today. Storing the variant, not the word, reloads it through
    /// the Word of the Day task, so it's the same word after a relaunch. The day is fixed before
    /// the lookup, so a shuffle that finishes after midnight is saved for the day it was picked
    /// for and doesn't carry into the new day.
    private func shuffleWordOfTheDay() async {
        let date = Date.now
        let day = WordOfTheDayCard.dayKey(for: date)
        let variant = shuffledDay == day ? shuffledVariant : 0
        guard let next = await library.engine.nextWordOfTheDay(on: date, after: variant, excluding: wordOfTheDay?.word)
        else { return }
        shuffledDay = day
        shuffledVariant = next.variant
    }

    private func submit() {
        guard !query.isEmpty else { return }
        let word = model.query == query ? (model.suggestions.first?.word ?? model.baseForm ?? query) : query
        navigation.searchPath.append(LookupTarget(word: word))
    }
}

private struct SearchKey: Hashable {
    var query: String
    var engineRevision: Int
}

private struct WordOfTheDayKey: Hashable {
    var day: Date
    var engineRevision: Int
    var variant: Int
    var isShown: Bool
}

private struct SuggestionRow: View {
    @Environment(LibraryService.self) private var library
    let suggestion: Suggestion
    let showsSources: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(suggestion.word)
            if showsSources {
                Text(suggestion.dictionaryIDs.compactMap { library.dictionary($0)?.name }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// Live search results for the current query. Each keystroke cancels the previous search
/// (`.task(id:)`), and prefix searches take well under a millisecond, so there's no debounce
/// and no skipping a repeated query.
@MainActor
@Observable
final class SearchModel {
    private(set) var query = ""
    private(set) var suggestions: [Suggestion] = []
    private(set) var baseForm: String?
    private var requestID = 0

    func update(for text: String, engine: SearchEngine) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        requestID += 1
        let currentRequest = requestID
        guard !text.isEmpty else {
            (query, suggestions, baseForm) = ("", [], nil)
            return
        }
        let suggestions = await engine.suggestions(for: text)
        let baseForm = suggestions.isEmpty ? await engine.baseForm(of: text) : nil
        guard !Task.isCancelled, currentRequest == requestID else { return }
        (query, self.suggestions, self.baseForm) = (text, suggestions, baseForm)
    }
}
