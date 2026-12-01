import DictKit
import Foundation

/// Composition root: builds every long-lived service once.
@MainActor
final class AppServices {
    let library: LibraryService
    let catalog: CatalogService
    let navigation = NavigationCoordinator()
    let network = NetworkMonitor()

    init() {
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
