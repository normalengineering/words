import SwiftUI

enum Symbols {
    /// iOS 26 uses a plain ellipsis for More; earlier versions use the circled one.
    static var more: String {
        if #available(iOS 26, *) { "ellipsis" } else { "ellipsis.circle" }
    }
}

/// iOS 26 features, used when available and skipped before. Keeping the availability checks
/// here keeps views free of `#available` branches.
extension View {
    @ViewBuilder
    func minimizesTabBarOnScroll() -> some View {
        if #available(iOS 26, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }

    /// Capsule buttons for content (empty states, rows). Liquid Glass is for controls floating
    /// above content, so these stay bordered on iOS 26 too.
    @ViewBuilder
    func capsuleButtonStyle(prominent: Bool = false) -> some View {
        if prominent {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    /// For controls floating above content, like the Undo banner: Liquid Glass on iOS 26, a
    /// raised card before. Not for content itself, which stays off glass.
    @ViewBuilder
    func floatingControlBackground(cornerRadius: CGFloat) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
        } else {
            background(
                Color(.secondarySystemGroupedBackground),
                in: .rect(cornerRadius: cornerRadius)
            )
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }

    /// On iOS 26.1+, shows install progress above the tab bar in every tab. Earlier versions show
    /// it in the Library tab only.
    @ViewBuilder
    func installProgressAccessory(_ installs: [LibraryService.Install]) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: !installs.isEmpty) {
                InstallAccessoryView(installs: installs)
            }
        } else {
            self
        }
    }
}
