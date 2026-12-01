import DictKitUI
import SwiftUI

/// A word opened from a link or a Shortcut, shown over whatever tab you were on.
struct LookupSheet: View {
    let word: String
    @State private var path: [LookupTarget] = []

    var body: some View {
        NavigationStack(path: $path) {
            EntryView(word: word)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        CloseButton()
                    }
                }
                .lookupDestination(path: $path)
        }
    }
}
