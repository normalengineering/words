import DictKit
import Foundation
import WidgetKit

nonisolated struct WordOfTheDayEntry: TimelineEntry {
    let date: Date
    /// Nil when no dictionary is turned on.
    let word: Word?

    /// What the widget shows, worked out once when the timeline is made rather than on each render.
    struct Word {
        let text: String
        let pronunciation: String?
        let summary: String
        let dictionaryName: String

        static let sample = Word(
            text: String(localized: "serendipity", comment: "Sample word in the widget gallery"),
            pronunciation: nil,
            summary: String(localized: "Finding something good without looking for it.", comment: "Sample definition in the widget gallery"),
            dictionaryName: String(localized: "Wiktionary")
        )
    }
}

/// Picks the word the way Search does: the same dictionaries in the same order, and the day's
/// shuffle from the App Group.
nonisolated struct WordOfTheDayProvider: TimelineProvider {
    func placeholder(in context: Context) -> WordOfTheDayEntry {
        WordOfTheDayEntry(date: .now, word: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (WordOfTheDayEntry) -> Void) {
        let isPreview = context.isPreview
        Task {
            let entry = await Self.entry(on: .now, engine: SearchEngine.library())
            // The widget gallery shows the sample until there's a dictionary.
            completion(entry.word == nil && isPreview ? WordOfTheDayEntry(date: .now, word: .sample) : entry)
        }
    }

    /// Today's word and tomorrow's, so the word changes right at midnight without waiting for a
    /// reload.
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<WordOfTheDayEntry>) -> Void) {
        Task {
            let engine = await SearchEngine.library()
            let now = Date.now
            let calendar = Calendar.current
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
                ?? now.addingTimeInterval(24 * 60 * 60)
            let today = await Self.entry(on: now, engine: engine)
            let tomorrow = await Self.entry(on: midnight, engine: engine)
            completion(Timeline(entries: [today, tomorrow], policy: .atEnd))
        }
    }

    private static func entry(on date: Date, engine: SearchEngine) async -> WordOfTheDayEntry {
        let word = await engine.wordOfTheDay(on: date, variant: WordOfTheDayState.variant(on: date))
        return WordOfTheDayEntry(date: date, word: word.map {
            WordOfTheDayEntry.Word(
                text: $0.word,
                pronunciation: $0.pronunciation,
                summary: $0.summary,
                dictionaryName: $0.dictionaryName
            )
        })
    }
}

extension SearchEngine {
    /// An engine on the app's dictionaries, read from the App Group.
    nonisolated static func library() async -> SearchEngine {
        let engine = SearchEngine()
        await engine.setDictionaries(DictionaryLibrary.shared(appGroup: SharedConstants.appGroup).dictionaries())
        return engine
    }
}
