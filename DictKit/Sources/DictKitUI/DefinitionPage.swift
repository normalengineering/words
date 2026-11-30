#if os(iOS)
    import DictKit
    import SwiftUI

    /// An entry page filling the screen under the navigation bar. The bar shows the word only
    /// once the page's large headword has scrolled away, like a large title collapsing.
    ///
    /// Takes finished HTML rather than a `LookupResponse`: build it once when the lookup returns
    /// (`EntryPage.html(for:)`), not on every view update.
    public struct DefinitionPage: View {
        private let word: String
        private let html: String
        private let library: DictionaryLibrary
        private let onLookUp: (String) -> Void
        private let onOpenURL: (URL) -> Void
        @State private var isHeadwordHidden = false

        public init(
            word: String,
            html: String,
            library: DictionaryLibrary,
            onLookUp: @escaping (String) -> Void,
            onOpenURL: @escaping (URL) -> Void
        ) {
            self.word = word
            self.html = html
            self.library = library
            self.onLookUp = onLookUp
            self.onOpenURL = onOpenURL
        }

        public var body: some View {
            GeometryReader { proxy in
                DefinitionWebView(
                    html: html,
                    library: library,
                    contentInsets: proxy.safeAreaInsets,
                    onLookUp: onLookUp,
                    onOpenURL: onOpenURL,
                    onHeadwordHidden: { isHeadwordHidden = $0 }
                )
                .ignoresSafeArea()
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(word)
                        .font(.headline)
                        .lineLimit(1)
                        .opacity(isHeadwordHidden ? 1 : 0)
                        .accessibilityHidden(!isHeadwordHidden)
                        .animation(.easeInOut(duration: 0.2), value: isHeadwordHidden)
                }
            }
        }
    }
#endif
