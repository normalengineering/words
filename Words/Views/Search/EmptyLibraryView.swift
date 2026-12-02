import DictKit
import SwiftUI

/// First launch: one tap gets a Wiktionary dictionary in your language.
struct EmptyLibraryView: View {
    @Environment(LibraryService.self) private var library
    @Environment(CatalogService.self) private var catalog
    @Environment(NavigationCoordinator.self) private var navigation

    var body: some View {
        ContentUnavailableView {
            Label("No Dictionaries", systemImage: "books.vertical")
        } description: {
            Text("Download Wiktionary and other free dictionaries, or import your own StarDict dictionaries.")
        } actions: {
            // One stack, so the actions stay together instead of spreading over the screen.
            VStack(spacing: 20) {
                if let starter = catalog.starter(), library.state(for: starter) != .installed {
                    RecommendedStarter(entry: starter)
                }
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
}

/// The download most people want, labeled and on its own card so the other options read as
/// alternatives. It holds the screen's only prominent button.
private struct RecommendedStarter: View {
    let entry: CatalogEntry

    @Environment(LibraryService.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Recommended")
                .font(.footnote.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.tint)
            Text(entry.name)
                .font(.headline)
            Text(entry.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Group {
                switch library.state(for: entry) {
                case .inProgress(.failed(let message)):
                    VStack(alignment: .leading, spacing: 12) {
                        InstallStatusLabel(phase: .failed(message))
                        getButton("Retry", accessibilityLabel: "Retry \(entry.name)")
                    }
                case let .inProgress(phase):
                    InstallStatusLabel(phase: phase, waitsForWiFi: waitsForWiFi)
                case .notInstalled, .installed:
                    getButton("Get", accessibilityLabel: "Get \(entry.name)")
                }
            }
            .padding(.top, 12)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 24))
        .containerRelativeFrame(.horizontal) { width, _ in min(width - 48, 400) }
    }

    private var waitsForWiFi: Bool {
        library.installs.first { $0.id == entry.id }?.waitsForWiFi ?? false
    }

    private func getButton(_ title: LocalizedStringKey, accessibilityLabel: LocalizedStringKey) -> some View {
        GetButton(entry: entry) {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .capsuleButtonStyle(prominent: true)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("empty.getStarter")
    }
}
