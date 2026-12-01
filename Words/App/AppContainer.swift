import SwiftUI

/// Puts the app's services in the environment and connects them to the app lifecycle.
struct AppContainer: View {
    let services: AppServices

    var body: some View {
        let library = services.library
        let navigation = services.navigation
        ContentView(navigation: navigation)
            .environment(library)
            .environment(services.catalog)
            .environment(navigation)
            .environment(services.network)
            .task {
                await library.start()
            }
            .task {
                await services.network.monitor()
            }
            .onOpenURL { url in
                if url.isFileURL {
                    navigation.selectedTab = .library
                    Task { await library.importFiles([url]) }
                } else {
                    navigation.handle(url: url)
                }
            }
    }
}
