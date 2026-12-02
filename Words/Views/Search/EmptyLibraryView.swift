import SwiftUI

/// First launch: no dictionaries yet, so Search points to where to get them.
struct EmptyLibraryView: View {
    @Environment(NavigationCoordinator.self) private var navigation

    var body: some View {
        ContentUnavailableView {
            Label("No Dictionaries", systemImage: "books.vertical")
        } description: {
            Text("Download Wiktionary and other free dictionaries, or import your own StarDict dictionaries.")
        } actions: {
            // One stack, so the actions stay together instead of spreading over the screen.
            VStack(spacing: 12) {
                Button("Browse Dictionaries") {
                    navigation.presentCatalog()
                }
                Button("Import from Files") {
                    navigation.presentImporter()
                }
            }
        }
    }
}
