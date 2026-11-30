import SwiftData
import SwiftUI

@main
struct WordsApp: App {
    let modelContainer: ModelContainer
    @State private var navigation = NavigationCoordinator()

    init() {
        let schema = Schema([HistoryEntry.self, SavedWord.self])
        do {
            modelContainer = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema))
        } catch {
            // Rather than crash, run without History and Saved for this launch. The store on disk
            // is left alone so nothing is lost.
            modelContainer = try! ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            AppContainer(navigation: navigation)
        }
        .modelContainer(modelContainer)
    }
}
