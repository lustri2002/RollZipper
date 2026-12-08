import SwiftUI

/// Colori dell'icona (varianti chiara e scura nell'asset catalog).
enum Palette {
    static let crimson = Color.accentColor
    static let gold = Color("Gold")
    static var background: LinearGradient {
        LinearGradient(colors: [Color("BackgroundTop"), Color("BackgroundBottom")],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// Strato di compatibilità: l'unico punto dell'app che usa le API di Liquid Glass (macOS 26+).
// Sotto macOS 26 le stesse superfici usano i materiali traslucidi e gli stili di pulsante classici.

extension View {
    /// Superficie di vetro con angoli arrotondati (riquadri, barre, schede).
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

    /// Capsula di vetro (etichette, valori sopra il video, barra dei controlli).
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

    /// Pulsante di vetro; `prominent` per l'azione principale (cremisi).
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

/// Gruppo di superfici di vetro che si fondono tra loro su macOS 26; altrove il contenuto così com'è.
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
