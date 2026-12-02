import SwiftUI

extension View {
    /// The Settings button every tab shows.
    func settingsToolbar() -> some View {
        modifier(SettingsToolbarModifier())
    }
}

private struct SettingsToolbarModifier: ViewModifier {
    @Environment(NavigationCoordinator.self) private var navigation

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    navigation.isSettingsPresented = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("nav.settings")
            }
        }
    }
}
