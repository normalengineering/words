import SwiftUI

/// Puts the app's services in the environment and connects them to the app lifecycle.
struct AppContainer: View {
    let navigation: NavigationCoordinator

    var body: some View {
        ContentView(navigation: navigation)
            .environment(navigation)
            .onOpenURL { url in
                navigation.handle(url: url)
            }
    }
}
