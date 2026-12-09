import AVFoundation
import CoreImage

public enum ComparisonError: Error, CustomStringConvertible {
    case missingFile(String)
    case noVideoTrack(String)

    public var description: String {
        switch self {
        case .missingFile(let n): return String(localized: "Il file \"\(n)\" non c'è più: la cartella della prova si svuota a ogni nuova prova.")
        case .noVideoTrack(let n): return String(localized: "\"\(n)\" non contiene una traccia video.")
        }
    }
}

/// Originale e copia sulla stessa linea del tempo, per un solo `AVPlayer`: le due tracce video partono
/// entrambe da zero (la verifica garantisce gli stessi istanti) e l'audio è quello dell'originale.
public final class ComparisonComposition {
    public let asset: AVComposition
    public let isHDR: Bool
    /// Dimensione del video raddrizzato (pixel non quadrati compresi).
    public let orientedSize: CGSize
    public let settings: ComparisonSettings
    private let instruction: ComparisonInstruction
    private let frameDuration: CMTime
    private let color: (primaries: String?, transfer: String?, matrix: String?)

    private init(asset: AVComposition, isHDR: Bool, orientedSize: CGSize, settings: ComparisonSettings,
                 instruction: ComparisonInstruction, frameDuration: CMTime, color: (String?, String?, String?)) {
        self.asset = asset; self.isHDR = isHDR; self.orientedSize = orientedSize; self.settings = settings
        self.instruction = instruction; self.frameDuration = frameDuration; self.color = color
    }

    public static func make(original: URL, copy: URL, settings: ComparisonSettings) async throws -> ComparisonComposition {
        for u in [original, copy] where !FileManager.default.fileExists(atPath: u.path) {
            throw ComparisonError.missingFile(u.lastPathComponent)
        }
        let oa = AVURLAsset(url: original), ca = AVURLAsset(url: copy)
        guard let ov = try await oa.loadTracks(withMediaType: .video).first else { throw ComparisonError.noVideoTrack(original.lastPathComponent) }
        guard let cv = try await ca.loadTracks(withMediaType: .video).first else { throw ComparisonError.noVideoTrack(copy.lastPathComponent) }
        let (oRange, oTransform, oNatural, oMinFrame) = try await ov.load(.timeRange, .preferredTransform, .naturalSize, .minFrameDuration)
        let (cRange, cTransform) = try await cv.load(.timeRange, .preferredTransform)
        let duration = CMTimeMinimum(oRange.duration, cRange.duration)

        let comp = AVMutableComposition()
        guard let ot = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let ct = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ComparisonError.noVideoTrack(original.lastPathComponent)
        }
        try ot.insertTimeRange(CMTimeRange(start: oRange.start, duration: duration), of: ov, at: .zero)
        try ct.insertTimeRange(CMTimeRange(start: cRange.start, duration: duration), of: cv, at: .zero)
        // audio dell'originale, sulla stessa linea del tempo del video (senza audio il confronto funziona lo stesso)
        let shown = CMTimeRange(start: oRange.start, duration: duration)
        for a in try await oa.loadTracks(withMediaType: .audio) {
            guard let r = try? await a.load(.timeRange) else { continue }
            let part = r.intersection(shown)
            guard part.duration > .zero, let at = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            try? at.insertTimeRange(part, of: a, at: part.start - oRange.start)
        }

        let info = try await VideoTranscoder.probe(url: original)
        let box = CGRect(origin: .zero, size: oNatural).applying(oTransform)
        let oriented = CGSize(width: abs(box.width).rounded(), height: abs(box.height).rounded())
        // spazio colore della composizione: quello del video, BT.709 se non è etichettato (come lo mostra il player)
        let tags = [kCVImageBufferColorPrimariesKey as String: info.colorPrimaries ?? (kCVImageBufferColorPrimaries_ITU_R_709_2 as String),
                    kCVImageBufferTransferFunctionKey as String: info.transferFunction ?? (kCVImageBufferTransferFunction_ITU_R_709_2 as String),
                    kCVImageBufferYCbCrMatrixKey as String: info.yCbCrMatrix ?? (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)]
        let space = CVImageBufferCreateColorSpaceFromAttachments(tags as CFDictionary)?.takeRetainedValue()
            ?? CGColorSpace(name: info.isHDR ? CGColorSpace.itur_2100_HLG : CGColorSpace.itur_709)!
        let ins = ComparisonInstruction(
            timeRange: CMTimeRange(start: .zero, duration: duration), originalID: ot.trackID, copyID: ct.trackID,
            originalOrientation: ComparisonInstruction.orientation(for: oTransform),
            copyOrientation: ComparisonInstruction.orientation(for: cTransform),
            orientedSize: oriented, settings: settings, colorSpace: space, colorAttachments: tags)
        let frame = oMinFrame.isValid && oMinFrame > .zero ? oMinFrame : CMTime(value: 1, timescale: 30)
        return ComparisonComposition(asset: comp, isHDR: info.isHDR, orientedSize: oriented, settings: settings, instruction: ins,
                                     frameDuration: frame, color: (tags[kCVImageBufferColorPrimariesKey as String],
                                                                   tags[kCVImageBufferTransferFunctionKey as String],
                                                                   tags[kCVImageBufferYCbCrMatrixKey as String]))
    }

    /// Una composizione video nuova con le impostazioni correnti: riassegnarla all'`AVPlayerItem`
    /// fa ridisegnare anche il fotogramma in pausa.
    public func videoComposition() -> AVVideoComposition {
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = isHDR ? ComparisonCompositorHDR.self : ComparisonCompositor.self
        vc.frameDuration = frameDuration
        // i tempi dei fotogrammi sono quelli dell'originale (anche a cadenza variabile): un passo è un fotogramma vero
        vc.sourceTrackIDForFrameTiming = instruction.originalID
        vc.renderSize = CompareLayout.renderSize(source: orientedSize, mode: settings.snapshot.mode)
        vc.instructions = [instruction]
        if let p = color.primaries { vc.colorPrimaries = p }
        if let t = color.transfer { vc.colorTransferFunction = t }
        if let m = color.matrix { vc.colorYCbCrMatrix = m }
        return vc
    }
}
