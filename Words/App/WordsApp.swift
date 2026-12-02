import AppIntents
import os
import SwiftData
import SwiftUI
import UIKit

private nonisolated let logger = Logger(subsystem: "org.normalengineering.words", category: "WordsApp")

@main
struct WordsApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    let modelContainer: ModelContainer
    let services = AppServices()

    init() {
        if UITestSupport.isActive, let bundleID = Bundle.main.bundleIdentifier {
            // Each UI test starts from default settings; launch arguments still override them.
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
            WordOfTheDayState.defaults.removePersistentDomain(forName: SharedConstants.appGroup)
        }
        let schema = Schema([HistoryEntry.self, SavedWord.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: UITestSupport.isActive)
        do {
            modelContainer = try ModelContainer(for: schema, configurations: configuration)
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
        AppDelegate.libraryService = services.library

        // For the App Intents' `@Dependency` properties.
        let navigation = services.navigation
        let library = services.library
        AppDependencyManager.shared.add(dependency: navigation)
        AppDependencyManager.shared.add(dependency: library)
    }

    var body: some Scene {
        WindowGroup {
            AppContainer(services: services)
        }
        .modelContainer(modelContainer)
        .onChange(of: scenePhase) { _, phase in
            // App-level scenePhase aggregates all windows, so `.background` fires only when
            // every scene is backgrounded and won't invalidate another window's Undo.
            switch phase {
            case .active: Task { await services.library.importDropFolder() }
            case .background: services.library.emptyTrash()
            default: break
            }
        }
    }
}

/// Only needed so background downloads can finish while the app isn't running.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static weak var libraryService: LibraryService?

    func application(
        _: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundDownloader.sessionIdentifier else { return completionHandler() }
        // Attach the delegate and reconnect the session synchronously so iOS can deliver events
        // even when relaunched in the background with no foreground scene.
        Self.libraryService?.attachDownloader()
        BackgroundDownloader.shared.handleBackgroundEvents(completionHandler: completionHandler)
    }
}
