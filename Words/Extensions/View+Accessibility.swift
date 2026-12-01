import SwiftUI

extension View {
    /// Extends a small glyph's tap area by `outset` on every side without moving it, so buttons
    /// smaller than 44 points still meet the minimum touch target. Apply to the button's label.
    func tapArea(outset: CGFloat) -> some View {
        padding(outset)
            .contentShape(.rect)
            .padding(-outset)
    }

    /// Slides in from `edge` and back out, or only fades when Reduce Motion is on.
    func slideTransition(from edge: Edge) -> some View {
        modifier(SlideTransition(edge: edge))
    }
}

private struct SlideTransition: ViewModifier {
    let edge: Edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity))
    }
}
