import DictKit
import Foundation

/// Today's Word of the Day shuffle, kept in the App Group so the widget shows the same word as
/// Search. It stores the variant with its day, not the word: the word survives a relaunch,
/// resets at midnight, and the widget picks the same one from the same dictionaries.
nonisolated enum WordOfTheDayState {
    static let widgetKind = "WordOfTheDay"
    static let variantKey = "wordOfTheDayVariant"
    static let variantDayKey = "wordOfTheDayVariantDay"

    /// Falls back to the process's own defaults when the group isn't provisioned (unsigned builds).
    /// `UserDefaults` is thread-safe, though the SDK doesn't mark it `Sendable`.
    nonisolated(unsafe) static let defaults = UserDefaults(suiteName: SharedConstants.appGroup) ?? .standard

    /// "2026-11-12" for today, in the user's calendar.
    static var todayKey: String { dayKey(for: .now) }

    static func dayKey(for date: Date) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// The day's shuffle, or 0 when the last shuffle was on another day.
    static func variant(on date: Date, in defaults: UserDefaults = defaults) -> Int {
        defaults.string(forKey: variantDayKey) == dayKey(for: date) ? defaults.integer(forKey: variantKey) : 0
    }

    /// Moves the day's word on from `current`. The day is fixed before the lookup, so a shuffle
    /// that finishes after midnight is saved for the day it was picked for.
    static func shuffle(
        using engine: SearchEngine,
        from current: String?,
        on date: Date = .now,
        in defaults: UserDefaults = defaults
    ) async {
        guard let next = await engine.nextWordOfTheDay(on: date, after: variant(on: date, in: defaults), excluding: current)
        else { return }
        defaults.set(dayKey(for: date), forKey: variantDayKey)
        defaults.set(next.variant, forKey: variantKey)
    }
}
