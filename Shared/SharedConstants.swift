import Foundation

/// Values shared by the app and the Look Up extension.
nonisolated enum SharedConstants {
    static let appGroup = "group.org.normalengineering.words"
    static let urlScheme = "words"
}

/// `words://lookup?word=…` opens a word; `words://search?q=…` opens search.
nonisolated enum DeepLink: Equatable {
    case lookUp(String)
    case search(String)

    init?(url: URL) {
        guard url.scheme?.lowercased() == SharedConstants.urlScheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let items = components.queryItems ?? []
        func value(_ names: String...) -> String? {
            items.first { names.contains($0.name) }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        switch components.host?.lowercased() {
        case "lookup", "define":
            guard let word = value("word", "q"), !word.isEmpty else { return nil }
            self = .lookUp(word)
        case "search":
            self = .search(value("q", "word") ?? "")
        default:
            return nil
        }
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = SharedConstants.urlScheme
        switch self {
        case let .lookUp(word):
            components.host = "lookup"
            components.queryItems = [URLQueryItem(name: "word", value: word)]
        case let .search(query):
            components.host = "search"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        }
        return components.url!
    }
}
