import AVFoundation
import CoreGraphics

/// Come mostrare originale e copia nel confronto.
public enum CompareMode: String, CaseIterable, Sendable {
    case sideBySide   // originale a sinistra, copia a destra
    case wipe         // un'immagine sola divisa da una tendina
}

/// Geometria del confronto, comune al compositore e alla vista.
/// Le zone sono in coordinate dell'immagine con l'origine **in alto a sinistra**.
public enum CompareLayout {
    /// Lato più lungo del fotogramma composto: oltre, la composizione diventa troppo pesante da riprodurre.
    public static let maxRenderDimension: CGFloat = 4096

    /// Dimensione del fotogramma composto; `source` è la dimensione del video già raddrizzato.
    public static func renderSize(source: CGSize, mode: CompareMode) -> CGSize {
        let raw = mode == .sideBySide ? CGSize(width: source.width * 2, height: source.height) : source
        let scale = min(1, maxRenderDimension / max(raw.width, raw.height, 1))
        func even(_ v: CGFloat) -> CGFloat { max(2, (v * scale / 2).rounded() * 2) }
        return CGSize(width: even(raw.width), height: even(raw.height))
    }

    /// Centro (normalizzato 0…1) bloccato in modo che la zona ingrandita resti dentro l'immagine.
    public static func clampedCenter(_ c: CGPoint, zoom: CGFloat) -> CGPoint {
        let half = 1 / (2 * max(zoom, 1))
        return CGPoint(x: min(max(c.x, half), 1 - half), y: min(max(c.y, half), 1 - half))
    }

    /// Zona di `source` da mostrare con lo zoom `zoom` attorno a `center`.
    public static func viewport(source: CGSize, zoom: CGFloat, center: CGPoint) -> CGRect {
        let z = max(zoom, 1)
        let c = clampedCenter(center, zoom: z)
        let w = source.width / z, h = source.height / z
        return CGRect(x: c.x * source.width - w / 2, y: c.y * source.height - h / 2, width: w, height: h)
    }

    /// Nuovo centro dopo un trascinamento di `drag` punti su un riquadro di `paneSize` punti.
    public static func pannedCenter(from c: CGPoint, drag: CGSize, paneSize: CGSize, zoom: CGFloat) -> CGPoint {
        let z = max(zoom, 1)
        guard paneSize.width > 0, paneSize.height > 0 else { return clampedCenter(c, zoom: z) }
        return clampedCenter(CGPoint(x: c.x - drag.width / (paneSize.width * z),
                                     y: c.y - drag.height / (paneSize.height * z)), zoom: z)
    }

    /// Dove il video compare dentro la vista (proporzioni mantenute).
    public static func displayedRect(content: CGSize, in bounds: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: content, insideRect: bounds)
    }

    /// Posizione della tendina (0…1) per una x della vista.
    public static func wipeFraction(x: CGFloat, in displayed: CGRect) -> CGFloat {
        guard displayed.width > 0 else { return 0.5 }
        return min(max((x - displayed.minX) / displayed.width, 0), 1)
    }
}
