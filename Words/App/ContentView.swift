import SwiftUI

struct ContentView: View {
    @Bindable var navigation: NavigationCoordinator
    @Environment(LibraryService.self) private var library

    var body: some View {
        tabs
            .minimizesTabBarOnScroll()
            .installProgressAccessory(library.installs.filter(\.isActive))
            .sheet(item: $navigation.presentedLookup) { target in
                LookupSheet(word: target.word)
            }
    }

    /// iOS 18's `Tab` API, so the tab bar becomes a sidebar on iPad; iOS 17 has only tab items.
    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: $navigation.selectedTab) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    Tab(value: tab) {
                        content(for: tab)
                    } label: {
                        label(for: tab)
                    }
                    .badge(badge(for: tab))
                }
            }
            .tabViewStyle(.sidebarAdaptable)
        } else {
            TabView(selection: $navigation.selectedTab) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    content(for: tab)
                        .tabItem { label(for: tab) }
                        .tag(tab)
                        .badge(badge(for: tab))
                }
            }
        }
    }

    /// Each tab's root screen. Filled in as the Saved screen lands.
    @ViewBuilder
    private func content(for tab: AppTab) -> some View {
        switch tab {
        case .search:
            SearchView()
        case .library:
            LibraryView()
        case .saved:
            NavigationStack {
                ContentUnavailableView {
                    label(for: tab)
                }
            }
        }
    }

    /// Installs in progress, on the Library tab. Zero shows no badge.
    private func badge(for tab: AppTab) -> Int {
        tab == .library ? library.installs.count : 0
    }

    private func label(for tab: AppTab) -> some View {
        Label {
            Text(tab.title)
        } icon: {
            Image(systemName: tab.systemImage)
        }
    }
}
