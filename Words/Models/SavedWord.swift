import DictKit
import Foundation
import os
import SwiftData

private nonisolated let logger = Logger(subsystem: "org.normalengineering.words", category: "SavedWord")

@Model
final class SavedWord {
    @Attribute(.unique) var word: String
    var savedAt: Date
    /// First lines of the definition, so the Saved list can show a preview without a lookup.
    var preview: String

    init(word: String, preview: String, savedAt: Date = .now) {
        self.word = word
        self.preview = preview
        self.savedAt = savedAt
    }

    private static let previewLength = 240

    /// Saves `word` with the start of its definition, or removes it if it's already saved.
    /// Returns `false` if fetching failed.
    @discardableResult
    static func toggle(_ word: String, definition: Definition?, in context: ModelContext) -> Bool {
        let descriptor = FetchDescriptor<SavedWord>(predicate: #Predicate { $0.word == word })
        do {
            if let existing = try context.fetch(descriptor).first {
                context.delete(existing)
            } else {
                let summary = definition.map { DefinitionRenderer.summary(for: $0, word: word) } ?? ""
                context.insert(SavedWord(word: word, preview: String(summary.prefix(previewLength))))
            }
            return true
        } catch {
            logger.error("Failed to fetch saved word: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
