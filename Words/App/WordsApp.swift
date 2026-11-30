import os
import SwiftData
import SwiftUI

private nonisolated let logger = Logger(subsystem: "org.normalengineering.words", category: "WordsApp")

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
            // is left alone so nothing is lost. An in-memory store with the same schema only fails
            // on a programming error, so that one is allowed to crash.
            logger.error("Failed to open the model store: \(error.localizedDescription, privacy: .public)")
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
