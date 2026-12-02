import AppIntents
import DictKit
import Foundation

/// The widget's Shuffle button. It saves the new variant where Search reads it, so the card in
/// the app moves on too. WidgetKit reloads the widget once it's done.
struct ShuffleWordOfTheDayIntent: AppIntent {
    static let title: LocalizedStringResource = "Shuffle Word of the Day"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        let engine = await SearchEngine.library()
        let date = Date.now
        let current = await engine.wordOfTheDay(on: date, variant: WordOfTheDayState.variant(on: date))
        await WordOfTheDayState.shuffle(using: engine, from: current?.word, on: date)
        return .result()
    }
}
