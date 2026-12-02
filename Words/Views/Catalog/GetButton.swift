import DictKit
import SwiftUI

/// Starts a catalog download, asking first when it's large and the connection is cellular or in
/// Low Data Mode (like the App Store), and refusing when there isn't room.
struct GetButton<Label: View>: View {
    let entry: CatalogEntry
    @ViewBuilder let label: () -> Label

    @Environment(LibraryService.self) private var library
    @Environment(NetworkMonitor.self) private var network
    @State private var isAskingAboutCellular = false
    @State private var isShowingNoRoom = false

    var body: some View {
        Button(action: get, label: label)
            .confirmationDialog(
                "Download “\(entry.name)”?",
                isPresented: $isAskingAboutCellular,
                titleVisibility: .visible
            ) {
                Button("Download Now") { library.download(entry, allowsCellular: true) }
                Button("Download on Wi‑Fi") { library.download(entry, allowsCellular: false) }
            } message: {
                Text(cellularMessage)
            }
            .alert("Not Enough Storage", isPresented: $isShowingNoRoom) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("“\(entry.name)” needs about \(size(library.requiredSpace(for: entry))) of free space. Delete dictionaries or other files, then try again.")
            }
    }

    private var cellularMessage: String {
        let size = size(entry.size)
        return network.isConstrained
            ? String(localized: "This is a \(size) download and Low Data Mode is on.")
            : String(localized: "This is a \(size) download over cellular.")
    }

    private func size(_ bytes: Int64?) -> String {
        bytes?.formattedFileSize ?? String(localized: "large")
    }

    private func get() {
        if !library.hasRoom(for: entry) {
            isShowingNoRoom = true
        } else if network.shouldAsk(beforeDownloading: entry.size) {
            isAskingAboutCellular = true
        } else {
            library.download(entry)
        }
    }
}
