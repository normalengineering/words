import DictKit
import Foundation

/// Composition root: builds every long-lived service once, with test doubles under UI tests.
@MainActor
final class AppServices {
    let library: LibraryService
    let catalog: CatalogService
    let navigation = NavigationCoordinator()
    let network = NetworkMonitor()

    init() {
        if UITestSupport.isActive {
            let root = FileManager.default.temporaryDirectory.appending(path: "uitest-\(UUID().uuidString)")
            let library = DictionaryLibrary(root: root.appending(path: "Dictionaries"))
            UITestSupport.seedDictionaries(into: library)
            self.library = LibraryService(
                library: library,
                downloader: UITestDownloader(),
                inbox: root.appending(path: "Inbox"),
                dropFolder: nil,
                undoWindow: UITestSupport.undoWindow
            )
            catalog = CatalogService(bundled: UITestSupport.catalog, cacheURL: nil, remoteURL: nil)
        } else {
            let library = DictionaryLibrary.shared(appGroup: SharedConstants.appGroup)
            self.library = LibraryService(
                library: library,
                downloader: BackgroundDownloader.shared,
                inbox: library.root.appending(path: "Inbox"),
                dropFolder: URL.documentsDirectory
            )
            catalog = CatalogService(
                bundled: CatalogService.loadBundled(),
                cacheURL: URL.cachesDirectory.appending(path: "catalog.json"),
                remoteURL: AppLinks.catalog
            )
        }
    }
}
