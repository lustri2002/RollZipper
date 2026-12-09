import SwiftUI

/// The icon's colours (light and dark variants in the asset catalog).
enum Palette {
    static let crimson = Color.accentColor
    static let gold = Color("Gold")
    static var background: LinearGradient {
        LinearGradient(colors: [Color("BackgroundTop"), Color("BackgroundBottom")],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// Compatibility layer: the only place in the app that uses the Liquid Glass APIs (macOS 26+).
// Below macOS 26 the same surfaces use translucent materials and classic button styles.

extension View {
    /// Glass surface with rounded corners (tiles, bars, cards).
    @ViewBuilder
    func glassSurface(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(.regular.tint(tint?.opacity(0.12)), in: .rect(cornerRadius: cornerRadius))
        } else {
            self
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .background((tint ?? .clear).opacity(0.08), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
        }
    }

    /// Glass capsule (labels, values over the video, control bar).
    @ViewBuilder
    func glassCapsule(tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(.regular.tint(tint?.opacity(0.12)), in: .capsule)
        } else {
            self
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
        }
    }

    /// Glass button; `prominent` for the main action (crimson).
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

/// Group of glass surfaces that blend together on macOS 26; elsewhere the content as is.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}
