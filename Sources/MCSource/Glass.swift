import SwiftUI

/// Liquid Glass where the system has it (macOS 26 and later), a matching material on macOS 15.
/// Toolbar, sidebar and menus get Liquid Glass from the system without extra code.
extension View {
    @ViewBuilder
    func glassPanel<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    /// For clickable pieces such as editor tabs: glass that reacts to the pointer, clear when not selected.
    @ViewBuilder
    func glassChip(isActive: Bool) -> some View {
        if #available(macOS 26, *) {
            glassEffect(isActive ? .regular.tint(.accentColor.opacity(0.3)).interactive() : .identity, in: .capsule)
        } else {
            background(isActive ? AnyShapeStyle(.selection.opacity(0.25)) : AnyShapeStyle(.clear), in: .capsule)
        }
    }

    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

/// Lets neighbouring glass shapes blend and share one rendering pass.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
