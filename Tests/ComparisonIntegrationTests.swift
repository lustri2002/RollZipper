import AVFoundation
import CoreGraphics
import XCTest

/// Confronto originale/copia: il fotogramma composto mostra lo stesso istante dei due video, al posto giusto.
/// I video sono sintetici (generati dal test): originale rosso, copia blu, una banda bianca a destra
/// (per vedere l'orientamento) e un riquadro in alto a sinistra il cui grigio cambia a ogni fotogramma
/// (per vedere uno sfasamento anche di un solo fotogramma).
final class ComparisonIntegrationTests: XCTestCase {
    private var dir: URL!
    private let red: (UInt8, UInt8, UInt8) = (200, 30, 30)
    private let blue: (UInt8, UInt8, UInt8) = (30, 30, 200)
    /// Riquadro del grigio che cambia, interno al blocco 40×40 su 320×180 (coordinate normalizzate, origine in alto a sinistra).
    private let marker = CGRect(x: 0.02, y: 0.04, width: 0.08, height: 0.14)

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rollzipper-cmp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: - aiutanti

    private func synthVideo(_ url: URL, size: CGSize = .init(width: 320, height: 180), frames: Int = 30, fps: Int32 = 30,
                            background: (UInt8, UInt8, UInt8), transform: CGAffineTransform = .identity) async throws {
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]])
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)])
        w.add(input)
        XCTAssertTrue(w.startWriting())
        w.startSession(atSourceTime: .zero)
        let W = Int(size.width), H = Int(size.height)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buf = pb!
            CVPixelBufferLockBaseAddress(buf, [])
            let base = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buf)
            let grey = UInt8(i * 8)
            for y in 0..<H {
                for x in 0..<W {
                    let p = base + y * row + x * 4
                    var c = background
                    if x >= W * 2 / 3 { c = (255, 255, 255) }
                    if x < 40 && y < 40 { c = (grey, grey, grey) }
                    p[0] = c.2; p[1] = c.1; p[2] = c.0; p[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            XCTAssertTrue(adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps)))
        }
        input.markAsFinished()
        await w.finishWriting()
        XCTAssertEqual(w.status, .completed, "\(String(describing: w.error))")
    }

    private func frame(_ asset: AVAsset, _ vc: AVVideoComposition?, at t: Double) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: asset)
        g.videoComposition = vc
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    /// Differenza media (0–255) tra una zona di `a` e una di `b`, dopo averle ridotte a 32×32 in sRGB.
    /// Le zone di colore si confrontano con tolleranza `area` (il generatore di riferimento converte i rossi
    /// saturi in modo leggermente diverso), l'istante con il riquadro grigio e una tolleranza stretta.
    private func meanAbsDiff(_ a: CGImage, _ ra: CGRect, _ b: CGImage, _ rb: CGRect) -> Double {
        func pixels(_ img: CGImage, _ r: CGRect) -> [UInt8] {
            let crop = img.cropping(to: CGRect(x: r.minX * CGFloat(img.width), y: r.minY * CGFloat(img.height),
                                               width: r.width * CGFloat(img.width), height: r.height * CGFloat(img.height)).integral)!
            var data = [UInt8](repeating: 0, count: 32 * 32 * 4)
            let ctx = CGContext(data: &data, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32 * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .medium
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 32, height: 32))
            return data
        }
        let pa = pixels(a, ra), pb = pixels(b, rb)
        var sum = 0.0, n = 0.0
        for i in stride(from: 0, to: pa.count, by: 4) {
            for k in 0..<3 { sum += abs(Double(pa[i + k]) - Double(pb[i + k])); n += 1 }
        }
        return sum / n
    }

    private let area = 10.0
    private let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    private let leftHalf = CGRect(x: 0, y: 0, width: 0.5, height: 1)
    private let rightHalf = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
    /// Zona `r` (normalizzata nel riquadro) del riquadro sinistro o destro del fotogramma affiancato.
    private func inPane(_ r: CGRect, right: Bool) -> CGRect {
        CGRect(x: (right ? 0.5 : 0) + r.minX / 2, y: r.minY, width: r.width / 2, height: r.height)
    }

    private func makePair(frames copyFrames: Int = 30, transform: CGAffineTransform = .identity) async throws -> (URL, URL) {
        let o = dir.appendingPathComponent("orig.mov"), c = dir.appendingPathComponent("copy.mov")
        try await synthVideo(o, background: red, transform: transform)
        try await synthVideo(c, frames: copyFrames, background: blue, transform: transform)
        return (o, c)
    }

    // MARK: - test

    func testSideBySideShowsBothAtSameInstant() async throws {
        let (o, c) = try await makePair()
        let cmp = try await ComparisonComposition.make(original: o, copy: c, settings: ComparisonSettings())
        let img = try await frame(cmp.asset, cmp.videoComposition(), at: 0.5)
        let ro = try await frame(AVURLAsset(url: o), nil, at: 0.5), rc = try await frame(AVURLAsset(url: c), nil, at: 0.5)
        XCTAssertLessThan(meanAbsDiff(img, leftHalf, ro, full), area, "a sinistra l'originale")
        XCTAssertLessThan(meanAbsDiff(img, rightHalf, rc, full), area, "a destra la copia")
        XCTAssertGreaterThan(meanAbsDiff(img, leftHalf, rc, full), 40, "i due video sono distinguibili")
        XCTAssertLessThan(meanAbsDiff(img, inPane(marker, right: false), ro, marker), 4, "stesso fotogramma dell'originale")
        XCTAssertLessThan(meanAbsDiff(img, inPane(marker, right: true), rc, marker), 4, "stesso fotogramma della copia")
    }

    func testWipeSplitsAtFraction() async throws {
        let (o, c) = try await makePair()
        let s = ComparisonSettings(); s.update { $0.mode = .wipe; $0.wipe = 0.25 }
        let cmp = try await ComparisonComposition.make(original: o, copy: c, settings: s)
        let vc = cmp.videoComposition()
        XCTAssertEqual(vc.renderSize, CGSize(width: 320, height: 180))
        let img = try await frame(cmp.asset, vc, at: 0.5)
        let ro = try await frame(AVURLAsset(url: o), nil, at: 0.5), rc = try await frame(AVURLAsset(url: c), nil, at: 0.5)
        let left = CGRect(x: 0, y: 0, width: 0.2, height: 1), right = CGRect(x: 0.3, y: 0, width: 0.7, height: 1)
        XCTAssertLessThan(meanAbsDiff(img, left, ro, left), area)
        XCTAssertLessThan(meanAbsDiff(img, right, rc, right), area)
    }

    func testZoomShowsSameRegionInBothPanes() async throws {
        let (o, c) = try await makePair()
        let s = ComparisonSettings(); s.update { $0.zoom = 2; $0.center = CGPoint(x: 0.25, y: 0.25) }
        let cmp = try await ComparisonComposition.make(original: o, copy: c, settings: s)
        let img = try await frame(cmp.asset, cmp.videoComposition(), at: 0.5)
        let ro = try await frame(AVURLAsset(url: o), nil, at: 0.5), rc = try await frame(AVURLAsset(url: c), nil, at: 0.5)
        let quarter = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        XCTAssertLessThan(meanAbsDiff(img, leftHalf, ro, quarter), area)
        XCTAssertLessThan(meanAbsDiff(img, rightHalf, rc, quarter), area)
    }

    /// Video verticale dell'iPhone (codificato orizzontale con rotazione di 90°): appare dritto.
    func testRotatedVideoIsShownUpright() async throws {
        let t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0)
        let (o, c) = try await makePair(transform: t)
        let cmp = try await ComparisonComposition.make(original: o, copy: c, settings: ComparisonSettings())
        XCTAssertEqual(cmp.orientedSize, CGSize(width: 180, height: 320))
        let vc = cmp.videoComposition()
        XCTAssertEqual(vc.renderSize, CGSize(width: 360, height: 320))
        let img = try await frame(cmp.asset, vc, at: 0.5)
        let ro = try await frame(AVURLAsset(url: o), nil, at: 0.5)
        XCTAssertEqual(ro.width, 180, "il generatore applica la rotazione")
        XCTAssertLessThan(meanAbsDiff(img, leftHalf, ro, full), area)
    }

    /// La copia ha un fotogramma in meno: la linea del tempo è la più corta e l'ultimo istante coincide.
    func testShorterCopyLimitsTheTimeline() async throws {
        let (o, c) = try await makePair(frames: 29)
        let cmp = try await ComparisonComposition.make(original: o, copy: c, settings: ComparisonSettings())
        let d = try await cmp.asset.load(.duration).seconds
        XCTAssertEqual(d, 29.0 / 30.0, accuracy: 0.002)
        let img = try await frame(cmp.asset, cmp.videoComposition(), at: 28.0 / 30.0)
        // ciascun riquadro mostra proprio l'ultimo fotogramma comune (non il penultimo in entrambi)
        let ro = try await frame(AVURLAsset(url: o), nil, at: 28.0 / 30.0), rc = try await frame(AVURLAsset(url: c), nil, at: 28.0 / 30.0)
        let early = try await frame(AVURLAsset(url: o), nil, at: 27.0 / 30.0)
        XCTAssertGreaterThan(meanAbsDiff(ro, marker, early, marker), 4, "i due fotogrammi di riferimento devono distinguersi")
        XCTAssertLessThan(meanAbsDiff(img, inPane(marker, right: false), ro, marker), 4)
        XCTAssertLessThan(meanAbsDiff(img, inPane(marker, right: true), rc, marker), 4)
    }

    func testMissingFileThrows() async throws {
        let o = dir.appendingPathComponent("orig.mov")
        try await synthVideo(o, background: red)
        do {
            _ = try await ComparisonComposition.make(original: o, copy: dir.appendingPathComponent("sparita.mov"), settings: ComparisonSettings())
            XCTFail("doveva lanciare")
        } catch ComparisonError.missingFile(let name) {
            XCTAssertEqual(name, "sparita.mov")
        }
    }

    /// HDR: la composizione resta HLG (EDR sugli schermi che lo supportano). Video di esempio facoltativo.
    func testHDRCompositionKeepsHLG() async throws {
        let base = ProcessInfo.processInfo.environment["ROLLZIPPER_SAMPLES"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("spike-output/samples")
        let src = base.appendingPathComponent("hdr-4k60-hlg.mov")
        guard FileManager.default.fileExists(atPath: src.path) else { throw XCTSkip("hdr-4k60-hlg.mov non disponibile") }
        let cmp = try await ComparisonComposition.make(original: src, copy: src, settings: ComparisonSettings())
        XCTAssertTrue(cmp.isHDR)
        let vc = cmp.videoComposition()
        XCTAssertEqual(vc.colorTransferFunction, AVVideoTransferFunction_ITU_R_2100_HLG)
        _ = try await frame(cmp.asset, vc, at: 5)
    }
}
