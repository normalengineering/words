import DictKit
import SwiftData
import SwiftUI

/// What Search shows before you type. The landing page leads with the Word of the Day; while
/// the field is active, recent lookups take its place so you can go back to one in a tap.
struct SearchHomeView: View {
    let wordOfTheDay: WordOfTheDay?
    /// The search field has focus.
    let isSearching: Bool
    let onShuffle: () -> Void

    @Environment(LibraryService.self) private var library
    @AppStorage(AppSettings.showsWordOfTheDay) private var showsWordOfTheDay = true
    @AppStorage(AppSettings.wordOfTheDayHiddenDay) private var hiddenDay = ""
    @Query(HistoryEntry.recent(limit: 8)) private var recent: [HistoryEntry]

    private var visibleWord: WordOfTheDay? {
        guard showsWordOfTheDay, hiddenDay != WordOfTheDayCard.todayKey else { return nil }
        return wordOfTheDay
    }

    var body: some View {
        Group {
            if isSearching, !recent.isEmpty {
                RecentLookups(entries: recent)
            } else if let word = visibleWord {
                ScrollView {
                    WordOfTheDayCard(word: word, onShuffle: onShuffle)
                        .frame(maxWidth: 640)
                        .padding()
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.immediately)
            } else {
                ContentUnavailableView {
                    Label("Look Up a Word", systemImage: "character.book.closed")
                } description: {
                    Text(prompt)
                }
            }
        }
        .animation(.snappy, value: isSearching)
    }

    private var prompt: LocalizedStringKey {
        let dictionaries = library.enabledDictionaries
        return switch dictionaries.count {
        case 0: "Results appear as you type."
        case 1: "Results from \(dictionaries[0].name) appear as you type."
        default: "Results from your \(dictionaries.count) dictionaries appear as you type."
        }
    }
}

/// Recently looked-up words under the active search field. The full history is in Saved.
private struct RecentLookups: View {
    let entries: [HistoryEntry]
    @Environment(NavigationCoordinator.self) private var navigation

    var body: some View {
        List {
            Section {
                ForEach(entries) { entry in
                    NavigationLink(value: LookupTarget(word: entry.word)) {
                        Label(entry.word, systemImage: "clock.arrow.circlepath")
                    }
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    Button("See All") { navigation.showHistory() }
                        .buttonStyle(.borderless)
                        .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
    }
}
