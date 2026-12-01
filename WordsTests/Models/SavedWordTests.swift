import DictKit
import Foundation
@testable import Words
import SwiftData
import Testing

@MainActor
struct SavedWordTests {
    private func makeContext() throws -> ModelContext {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: SavedWord.self, configurations: configuration))
    }

    private func saved(in context: ModelContext) throws -> [SavedWord] {
        try context.fetch(FetchDescriptor<SavedWord>())
    }

    @Test func toggleSavesWithAPreviewThenRemoves() throws {
        let context = try makeContext()
        let definition = Definition(parts: [.html("<b>noun</b><ol><li>A sweet fruit.</li></ol>")])

        #expect(SavedWord.toggle("pear", definition: definition, in: context))
        try context.save()
        let words = try saved(in: context)
        #expect(words.map(\.word) == ["pear"])
        #expect(words.first?.preview == "noun · A sweet fruit.")

        #expect(SavedWord.toggle("pear", definition: definition, in: context))
        try context.save()
        #expect(try saved(in: context).isEmpty)
    }

    @Test func previewsAreShortAndOptional() throws {
        let context = try makeContext()
        let long = Definition(parts: [.plainText(String(repeating: "word ", count: 200))])

        #expect(SavedWord.toggle("long", definition: long, in: context))
        #expect(SavedWord.toggle("bare", definition: nil, in: context))
        try context.save()
        let words = try saved(in: context)
        #expect(words.first { $0.word == "long" }?.preview.count == 240)
        #expect(words.first { $0.word == "bare" }?.preview == "")
    }
}
