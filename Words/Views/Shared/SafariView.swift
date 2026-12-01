import SafariServices
import SwiftUI

struct WebLink: Identifiable {
    var url: URL
    var id: URL { url }
}

/// Opens web pages (Wiktionary, a dictionary's website) without leaving the app.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context _: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_: SFSafariViewController, context _: Context) {}
}
