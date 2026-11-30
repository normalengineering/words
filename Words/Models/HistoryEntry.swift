import Foundation
import os
import SwiftData

private nonisolated let logger = Logger(subsystem: "org.normalengineering.words", category: "HistoryEntry")

/// A looked-up word. One row per word; looking it up again moves it to the top.
@Model
final class HistoryEntry {
    @Attribute(.unique) var word: String
    var lastLookedUp: Date
    var lookUpCount: Int

    init(word: String, lastLookedUp: Date = .now) {
        self.word = word
        self.lastLookedUp = lastLookedUp
        lookUpCount = 1
    }

    /// The most recently looked-up words, newest first.
    static func recent(limit: Int) -> FetchDescriptor<HistoryEntry> {
        var descriptor = FetchDescriptor<HistoryEntry>(sortBy: [SortDescriptor(\.lastLookedUp, order: .reverse)])
        descriptor.fetchLimit = limit
        return descriptor
    }

    /// Inserts or bumps the entry for `word`. Returns `false` if fetching failed.
    @discardableResult
    static func record(_ word: String, in context: ModelContext, at date: Date = .now) -> Bool {
        let descriptor = FetchDescriptor<HistoryEntry>(predicate: #Predicate { $0.word == word })
        do {
            if let existing = try context.fetch(descriptor).first {
                existing.lastLookedUp = date
                existing.lookUpCount += 1
            } else {
                context.insert(HistoryEntry(word: word, lastLookedUp: date))
            }
            return true
        } catch {
            logger.error("Failed to fetch history entry: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
