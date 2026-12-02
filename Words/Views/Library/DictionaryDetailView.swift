import DictKit
import SwiftUI

struct DictionaryDetailView: View {
    let id: DictionaryID

    @Environment(LibraryService.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let dictionary = library.dictionary(id) {
            form(for: dictionary)
        } else {
            ContentUnavailableView("Dictionary Removed", systemImage: "books.vertical")
        }
    }

    private func form(for dictionary: InstalledDictionary) -> some View {
        let manifest = dictionary.manifest
        let metadata = manifest.metadata
        return Form {
            Section {
                Toggle("Use in Search", isOn: Binding(
                    get: { dictionary.isEnabled },
                    set: { library.setEnabled($0, for: id) }
                ))
            } footer: {
                Text("Dictionaries that are off stay installed but aren't searched.")
            }

            Section("Details") {
                if let languages = manifest.languages.displayName {
                    LabeledContent("Language", value: languages)
                }
                LabeledContent("Words", value: manifest.entryCount.formatted())
                if manifest.synonymCount > 0 {
                    LabeledContent("Alternate Forms", value: manifest.synonymCount.formatted())
                }
                LabeledContent("Size", value: manifest.sizeInBytes.formattedFileSize)
                if let collection = manifest.origin?.collection {
                    LabeledContent("Source", value: collection)
                }
                if let author = metadata.author {
                    LabeledContent("Author", value: author)
                }
                if let date = metadata.date {
                    LabeledContent("Date", value: date)
                }
                LabeledContent("Installed", value: manifest.installedAt.formatted(date: .abbreviated, time: .omitted))
            }

            if let description = metadata.description, !description.isEmpty {
                Section("About") {
                    Text(description)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }

            if let license = manifest.license, !license.isEmpty {
                Section("License") {
                    Text(license)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }

            if let website = manifest.origin?.homepage ?? metadata.website.flatMap(URL.init(string:)),
               let scheme = website.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                Section {
                    Link("Website", destination: website)
                }
            }

            Section {
                Button("Remove Dictionary", role: .destructive) {
                    dismiss()
                    withAnimation { library.remove(id) }
                }
            } footer: {
                Text("Frees \(manifest.sizeInBytes.formattedFileSize). You can undo right after.")
            }
        }
        .navigationTitle(dictionary.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
