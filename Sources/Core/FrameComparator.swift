import Accelerate
import AVFoundation
import Foundation

/// Risultato del confronto di qualità tra originale e copia compressa.
public struct QualityMeasurement: Codable, Equatable {
    public var frames: Int
    public var meanPSNR: Double        // dB, luma
    public var lowPSNR: Double         // 5° percentile (scene peggiori)
    public var minPSNR: Double

    public static let identicalPSNR = 100.0
}

public enum CompareError: Error, CustomStringConvertible {
    case noVideoTrack(URL)
    case frameCountMismatch(Int, Int)
    case frameMisaligned(Double, Double)
    case geometryMismatch
    case unsupportedPixelFormat(OSType)
    case readerFailed(Error?)

    public var description: String {
        switch self {
        case .noVideoTrack(let u): return "nessuna traccia video in \(u.lastPathComponent)"
        case .frameCountMismatch(let a, let b): return "numero di fotogrammi diverso: \(a) vs \(b)"
        case .frameMisaligned(let a, let b): return String(format: "fotogrammi non allineati: %.4f s vs %.4f s", a, b)
        case .geometryMismatch: return "dimensioni dei fotogrammi diverse"
        case .unsupportedPixelFormat(let f): return "formato pixel non gestito: \(f)"
        case .readerFailed(let e): return "lettura fallita: \(e?.localizedDescription ?? "?")"
        }
    }
}

/// PSNR della luminanza calcolato **per indice di fotogramma** (SPEC RF-9).
/// Confrontare per timestamp accoppia fotogrammi sfasati e dà falsi negativi (vedi docs/ricerca-codec.md).
public enum FrameComparator {

    /// Confronta `reference` e `distorted` fotogramma per fotogramma.
    /// - Parameters:
    ///   - timeRange: intervallo nella timeline dell'originale.
    ///   - distortedIsSample: vero se `distorted` è un campione prodotto da quell'intervallo: AVAssetWriter
    ///     riporta l'inizio della sessione a 0, quindi il campione va letto per intero.
    ///   - stride: confronta un fotogramma ogni `stride` (1 = tutti).
    public static func measure(
        reference: URL,
        distorted: URL,
        timeRange: CMTimeRange? = nil,
        distortedIsSample: Bool = false,
        stride: Int = 1
    ) async throws -> QualityMeasurement {
        // un solo formato, deciso dall'originale: i due buffer vanno letti con lo stesso layout
        let pf = try await pixelFormat(for: reference)
        let refReader = try await makeReader(reference, timeRange: timeRange, pixelFormat: pf)
        let disReader = try await makeReader(distorted, timeRange: distortedIsSample ? nil : timeRange, pixelFormat: pf)
        // file intero: stessi timestamp. Campione: la timeline parte da 0, quindi lo scarto atteso è
        // l'inizio dell'intervallo; la prima coppia deve rispettarlo entro mezzo fotogramma, poi resta fisso.
        let expectedOffset = distortedIsSample ? (timeRange?.start.seconds ?? 0) : 0
        var offset: Double? = distortedIsSample ? nil : 0
        guard refReader.reader.startReading() else { throw CompareError.readerFailed(refReader.reader.error) }
        guard disReader.reader.startReading() else { throw CompareError.readerFailed(disReader.reader.error) }
        defer { refReader.reader.cancelReading(); disReader.reader.cancelReading() }

        var psnrs: [Double] = []
        var index = 0
        while true {
            let a = refReader.output.copyNextSampleBuffer()
            let b = disReader.output.copyNextSampleBuffer()
            if a == nil && b == nil { break }
            guard let a, let b else {
                // conta i fotogrammi rimasti per un messaggio preciso
                var ra = index + (a == nil ? 0 : 1), rb = index + (b == nil ? 0 : 1)
                while refReader.output.copyNextSampleBuffer() != nil { ra += 1 }
                while disReader.output.copyNextSampleBuffer() != nil { rb += 1 }
                throw CompareError.frameCountMismatch(ra, rb)
            }
            // la copia conserva i timestamp originali: ogni coppia deve avere lo stesso istante
            let ta = CMSampleBufferGetPresentationTimeStamp(a).seconds
            let tb = CMSampleBufferGetPresentationTimeStamp(b).seconds
            guard ta.isFinite, tb.isFinite else { throw CompareError.frameMisaligned(ta, tb) }
            if offset == nil {
                let frame = CMSampleBufferGetDuration(a).seconds
                let halfFrame = frame.isFinite && frame > 0 ? frame / 2 : 0.008
                guard abs((ta - tb) - expectedOffset) <= max(0.002, halfFrame) else {
                    throw CompareError.frameMisaligned(ta, tb + expectedOffset)
                }
                offset = ta - tb
            }
            if abs(ta - (tb + offset!)) > 0.002 { throw CompareError.frameMisaligned(ta, tb + offset!) }
            guard let pa = CMSampleBufferGetImageBuffer(a), let pb = CMSampleBufferGetImageBuffer(b) else {
                throw CompareError.readerFailed(nil)
            }
            if index % max(1, stride) == 0 { psnrs.append(try lumaPSNR(pa, pb)) }
            index += 1
        }
        if refReader.reader.status == .failed { throw CompareError.readerFailed(refReader.reader.error) }
        if disReader.reader.status == .failed { throw CompareError.readerFailed(disReader.reader.error) }
        return summarize(psnrs, frames: index)
    }

