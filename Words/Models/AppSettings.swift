import Foundation

/// `@AppStorage` keys. Settings are few and simple, so they live in UserDefaults.
enum AppSettings {
    static let showsKeyboardOnLaunch = "showsKeyboardOnLaunch"
    static let keepsHistory = "keepsHistory"
    static let showsWordOfTheDay = "showsWordOfTheDay"
    /// The day ("2026-11-12") Word of the Day was hidden with "Hide for Today".
    static let wordOfTheDayHiddenDay = "wordOfTheDayHiddenDay"
    /// Which of today's words Word of the Day shows after shuffling, and the day it applies to.
    static let wordOfTheDayVariant = "wordOfTheDayVariant"
    static let wordOfTheDayVariantDay = "wordOfTheDayVariantDay"
}
