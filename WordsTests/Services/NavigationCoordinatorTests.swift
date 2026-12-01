import Foundation
@testable import Words
import Testing

@MainActor
struct NavigationCoordinatorTests {
    @Test func lookUpPresentsTheWordOverTheCurrentTab() {
        let navigation = NavigationCoordinator()
        navigation.selectedTab = .library
        navigation.lookUp("  serendipity\n")
        #expect(navigation.presentedLookup?.word == "serendipity")
        #expect(navigation.selectedTab == .library)

        navigation.lookUp("   ")
        #expect(navigation.presentedLookup?.word == "serendipity")
    }

    @Test func searchLinksOpenTheSearchTab() {
        let navigation = NavigationCoordinator()
        navigation.selectedTab = .saved
        navigation.searchPath = [LookupTarget(word: "x")]
        navigation.handle(url: DeepLink.search("ru").url)
        #expect(navigation.selectedTab == .search)
        #expect(navigation.searchQuery == "ru")
        #expect(navigation.searchPath.isEmpty)
    }

    @Test func lookupLinksPresentTheWord() {
        let navigation = NavigationCoordinator()
        navigation.handle(url: URL(string: "words://lookup?word=caf%C3%A9")!)
        #expect(navigation.presentedLookup?.word == "café")
    }

    @Test func showHistoryOpensTheHistoryListInSaved() {
        let navigation = NavigationCoordinator()
        navigation.lookUp("word")
        navigation.savedPath = [LookupTarget(word: "pushed")]
        navigation.showHistory()
        #expect(navigation.selectedTab == .saved)
        #expect(navigation.savedSection == .history)
        #expect(navigation.savedPath.isEmpty, "The list itself, not an entry pushed over it")
        #expect(navigation.presentedLookup == nil)
    }

    @Test func catalogAndImporterOpenOnTheLibraryTab() {
        let navigation = NavigationCoordinator()
        navigation.lookUp("word")
        navigation.presentImporter()
        #expect(navigation.selectedTab == .library)
        #expect(navigation.isImporterPresented)
        #expect(navigation.presentedLookup == nil, "The lookup sheet would cover the importer")

        navigation.selectedTab = .search
        navigation.presentCatalog()
        #expect(navigation.selectedTab == .library)
        #expect(navigation.isCatalogPresented)
    }
}
