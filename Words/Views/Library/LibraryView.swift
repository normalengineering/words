import DictKit
import UniformTypeIdentifiers
import SwiftUI

struct LibraryView: View {
    @Environment(LibraryService.self) private var library
    @Environment(NavigationCoordinator.self) private var navigation
    @State private var detailID: DictionaryID?

    var body: some View {
        @Bindable var navigation = navigation
        NavigationStack {
            List {
                if !library.installs.isEmpty {
                    Section("Installing") {
                        ForEach(library.installs) { install in
                            InstallRow(install: install)
                        }
                    }
                }

                if !library.dictionaries.isEmpty {
                    Section {
                        ForEach(library.dictionaries) { dictionary in
                            DictionaryRow(dictionary: dictionary) {
                                detailID = dictionary.id
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                removeButton(for: dictionary)
                            }
                            .contextMenu {
                                Button {
                                    detailID = dictionary.id
                                } label: {
                                    Label("Details", systemImage: "info.circle")
                                }
                                Button {
                                    library.setEnabled(!dictionary.isEnabled, for: dictionary.id)
                                } label: {
                                    dictionary.isEnabled
                                        ? Label("Turn Off", systemImage: "eye.slash")
                                        : Label("Turn On", systemImage: "eye")
                                }
                                Divider()
                                removeButton(for: dictionary)
                            }
                        }
                        .onMove { library.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { offsets in
                            let ids = offsets.map { library.dictionaries[$0].id }
                            withAnimation { ids.forEach { library.remove($0) } }
                        }
                    } header: {
                        Text("Dictionaries")
                    } footer: {
                        Text(footer)
                    }
                }

                Section {
                    Button {
                        navigation.isCatalogPresented = true
                    } label: {
                        Label("Get Dictionaries", systemImage: "arrow.down.circle")
                    }
                    .accessibilityIdentifier("library.getDictionaries")
                    Button {
                        navigation.isImporterPresented = true
                    } label: {
                        Label("Import from Files", systemImage: "folder")
                    }
                } footer: {
                    Text("Imports StarDict dictionaries (.ifo, .idx, .dict.dz) as files, folders, or .zip, .tar.gz and .tar.xz archives. You can also drop them into this app's folder in the Files app.")
                }
            }
            .removalUndoBanner()
            .navigationTitle("Library")
            .settingsToolbar()
            .toolbar {
                if !library.dictionaries.isEmpty {
                    EditButton()
                }
            }
            .navigationDestination(item: $detailID) { id in
                DictionaryDetailView(id: id)
            }
            .sheet(isPresented: $navigation.isCatalogPresented) {
                CatalogView()
            }
            .fileImporter(
                isPresented: $navigation.isImporterPresented,
                allowedContentTypes: [.item, .folder],
                allowsMultipleSelection: true
            ) { result in
                if case let .success(urls) = result {
                    Task { await library.importFiles(urls) }
                }
            }
        }
    }

    private func removeButton(for dictionary: InstalledDictionary) -> some View {
        Button(role: .destructive) {
            withAnimation { library.remove(dictionary.id) }
        } label: {
            Label("Remove", systemImage: "trash")
        }
    }

    private var footer: String {
        var text = String(localized: "Results appear in this order. Touch and hold to drag, or tap Edit.")
        if let available = library.availableCapacity {
            text += "\n" + String(localized: "\(library.totalSize.formattedFileSize) used · \(available.formattedFileSize) available")
        }
        return text
    }
}

/// A dictionary with an on/off switch. Details are behind the ⓘ button (as in Wi‑Fi settings),
/// so the switch and the row never compete for taps. Edit mode hides both for reordering.
private struct DictionaryRow: View {
    let dictionary: InstalledDictionary
    let showDetails: () -> Void

    @Environment(LibraryService.self) private var library
    @Environment(\.editMode) private var editMode

    private var isEditing: Bool { editMode?.wrappedValue.isEditing == true }

    var body: some View {
        HStack(spacing: 12) {
            LanguageBadge(code: dictionary.manifest.languages.from)
            VStack(alignment: .leading, spacing: 2) {
                Text(dictionary.name)
                    .foregroundStyle(dictionary.isEnabled ? .primary : .secondary)
                Text(dictionary.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !isEditing {
                Button(action: showDetails) {
                    Image(systemName: "info.circle")
                        .font(.title3)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Details for \(dictionary.name)")
                Toggle("Use \(dictionary.name)", isOn: Binding(
                    get: { dictionary.isEnabled },
                    set: { library.setEnabled($0, for: dictionary.id) }
                ))
                .labelsHidden()
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The headword language as a small monogram ("EN"), or a book when it's unknown.
private struct LanguageBadge: View {
    let code: String?

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.tint.opacity(0.14))
            .frame(width: 34, height: 34)
            .overlay {
                if let code, !code.isEmpty {
                    Text(DictionaryLanguages.base(code).uppercased())
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tint)
                        .minimumScaleFactor(0.6)
                } else {
                    Image(systemName: "book.closed")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .accessibilityHidden(true)
    }
}
