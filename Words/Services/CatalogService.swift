import DictKit
import Foundation
import Observation

struct LanguageGroup: Identifiable, Hashable {
    var code: String
    var name: String
    var entries: [CatalogEntry]

    var id: String { code }
}

/// The downloadable dictionaries: bundled with the app, refreshed from GitHub when the catalog is
/// opened (at most a few times a day) so new dictionaries show up without an app update.
@MainActor
@Observable
final class CatalogService {
    private(set) var catalog: Catalog {
        didSet { DictionaryLanguages.catalogNames = catalog.languageNames }
    }
    private let cacheURL: URL?
    private let remoteURL: URL?
    /// When a catalog was last fetched and decoded. Failed attempts don't count.
    private var lastRefresh: Date?
    private var isRefreshing = false

    init(bundled: Catalog, cacheURL: URL?, remoteURL: URL?) {
        self.cacheURL = cacheURL
        self.remoteURL = remoteURL
        if let cacheURL, let data = try? Data(contentsOf: cacheURL), let cached = try? Catalog.decode(data),
           cached.isNewer(than: bundled) {
            catalog = cached
        } else {
            catalog = bundled
        }
        DictionaryLanguages.catalogNames = catalog.languageNames
    }

    static func loadBundled() -> Catalog {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? Catalog.decode(data)
        else { return Catalog(dictionaries: []) }
        return catalog
    }

    func refreshIfNeeded() async {
        guard let remoteURL, !isRefreshing else { return }
        if let lastRefresh, Date.now.timeIntervalSince(lastRefresh) < 6 * 60 * 60 { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // A failed request or an unreadable catalog doesn't count: try again the next time the
        // catalog opens.
        guard let (data, response) = try? await URLSession.shared.data(from: remoteURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let remote = try? Catalog.decode(data)
        else { return }
        lastRefresh = .now
        guard remote.isNewer(than: catalog) else { return }
        catalog = remote
        if let cacheURL { try? data.write(to: cacheURL, options: .atomic) }
    }

    var entries: [CatalogEntry] { catalog.dictionaries }

    /// Dictionaries for the languages this person reads, Wiktionary first.
    func suggested(for languageCodes: Set<String> = CatalogService.preferredLanguageCodes) -> [CatalogEntry] {
        Array(rankedSuggestions(for: languageCodes).prefix(8))
    }

    private func rankedSuggestions(for languageCodes: Set<String>) -> [CatalogEntry] {
        let primary = DictionaryLanguages.base(Locale.preferredLanguages.first ?? "en")
        return entries
            .filter { $0.matches(languageCodes: languageCodes) }
            .sorted { lhs, rhs in
                func rank(_ entry: CatalogEntry) -> Int {
                    var rank = entry.isWiktionary ? 0 : 2
                    if entry.from == entry.to, DictionaryLanguages.base(entry.from ?? "") == primary { rank -= 1 }
                    return rank
                }
                return (rank(lhs), -(lhs.entries ?? 0), lhs.name) < (rank(rhs), -(rhs.entries ?? 0), rhs.name)
            }
    }

    /// The one-tap download offered on first launch: the best suggestion known to be quick to get.
    func starter(for languageCodes: Set<String> = CatalogService.preferredLanguageCodes) -> CatalogEntry? {
        rankedSuggestions(for: languageCodes).first { entry in
            entry.size.map { $0 <= Self.starterSizeLimit } ?? false
        }
    }

    static let starterSizeLimit: Int64 = 50_000_000

    var wiktionary: [CatalogEntry] {
        entries.filter(\.isWiktionary)
    }

    /// Every dictionary grouped by headword language, sorted by localized language name.
    var languageGroups: [LanguageGroup] {
        Dictionary(grouping: entries) { DictionaryLanguages.base($0.from ?? "") }
            .map { code, entries in
                LanguageGroup(
                    code: code,
                    name: code.isEmpty ? String(localized: "Other") : DictionaryLanguages.name(for: code),
                    entries: entries.sorted { ($0.isWiktionary ? 0 : 1, $0.name) < ($1.isWiktionary ? 0 : 1, $1.name) }
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func search(_ text: String) -> [CatalogEntry] {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return entries.filter { entry in
            entry.name.localizedStandardContains(query)
                || DictionaryLanguages.name(for: entry.from).localizedStandardContains(query)
                || DictionaryLanguages.name(for: entry.to).localizedStandardContains(query)
                || entry.collection.localizedStandardContains(query)
        }
    }

    static var preferredLanguageCodes: Set<String> {
        var codes = Set(Locale.preferredLanguages.map { DictionaryLanguages.base($0) })
        if let current = Locale.current.language.languageCode?.identifier { codes.insert(current) }
        return codes
    }
}
