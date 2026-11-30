import DictKit
import Foundation

/// What tapping or loading a URL inside a definition page does.
enum LinkAction: Equatable, Sendable {
    case load
    case lookUp(String)
    case open(URL)
    case ignore

    init(url: URL, isUserAction: Bool) {
        let scheme = url.scheme?.lowercased()
        switch scheme {
        case "about":
            // Compared as text: WebKit's URLs are NSURLs, which have no path or fragment for
            // "about:blank", so `url.path` is "" and the page itself would be cancelled.
            let address = url.absoluteString.lowercased()
            let page = address.prefix { $0 != "#" }
            // The page loads; a tap only follows its in-page anchors ("#etymology").
            self = page == "about:blank" && (!isUserAction || page.count < address.count) ? .load : .ignore
        case DefinitionRenderer.lookupScheme:
            // Strip "bword:" and an optional "//", then trim unencoded "/" before decoding so
            // percent-encoded slashes in headwords like "/term" survive.
            var raw = Substring(url.absoluteString.drop { $0 != ":" }.dropFirst())
            if raw.hasPrefix("//") { raw = raw.dropFirst(2) }
            let trimmedRaw = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let word = (trimmedRaw.removingPercentEncoding ?? trimmedRaw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Only from a tap: a definition can't start lookups by itself.
            self = word.isEmpty || !isUserAction ? .ignore : .lookUp(word)
        case "http", "https":
            let hasHost = !(url.host(percentEncoded: false)?.isEmpty ?? true)
            self = isUserAction && hasHost ? .open(url) : .ignore
        case "mailto":
            let remainder = url.absoluteString.drop { $0 != ":" }.dropFirst()
            let hasAddress = !remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            self = isUserAction && hasAddress ? .open(url) : .ignore
        default:
            self = .ignore
        }
    }
}
