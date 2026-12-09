import AVFoundation
import CoreGraphics

/// How to show original and copy in the comparison.
public enum CompareMode: String, CaseIterable, Sendable {
    case sideBySide   // originale a sinistra, copia a destra
    case wipe         // a single image split by a wipe
}

/// Comparison geometry, shared by the compositor and the view.
/// Areas are in image coordinates with the origin **at the top left**.
public enum CompareLayout {
    /// Longest side of the composed frame: beyond it, the composition becomes too heavy to play.
    public static let maxRenderDimension: CGFloat = 4096

    /// Size of the composed frame; `source` is the size of the already straightened video.
    public static func renderSize(source: CGSize, mode: CompareMode) -> CGSize {
        let raw = mode == .sideBySide ? CGSize(width: source.width * 2, height: source.height) : source
        let scale = min(1, maxRenderDimension / max(raw.width, raw.height, 1))
        func even(_ v: CGFloat) -> CGFloat { max(2, (v * scale / 2).rounded() * 2) }
        return CGSize(width: even(raw.width), height: even(raw.height))
    }

    /// Centre (normalized 0…1) clamped so that the magnified area stays inside the image.
    public static func clampedCenter(_ c: CGPoint, zoom: CGFloat) -> CGPoint {
        let half = 1 / (2 * max(zoom, 1))
        return CGPoint(x: min(max(c.x, half), 1 - half), y: min(max(c.y, half), 1 - half))
    }

    /// Area of `source` to show at zoom `zoom` around `center`.
    public static func viewport(source: CGSize, zoom: CGFloat, center: CGPoint) -> CGRect {
        let z = max(zoom, 1)
        let c = clampedCenter(center, zoom: z)
        let w = source.width / z, h = source.height / z
        return CGRect(x: c.x * source.width - w / 2, y: c.y * source.height - h / 2, width: w, height: h)
    }

    /// New centre after dragging `drag` points on a pane of `paneSize` points.
    public static func pannedCenter(from c: CGPoint, drag: CGSize, paneSize: CGSize, zoom: CGFloat) -> CGPoint {
        let z = max(zoom, 1)
        guard paneSize.width > 0, paneSize.height > 0 else { return clampedCenter(c, zoom: z) }
        return clampedCenter(CGPoint(x: c.x - drag.width / (paneSize.width * z),
                                     y: c.y - drag.height / (paneSize.height * z)), zoom: z)
    }

    /// Where the video appears inside the view (aspect ratio kept).
    public static func displayedRect(content: CGSize, in bounds: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: content, insideRect: bounds)
    }

    /// Wipe position (0…1) for an x in the view.
    public static func wipeFraction(x: CGFloat, in displayed: CGRect) -> CGFloat {
        guard displayed.width > 0 else { return 0.5 }
        return min(max((x - displayed.minX) / displayed.width, 0), 1)
    }
}
