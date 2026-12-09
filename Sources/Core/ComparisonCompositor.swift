import AVFoundation
import CoreImage

/// Impostazioni del confronto, lette dal compositore a ogni fotogramma e cambiate dalla vista.
public final class ComparisonSettings: @unchecked Sendable {
    public struct Snapshot: Sendable, Equatable {
        public var mode: CompareMode = .sideBySide
        public var wipe: CGFloat = 0.5
        public var zoom: CGFloat = 1
        public var center = CGPoint(x: 0.5, y: 0.5)
        public init() {}
    }

    private let lock = NSLock()
    private var state: Snapshot

    public init(_ initial: Snapshot = Snapshot()) { state = initial }

    public var snapshot: Snapshot { lock.lock(); defer { lock.unlock() }; return state }

    public func update(_ body: (inout Snapshot) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&state)
    }
}

/// Istruzione unica per tutta la composizione: le due tracce e come raddrizzarle.
final class ComparisonInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let originalID: CMPersistentTrackID
    let copyID: CMPersistentTrackID
    let originalOrientation: CGImagePropertyOrientation
    let copyOrientation: CGImagePropertyOrientation
    /// Dimensione del video raddrizzato, con i pixel non quadrati già considerati.
    let orientedSize: CGSize
    let settings: ComparisonSettings
    let colorSpace: CGColorSpace
    /// Etichette di colore (primari, trasferimento, matrice) dei fotogrammi composti.
    let colorAttachments: [String: String]

    init(timeRange: CMTimeRange, originalID: CMPersistentTrackID, copyID: CMPersistentTrackID,
         originalOrientation: CGImagePropertyOrientation, copyOrientation: CGImagePropertyOrientation,
         orientedSize: CGSize, settings: ComparisonSettings, colorSpace: CGColorSpace, colorAttachments: [String: String]) {
        self.colorAttachments = colorAttachments
        self.timeRange = timeRange
        self.requiredSourceTrackIDs = [NSNumber(value: originalID), NSNumber(value: copyID)]
        self.originalID = originalID; self.copyID = copyID
        self.originalOrientation = originalOrientation; self.copyOrientation = copyOrientation
        self.orientedSize = orientedSize; self.settings = settings; self.colorSpace = colorSpace
    }

    /// Orientamento Core Image corrispondente alla rotazione del `preferredTransform` (le tracce specchiate non esistono nei video di Foto).
    static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (Int((atan2(t.b, t.a) * 180 / .pi).rounded()) + 360) % 360 {
        case 90: return .right
        case 180: return .down
        case 270: return .left
        default: return .up
        }
    }
}

/// Compositore del confronto: disegna originale e copia dello **stesso istante**, affiancati o divisi
/// dalla tendina, con lo stesso ingrandimento. Versione SDR (8 bit); per l'HDR c'è la sottoclasse.
public class ComparisonCompositor: NSObject, AVVideoCompositing {
    private let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAh])

    class var pixelFormat: OSType { kCVPixelFormatType_32BGRA }

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [Self.pixelFormat], kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [Self.pixelFormat], kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    public var supportsWideColorSourceFrames: Bool { true }
    public var supportsHDRSourceFrames: Bool { true }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let ins = request.videoCompositionInstruction as? ComparisonInstruction,
              let ob = request.sourceFrame(byTrackID: ins.originalID),
              let cb = request.sourceFrame(byTrackID: ins.copyID),
              let out = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "RollZipper.Confronto", code: 1,
                                         userInfo: [NSLocalizedDescriptionKey: String(localized: "Fotogramma del confronto non disponibile")]))
            return
        }
        let size = request.renderContext.size
        // i fotogrammi arrivano già nello spazio colore della composizione: letti e scritti nello stesso
        // spazio, i valori non cambiano (niente schiarimento degli scuri tra sRGB e BT.709)
        let opts: [CIImageOption: Any] = [.colorSpace: ins.colorSpace]
        let image = Self.compose(original: CIImage(cvPixelBuffer: ob, options: opts), copy: CIImage(cvPixelBuffer: cb, options: opts),
                                 instruction: ins, renderSize: size)
        context.render(image, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: ins.colorSpace)
        // senza etichette il fotogramma verrebbe letto come sRGB e i colori cambierebbero rispetto al video
        for (k, v) in ins.colorAttachments { CVBufferSetAttachment(out, k as CFString, v as CFString, .shouldPropagate) }
        request.finish(withComposedVideoFrame: out)
    }

    public func cancelAllPendingVideoCompositionRequests() {}

    /// Il fotogramma composto. Core Image ha l'origine in basso a sinistra: le zone di `CompareLayout`
    /// (origine in alto a sinistra) vengono capovolte qui.
    static func compose(original: CIImage, copy: CIImage, instruction ins: ComparisonInstruction, renderSize: CGSize) -> CIImage {
        let s = ins.settings.snapshot
        let oriented = ins.orientedSize
        let vp = CompareLayout.viewport(source: oriented, zoom: s.zoom, center: s.center)
        let ciViewport = CGRect(x: vp.minX, y: oriented.height - vp.maxY, width: vp.width, height: vp.height)

        /// Raddrizza, porta alla dimensione orientata, ingrandisce la zona e la mette nel riquadro `pane`.
        func place(_ img: CIImage, _ orientation: CGImagePropertyOrientation, in pane: CGRect) -> CIImage {
            var i = img.oriented(orientation)
            i = i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY))
            i = i.transformed(by: CGAffineTransform(scaleX: oriented.width / max(i.extent.width, 1),
                                                    y: oriented.height / max(i.extent.height, 1)))
            let t = CGAffineTransform(translationX: -ciViewport.minX, y: -ciViewport.minY)
                .concatenating(CGAffineTransform(scaleX: pane.width / ciViewport.width, y: pane.height / ciViewport.height))
                .concatenating(CGAffineTransform(translationX: pane.minX, y: pane.minY))
            return i.clampedToExtent().transformed(by: t).cropped(to: pane)
        }

        let all = CGRect(origin: .zero, size: renderSize)
        let black = CIImage(color: .black).cropped(to: all)
        switch s.mode {
        case .sideBySide:
            let w = renderSize.width / 2
            let left = place(original, ins.originalOrientation, in: CGRect(x: 0, y: 0, width: w, height: renderSize.height))
            let right = place(copy, ins.copyOrientation, in: CGRect(x: w, y: 0, width: renderSize.width - w, height: renderSize.height))
            return left.composited(over: right).composited(over: black)
        case .wipe:
            let split = (min(max(s.wipe, 0), 1) * renderSize.width).rounded()
            let c = place(copy, ins.copyOrientation, in: all)
            let o = place(original, ins.originalOrientation, in: all).cropped(to: CGRect(x: 0, y: 0, width: split, height: renderSize.height))
            return o.composited(over: c).composited(over: black)
        }
    }
}

/// Compositore per i video HDR: fotogrammi a 16 bit in virgola mobile, nessuna perdita delle luci oltre il bianco.
public final class ComparisonCompositorHDR: ComparisonCompositor {
    override class var pixelFormat: OSType { kCVPixelFormatType_64RGBAHalf }
}
