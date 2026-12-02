import SwiftUI

/// Saved words and history, switched with a segmented control in the navigation bar, as in
/// Safari's Bookmarks and History.
struct SavedView: View {
    @Environment(NavigationCoordinator.self) private var navigation
    @State private var query = ""

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack(path: $navigation.savedPath) {
            Group {
                switch navigation.savedSection {
                case .saved: SavedWordsList(query: query)
                case .history: HistoryList(query: query)
                }
            }
            .searchable(text: $query, prompt: navigation.savedSection == .saved ? Text("Saved Words") : Text("History"))
            .navigationTitle(navigation.savedSection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $navigation.savedSection) {
                        ForEach(SavedSection.allCases, id: \.self) { section in
                            Text(section.title).tag(section)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .accessibilityIdentifier("saved.section")
                }
            }
            .settingsToolbar()
            .lookupDestination(path: $navigation.savedPath)
            .onChange(of: navigation.savedSection) { query = "" }
        }
    }
}

extension SavedSection {
    var title: LocalizedStringKey {
        switch self {
        case .saved: "Saved"
        case .history: "History"
        }
    }
}
