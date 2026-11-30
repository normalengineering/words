#if os(iOS)
    import DictKit
    import SwiftUI
    import WebKit

    /// Shows an `EntryPage` in a locked-down web view: no JavaScript from content, no network
    /// (the page's CSP), dictionary resources served from disk, and every link tap intercepted.
    public struct DefinitionWebView: UIViewRepresentable {
        public var html: String
        public var library: DictionaryLibrary
        /// Space under translucent bars. Pass the container's safe area and ignore it on this view,
        /// so text starts below the navigation bar but scrolls underneath it.
        public var contentInsets: EdgeInsets
        public var onLookUp: (String) -> Void
        public var onOpenURL: (URL) -> Void
        /// Called with `true` once the page's headword has scrolled under the navigation bar, so
        /// the bar can show the word instead.
        public var onHeadwordHidden: ((Bool) -> Void)?

        public init(
            html: String,
            library: DictionaryLibrary,
            contentInsets: EdgeInsets = EdgeInsets(),
            onLookUp: @escaping (String) -> Void,
            onOpenURL: @escaping (URL) -> Void,
            onHeadwordHidden: ((Bool) -> Void)? = nil
        ) {
            self.html = html
            self.library = library
            self.contentInsets = contentInsets
            self.onLookUp = onLookUp
            self.onOpenURL = onOpenURL
            self.onHeadwordHidden = onHeadwordHidden
        }

        public func makeCoordinator() -> Coordinator {
            Coordinator(parent: self)
        }

        public func makeUIView(context: Context) -> WKWebView {
            let configuration = WKWebViewConfiguration()
            configuration.setURLSchemeHandler(
                context.coordinator.resourceHandler,
                forURLScheme: DefinitionRenderer.resourceScheme
            )
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.websiteDataStore = .nonPersistent()
            configuration.dataDetectorTypes = []
            configuration.allowsInlineMediaPlayback = true

            let webView = DefinitionPageView(frame: .zero, configuration: configuration)
            webView.navigationDelegate = context.coordinator
            webView.isOpaque = false
            webView.backgroundColor = .clear
            webView.scrollView.backgroundColor = .clear
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            webView.isFindInteractionEnabled = true
            webView.allowsLinkPreview = false
            webView.onDefine = { [weak coordinator = context.coordinator] text in
                coordinator?.parent.onLookUp(text)
            }
            let coordinator = context.coordinator
            coordinator.scrollObservation = webView.scrollView.observe(\.contentOffset) { [weak coordinator] scrollView, _ in
                MainActor.assumeIsolated { coordinator?.scrolled(scrollView) }
            }
            return webView
        }

        public func updateUIView(_ webView: WKWebView, context: Context) {
            let coordinator = context.coordinator
            coordinator.isUpdatingView = true
            defer { coordinator.isUpdatingView = false }
            coordinator.parent = self
            let libraryChanged = coordinator.resourceHandler.library.root != library.root
            coordinator.resourceHandler.library = library
            applyInsets(to: webView.scrollView)
            guard coordinator.loadedHTML != html || libraryChanged else { return }
            coordinator.loadedHTML = html
            coordinator.reloadedHTML = nil
            webView.scrollView.contentOffset = CGPoint(x: 0, y: -webView.scrollView.contentInset.top)
            coordinator.scrolled(webView.scrollView)
            webView.loadHTMLString(html, baseURL: nil)
        }

        private func applyInsets(to scrollView: UIScrollView) {
            let insets = UIEdgeInsets(top: contentInsets.top, left: 0, bottom: contentInsets.bottom, right: 0)
            guard scrollView.contentInset != insets else { return }
            let wasAtTop = scrollView.contentOffset.y <= -scrollView.contentInset.top + 1
            scrollView.contentInset = insets
            scrollView.verticalScrollIndicatorInsets = insets
            if wasAtTop {
                scrollView.contentOffset = CGPoint(x: 0, y: -insets.top)
            }
        }

        @MainActor
        public final class Coordinator: NSObject, WKNavigationDelegate {
            var parent: DefinitionWebView
            let resourceHandler: ResourceSchemeHandler
            var loadedHTML: String?
            /// The page reloaded after WebKit's content process ended, so a page that crashes it
            /// isn't reloaded over and over.
            var reloadedHTML: String?
            var scrollObservation: NSKeyValueObservation?
            var isUpdatingView = false
            private var isHeadwordHidden = false

            /// The large headword is about this tall; past it, the title belongs in the bar.
            private static let headwordHeight: CGFloat = 52

            func scrolled(_ scrollView: UIScrollView) {
                let hidden = scrollView.contentOffset.y + scrollView.contentInset.top > Self.headwordHeight
                guard hidden != isHeadwordHidden else { return }
                isHeadwordHidden = hidden
                if isUpdatingView {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.parent.onHeadwordHidden?(self.isHeadwordHidden)
                    }
                } else {
                    parent.onHeadwordHidden?(hidden)
                }
            }

            init(parent: DefinitionWebView) {
                self.parent = parent
                resourceHandler = ResourceSchemeHandler(library: parent.library)
            }

            public func webView(
                _ webView: WKWebView,
                decidePolicyFor action: WKNavigationAction
            ) async -> WKNavigationActionPolicy {
                guard let url = action.request.url else { return .cancel }
                switch LinkAction(url: url, isUserAction: action.navigationType == .linkActivated) {
                case .load:
                    return action.targetFrame?.isMainFrame == true ? .allow : .cancel
                case let .lookUp(word):
                    parent.onLookUp(word)
                case let .open(external):
                    parent.onOpenURL(external)
                case .ignore:
                    break
                }
                return .cancel
            }

            /// Without a reload the page stays blank, e.g. after WebKit crashes in text drawing.
            public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
                guard let loadedHTML, reloadedHTML != loadedHTML else { return }
                reloadedHTML = loadedHTML
                webView.loadHTMLString(loadedHTML, baseURL: nil)
            }
        }
    }

    /// Adds "Define" to the text selection menu so any word in a definition can be looked up.
    final class DefinitionPageView: WKWebView {
        var onDefine: ((String) -> Void)?

        override func buildMenu(with builder: any UIMenuBuilder) {
            super.buildMenu(with: builder)
            guard builder.system == .context else { return }
            let define = UIAction(
                title: String(localized: "Define"),
                image: UIImage(systemName: "character.book.closed")
            ) { [weak self] _ in
                // Allowed with content JavaScript off: app-evaluated scripts still run.
                self?.evaluateJavaScript("window.getSelection()?.toString() ?? ''") { result, _ in
                    guard let text = result as? String else { return }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    self?.onDefine?(trimmed)
                }
            }
            builder.insertChild(UIMenu(options: .displayInline, children: [define]), atStartOfMenu: .root)
        }
    }

    /// Serves `ndres://<dictionary-id>/<path>` from that dictionary's `res/` folder.
    @MainActor
    final class ResourceSchemeHandler: NSObject, WKURLSchemeHandler {
        var library: DictionaryLibrary
        private var inFlight: [ObjectIdentifier: Task<Void, Never>] = [:]

        init(library: DictionaryLibrary) {
            self.library = library
        }

        func webView(_: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url,
                  let file = ResourceLoader.resolve(url: url, in: library)
            else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let id = ObjectIdentifier(task)
            let mimeType = ResourceLoader.mimeType(for: file)
            inFlight[id] = Task(priority: .userInitiated) { [weak self] in
                let data = await ResourceLoader.load(file: file)
                guard let self, self.inFlight.removeValue(forKey: id) != nil, !Task.isCancelled else { return }
                guard let data else {
                    task.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                task.didReceive(URLResponse(url: url, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            }
        }

        func webView(_: WKWebView, stop task: any WKURLSchemeTask) {
            inFlight.removeValue(forKey: ObjectIdentifier(task))?.cancel()
        }
    }
#endif
