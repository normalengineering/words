import DictKit
import DictKitUI
import SwiftUI

/// Get Dictionaries: suggestions for your languages, all of Wiktionary, and every language.
struct CatalogView: View {
    @Environment(CatalogService.self) private var catalog
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    browse
                } else {
                    let results = catalog.search(query)
                    ForEach(results) { CatalogRow(entry: $0) }
                    if results.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Language or Dictionary")
            .navigationTitle("Get Dictionaries")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    CloseButton()
                }
            }
            .task { await catalog.refreshIfNeeded() }
        }
        // On the stack, so Undo shows over the Wiktionary and language lists too.
        .removalUndoBanner()
    }

    @ViewBuilder
    private var browse: some View {
        let suggested = catalog.suggested()
        if !suggested.isEmpty {
            Section {
                ForEach(suggested) { CatalogRow(entry: $0) }
            } header: {
                Text("Suggested for You")
            } footer: {
                Text("Based on your device languages.")
            }
        }

        Section {
            NavigationLink {
                CatalogListView(title: String(localized: "Wiktionary"), entries: catalog.wiktionary)
            } label: {
                LabeledContent {
                    Text(catalog.wiktionary.count.formatted())
                } label: {
                    Label("Wiktionary", systemImage: "globe")
                }
            }
        } footer: {
            Text("The free dictionary anyone can edit, in dozens of languages.")
        }

        Section("Languages") {
            ForEach(catalog.languageGroups) { group in
                NavigationLink {
                    CatalogListView(title: group.name, entries: group.entries)
                } label: {
                    LabeledContent(group.name, value: group.entries.count.formatted())
                }
            }
        }

        if let attribution = catalog.catalog.attribution {
            Section {} footer: {
                Text(attribution)
            }
        }
    }
}

struct CatalogListView: View {
    let title: String
    let entries: [CatalogEntry]
    @State private var query = ""

    private var filtered: [CatalogEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.name.localizedStandardContains(query) || $0.summary.localizedStandardContains(query)
        }
    }

    var body: some View {
        List(filtered) { CatalogRow(entry: $0) }
            .searchable(text: $query, prompt: "Filter")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct CatalogRow: View {
    let entry: CatalogEntry
    @Environment(LibraryService.self) private var library

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(entry.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let license = entry.license, !license.isEmpty {
                    Text(license)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            InstallButton(entry: entry)
        }
        .accessibilityElement(children: .contain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if isInstalled {
                RemoveDownloadButton(entry: entry, title: "Remove")
            }
        }
        .contextMenu {
            if isInstalled {
                RemoveDownloadButton(entry: entry)
            }
        }
    }

    private var isInstalled: Bool { library.state(for: entry) == .installed }
}

private struct RemoveDownloadButton: View {
    let entry: CatalogEntry
    var title: LocalizedStringKey = "Remove Download"
    @Environment(LibraryService.self) private var library

    var body: some View {
        Button(role: .destructive) {
            withAnimation { library.removeDownload(of: entry) }
        } label: {
            Label(title, systemImage: "trash")
        }
    }
}

/// App Store–style: Get → progress ring (tap to stop) → installed checkmark. The checkmark opens a
/// menu with Remove Download, so an accidental Get is two taps to undo.
struct InstallButton: View {
    @Environment(LibraryService.self) private var library
    let entry: CatalogEntry

    var body: some View {
        switch library.state(for: entry) {
        case .notInstalled:
            getButton("Get", accessibilityLabel: "Get \(entry.name)")
        case .installed:
            Menu {
                let installed = library.dictionaries.filter { $0.manifest.origin?.catalogID == entry.id }
                Toggle(isOn: Binding(
                    get: { installed.allSatisfy(\.isEnabled) },
                    set: { isOn in installed.forEach { library.setEnabled(isOn, for: $0.id) } }
                )) {
                    Label("Use in Search", systemImage: "magnifyingglass")
                }
                RemoveDownloadButton(entry: entry)
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
            }
            .accessibilityLabel("Installed")
            .accessibilityHint("Shows the option to remove this dictionary")
        case let .inProgress(.downloading(fraction)):
            Button {
                library.cancel(entry.id)
            } label: {
                ProgressRing(fraction: fraction)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Download")
            .accessibilityValue(fraction?.formatted(.percent.precision(.fractionLength(0))) ?? "")
        case .inProgress(.installing):
            ProgressView()
                .accessibilityLabel("Building index")
        case .inProgress(.failed):
            getButton("Retry", accessibilityLabel: "Retry \(entry.name)")
        }
    }

    private func getButton(_ title: LocalizedStringKey, accessibilityLabel: LocalizedStringKey) -> some View {
        GetButton(entry: entry) { Text(title) }
            .capsuleButtonStyle()
            .controlSize(.small)
            .accessibilityLabel(accessibilityLabel)
    }
}

private struct ProgressRing: View {
    let fraction: Double?

    var body: some View {
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(fraction ?? 0.04, 0.04))
                .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: fraction)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(.tint)
                .frame(width: 8, height: 8)
        }
        .frame(width: 26, height: 26)
        .padding(4)
        .tapArea(outset: 5)
    }
}