    public static func summarize(_ psnrs: [Double], frames: Int) -> QualityMeasurement {
        guard !psnrs.isEmpty else { return QualityMeasurement(frames: frames, meanPSNR: 0, lowPSNR: 0, minPSNR: 0) }
        let sorted = psnrs.sorted()
        let p5 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.05))]
        // media sul MSE (non sui dB), come fa ffmpeg: penalizza correttamente i fotogrammi peggiori
        let mses = psnrs.map { pow(10, -$0 / 10) }
        let meanMSE = mses.reduce(0, +) / Double(mses.count)
        let mean = meanMSE > 0 ? min(QualityMeasurement.identicalPSNR, -10 * log10(meanMSE)) : QualityMeasurement.identicalPSNR
        return QualityMeasurement(frames: frames, meanPSNR: mean, lowPSNR: p5, minPSNR: sorted[0])
    }

    // MARK: - privati

    private struct ReaderPair { let reader: AVAssetReader; let output: AVAssetReaderTrackOutput }

    /// 8 o 10 bit secondo l'originale. Si confrontano i valori di luma così come codificati (senza rotazione).
    private static func pixelFormat(for url: URL) async throws -> OSType {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CompareError.noVideoTrack(url) }
        var tenBit = false, full = false
        if let fd = try await track.load(.formatDescriptions).first {
            let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] ?? [:]
            let bpc = ext[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int ?? 8
            let tf = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            tenBit = bpc > 8 || tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
                || tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
            full = (ext[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool) ?? false
        }
        // stessa scelta (profondità e range) del transcoder
        switch (tenBit, full) {
        case (true, true): return kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case (true, false): return kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (false, true): return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case (false, false): return kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
    }

    private static func makeReader(_ url: URL, timeRange: CMTimeRange?, pixelFormat pf: OSType) async throws -> ReaderPair {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CompareError.noVideoTrack(url) }
        let reader = try AVAssetReader(asset: asset)
        if let timeRange { reader.timeRange = timeRange }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pf])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        return ReaderPair(reader: reader, output: out)
    }

    /// PSNR della luma (piano 0) tra due pixel buffer dello stesso formato e dimensione.
    static func lumaPSNR(_ a: CVPixelBuffer, _ b: CVPixelBuffer) throws -> Double {
        CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let fmt = CVPixelBufferGetPixelFormatType(a)
        guard fmt == CVPixelBufferGetPixelFormatType(b) else { throw CompareError.unsupportedPixelFormat(CVPixelBufferGetPixelFormatType(b)) }
        let w = CVPixelBufferGetWidthOfPlane(a, 0), h = CVPixelBufferGetHeightOfPlane(a, 0)
        guard w == CVPixelBufferGetWidthOfPlane(b, 0), h == CVPixelBufferGetHeightOfPlane(b, 0) else { throw CompareError.geometryMismatch }
        guard let baseA = CVPixelBufferGetBaseAddressOfPlane(a, 0), let baseB = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return 0 }
        let strideA = CVPixelBufferGetBytesPerRowOfPlane(a, 0), strideB = CVPixelBufferGetBytesPerRowOfPlane(b, 0)

        var rowA = [Float](repeating: 0, count: w), rowB = [Float](repeating: 0, count: w)
        var sse: Double = 0
        let peak: Double
        switch fmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            peak = 255
            for y in 0..<h {
                let pa = baseA.advanced(by: y * strideA).assumingMemoryBound(to: UInt8.self)
                let pb = baseB.advanced(by: y * strideB).assumingMemoryBound(to: UInt8.self)
                vDSP_vfltu8(pa, 1, &rowA, 1, vDSP_Length(w))
                vDSP_vfltu8(pb, 1, &rowB, 1, vDSP_Length(w))
                var d: Float = 0
                vDSP_distancesq(rowA, 1, rowB, 1, &d, vDSP_Length(w))
                sse += Double(d)
            }
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            peak = 1023
            for y in 0..<h {
                let pa = baseA.advanced(by: y * strideA).assumingMemoryBound(to: UInt16.self)
                let pb = baseB.advanced(by: y * strideB).assumingMemoryBound(to: UInt16.self)
                vDSP_vfltu16(pa, 1, &rowA, 1, vDSP_Length(w))
                vDSP_vfltu16(pb, 1, &rowB, 1, vDSP_Length(w))
                var d: Float = 0
                vDSP_distancesq(rowA, 1, rowB, 1, &d, vDSP_Length(w))
                sse += Double(d) / 4096   // 10 bit nei 6 bit alti di 16: (64)^2
            }
        default:
            throw CompareError.unsupportedPixelFormat(fmt)
        }
        let mse = sse / Double(w * h)
        return mse > 0 ? min(QualityMeasurement.identicalPSNR, 10 * log10(peak * peak / mse)) : QualityMeasurement.identicalPSNR
    }
}
