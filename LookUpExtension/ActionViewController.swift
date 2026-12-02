import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Look Up" in the share sheet: select a word in any app, tap Share → Look Up.
final class ActionViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let context = extensionContext
        Task { [weak self] in
            let text = await Self.selectedText(from: context?.inputItems as? [NSExtensionItem] ?? [])
            guard let self, !Task.isCancelled else { return }
            let host = UIHostingController(rootView: LookUpView(initialText: text) {
                context?.completeRequest(returningItems: nil)
            })
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }

    private static func selectedText(from items: [NSExtensionItem]) async -> String {
        for item in items {
            if let text = item.attributedContentText?.string, isUsable(text) {
                return text
            }
            for provider in item.attachments ?? [] where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier),
                   let text = extractText(from: loaded),
                   isUsable(text) {
                    return text
                }
            }
        }
        return ""
    }

    /// A selection to look up is a word or phrase, so larger shared text is skipped, and larger
    /// files aren't read into memory.
    private static let maxTextBytes = 64 * 1024

    private static func isUsable(_ text: String) -> Bool {
        text.utf8.count <= maxTextBytes && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func extractText(from item: any NSSecureCoding) -> String? {
        if let string = item as? String { return string }
        if let attributed = item as? NSAttributedString { return attributed.string }
        if let data = item as? Data {
            return decode(data)
        }
        if let url = item as? URL, url.isFileURL {
            // Reads one byte past the limit, so a larger file is caught without reading it all.
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: maxTextBytes + 1)).flatMap(decode)
        }
        return nil
    }

    private static func decode(_ data: Data) -> String? {
        guard data.count <= maxTextBytes else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
    }
}
