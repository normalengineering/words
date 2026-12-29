#if os(iOS)
    import SwiftUI

    /// Closes a sheet: the iOS 26 close button (an ✕ in glass), or "Done" before.
    public struct CloseButton: View {
        @Environment(\.dismiss) private var dismiss
        private let action: (() -> Void)?

        /// - Parameter action: What closing does. Dismisses the presentation when nil.
        public init(action: (() -> Void)? = nil) {
            self.action = action
        }

        public var body: some View {
            if #available(iOS 26, *) {
                Button(role: .close, action: close)
            } else {
                Button(action: close) { Text("Done", bundle: .module) }
            }
        }

        private func close() {
            if let action { action() } else { dismiss() }
        }
    }
#endif
