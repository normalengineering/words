import Observation
import SwiftUI

/// A word to show on the entry screen. Pushed onto any tab's navigation stack.
struct LookupTarget: Hashable, Identifiable {
    var word: String

    var id: String { word }
}

/// Owns tab selection and the Search and Saved tabs' stacks. Words opened from outside the app
/// (links, Shortcuts) appear in a sheet over the current tab, so you return to where you were
/// when you dismiss it.
@MainActor
@Observable
final class NavigationCoordinator {
    var selectedTab: AppTab = .search
    var searchPath: [LookupTarget] = []
    var searchQuery = ""
    var savedPath: [LookupTarget] = []
    var savedSection: SavedSection = .saved
    var isSettingsPresented = false
    var isCatalogPresented = false
    var isImporterPresented = false
    var presentedLookup: LookupTarget?

    func lookUp(_ word: String) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        presentedLookup = LookupTarget(word: word)
    }

    func search(_ query: String) {
        presentedLookup = nil
        selectedTab = .search
        searchPath = []
        searchQuery = query
    }

    func handle(url: URL) {
        switch DeepLink(url: url) {
        case let .lookUp(word): lookUp(word)
        case let .search(query): search(query)
        case nil: break
        }
    }

    func presentCatalog() {
        presentedLookup = nil
        selectedTab = .library
        isCatalogPresented = true
    }

    /// Every word looked up, in the Saved tab.
    func showHistory() {
        presentedLookup = nil
        selectedTab = .saved
        savedPath = []
        savedSection = .history
    }

    func presentImporter() {
        presentedLookup = nil
        selectedTab = .library
        isImporterPresented = true
    }
}

/// Pushes a word onto whichever navigation stack the view is in. Set by each tab's stack.
struct LookUpAction {
    var action: (String) -> Void

    func callAsFunction(_ word: String) {
        action(word)
    }
}

extension EnvironmentValues {
    @Entry var lookUp = LookUpAction { _ in }
}

extension View {
    /// Makes this stack handle `lookUp` and show `EntryView` for pushed words.
    func lookupDestination(path: Binding<[LookupTarget]>) -> some View {
        let lookUp = LookUpAction { word in
            path.wrappedValue.append(LookupTarget(word: word))
        }
        return navigationDestination(for: LookupTarget.self) { target in
            EntryView(word: target.word)
                .environment(\.lookUp, lookUp)
        }
        .environment(\.lookUp, lookUp)
    }
}
