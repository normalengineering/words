import DictKit
import SwiftUI

extension View {
    /// Shows "Removed X · Undo" above the bottom edge while a removal can still be undone.
    func removalUndoBanner() -> some View {
        modifier(RemovalUndoBannerModifier())
    }
}

private struct RemovalUndoBannerModifier: ViewModifier {
    @Environment(LibraryService.self) private var library

    // An overlay, not a safe-area inset: the list keeps its layout while the row animates out,
    // and the bar floats above it like Mail's undo toast. Undo and the timer running out change
    // `recentlyRemoved` outside any `withAnimation`, so the animation follows its value: restored
    // rows slide back in and the bar slides away.
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if !library.recentlyRemoved.isEmpty {
                    RemovalUndoBanner()
                        .slideTransition(from: .bottom)
                }
            }
            .animation(.default, value: library.recentlyRemoved.map(\.id))
    }
}

private struct RemovalUndoBanner: View {
    @Environment(LibraryService.self) private var library

    private var message: String {
        let removed = library.recentlyRemoved
        return removed.count == 1
            ? String(localized: "Removed “\(removed[0].name)”")
            : String(localized: "Removed \(removed.count) Dictionaries")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
            Text(message)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Undo") {
                Task { await library.undoRemoval() }
            }
            .fontWeight(.semibold)
            .accessibilityIdentifier("library.undoRemove")
        }
        .font(.subheadline)
        .padding(.horizontal, 18)
        .frame(minHeight: 50)
        .floatingControlBackground(cornerRadius: 25)
        .padding(.horizontal)
        .padding(.bottom, 8)
        // When it appears and for each new removal, not when one is restored or drops off.
        .onChange(of: library.recentlyRemoved.map(\.id), initial: true) { previous, ids in
            guard let last = ids.last, previous == ids || !previous.contains(last) else { return }
            AccessibilityNotification.Announcement(String(localized: "\(message). Undo available.")).post()
        }
    }
}
