import Foundation

enum AppTab: String, CaseIterable, Hashable {
    case search
    case saved
    case library

    var title: LocalizedStringResource {
        switch self {
        case .search: "Search"
        case .saved: "Saved"
        case .library: "Library"
        }
    }

    var systemImage: String {
        switch self {
        case .search: "magnifyingglass"
        case .saved: "star"
        case .library: "books.vertical"
        }
    }
}

/// The two lists in the Saved tab.
enum SavedSection: String, CaseIterable, Hashable {
    case saved
    case history
}
