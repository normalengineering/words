import SwiftData
import SwiftUI

/// Starred words, newest first, each with the start of its definition.
struct SavedWordsList: View {
    let query: String

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SavedWord.savedAt, order: .reverse) private var saved: [SavedWord]

    private var filtered: [SavedWord] {
        guard !query.isEmpty else { return saved }
        return saved.filter { $0.word.localizedStandardContains(query) || $0.preview.localizedStandardContains(query) }
    }

    var body: some View {
        List {
            ForEach(filtered) { word in
                NavigationLink(value: LookupTarget(word: word.word)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(word.word)
                        if !word.preview.isEmpty {
                            Text(word.preview)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets { modelContext.delete(filtered[index]) }
            }
        }
        .overlay {
            if saved.isEmpty {
                ContentUnavailableView {
                    Label("No Saved Words", systemImage: "star")
                } description: {
                    Text("Tap \(Image(systemName: "star")) on any word to keep it here.")
                }
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .toolbar {
            if !saved.isEmpty { EditButton() }
        }
    }
}
