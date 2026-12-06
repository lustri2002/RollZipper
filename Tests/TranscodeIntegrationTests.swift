import AVFoundation
import XCTest

/// Test d'integrazione su video reali. Si eseguono solo se esiste la cartella indicata da
/// OSXPC_SAMPLES (default: spike-output/originals nella radice del repo).
final class TranscodeIntegrationTests: XCTestCase {

    private var samplesDir: URL {
        if let p = ProcessInfo.processInfo.environment["OSXPC_SAMPLES"] { return URL(fileURLWithPath: p) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("spike-output/originals")
    }

    private func sample(_ prefix: String) throws -> URL {
        let files = (try? FileManager.default.contentsOfDirectory(at: samplesDir, includingPropertiesForKeys: nil)) ?? []
        guard let f = files.first(where: { $0.lastPathComponent.hasPrefix(prefix) }) else {
            throw XCTSkip("video di prova \(prefix) non disponibile in \(samplesDir.path)")
        }
        return f
    }

    private var tmp: URL { FileManager.default.temporaryDirectory.appendingPathComponent("osxpc-it-\(UUID().uuidString)") }

    /// Qualità costante su SDR 8 bit: il writer accetta la chiave, la qualità misurata cresce con q.
    func testConstantQualitySDRSampleAndPSNR() async throws {
        let src = try sample("997FC0C6")   // 1440p30 H.264 full range
        let info = try await VideoTranscoder.probe(url: src)
        let range = SampleRanges.make(duration: info.durationSeconds, length: 3)[1]
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }

        var results: [(Double, QualityMeasurement, Int64)] = []
        for q in [0.40, 0.60] {
            let out = dir.appendingPathComponent("q\(Int(q * 100)).mov")
            try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(q), timeRange: range, includeAudio: false)
            let m = try await FrameComparator.measure(reference: src, distorted: out, timeRange: range, distortedIsSample: true)
            let size = try FileManager.default.attributesOfItem(atPath: out.path)[.size] as! Int64
            results.append((q, m, size))
            print("SDR q=\(q): \(m.frames) fotogrammi, PSNR \(m.meanPSNR) (p5 \(m.lowPSNR)), \(size) byte")
        }
        XCTAssertGreaterThan(results[0].1.frames, 60)
        XCTAssertEqual(results[0].1.frames, results[1].1.frames)
        XCTAssertGreaterThan(results[1].1.meanPSNR, results[0].1.meanPSNR + 1, "più qualità → più PSNR")
        XCTAssertGreaterThan(results[1].2, results[0].2, "più qualità → file più grande")
        XCTAssertGreaterThan(results[0].1.meanPSNR, 30, "PSNR plausibile: fotogrammi allineati")
    }

    /// Caso reale della prova end-to-end: iPhone 13 Dolby Vision con 8 fotogrammi di pre-roll
    /// (timestamp negativi). La copia deve avere gli stessi fotogrammi **visibili**, agli stessi istanti.
    func testPreRollFramesAreNotCounted() async throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("spike-output/diag/CFE3ED53-E2E4-4DA8-89CC-F675BE643444.mov")
        guard FileManager.default.fileExists(atPath: src.path) else { throw XCTSkip("video di pre-roll non disponibile") }
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("preroll.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let a = try await CompressionPipeline.displayedFrames(src)
        let b = try await CompressionPipeline.displayedFrames(out)
        print("fotogrammi visibili: originale \(a.count), copia \(b.count)")
        XCTAssertEqual(a.count, b.count)
        XCTAssertEqual(zip(a, b).map { abs($0.time - $1.time) }.max() ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(zip(a, b).map { abs($0.duration - $1.duration) }.max() ?? 1, 0, accuracy: 0.001, "durate di presentazione")
    }

    /// File intero (verifica finale): range colore e metadati del contenitore conservati,
    /// confronto con timestamp identici sullo stesso intervallo.
    func testFullTranscodeKeepsRangeAndFileMetadata() async throws {
        let src = try sample("997FC0C6")   // H.264 full range
        let info = try await VideoTranscoder.probe(url: src)
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("full.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.58),
                                            extraMetadata: [VideoTranscoder.metadataItem(key: CompressionPipeline.sourceKey, value: "x")])
        let o = try await VideoTranscoder.probe(url: out)
        XCTAssertEqual(o.fullRange, info.fullRange, "range colore")
        XCTAssertEqual(o.colorPrimaries, info.colorPrimaries)
        XCTAssertEqual(o.transferFunction, info.transferFunction)
        XCTAssertEqual(o.yCbCrMatrix, info.yCbCrMatrix)
        let missing = try await CompressionPipeline.missingFileMetadata(source: src, output: out)
        XCTAssertEqual(missing, [], "metadati del file persi")
        let r = SampleRanges.make(duration: info.durationSeconds, length: 3)[1]
        let m = try await FrameComparator.measure(reference: src, distorted: out, timeRange: r)
        XCTAssertGreaterThan(m.frames, 30)
        XCTAssertGreaterThan(m.meanPSNR, 35)
    }

    /// HDR HLG 10 bit: Main10 + qualità costante + HDRMetadataInsertionMode accettati, HLG preservato.
    func testConstantQualityHDRKeepsHLG() async throws {
        let src = try sample("7647CA33")   // 4K60 HEVC HLG 10 bit
        let info = try await VideoTranscoder.probe(url: src)
        XCTAssertTrue(info.isHDR)
        let range = CMTimeRange(start: CMTime(seconds: 5, preferredTimescale: 600), duration: CMTime(seconds: 2, preferredTimescale: 600))
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("hdr.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40), timeRange: range, includeAudio: false)
        let o = try await VideoTranscoder.probe(url: out)
        XCTAssertTrue(o.isHDR, "HLG conservato")
        XCTAssertTrue(o.tenBit)
        XCTAssertEqual(o.rotationDegrees, info.rotationDegrees)
        let m = try await FrameComparator.measure(reference: src, distorted: out, timeRange: range, distortedIsSample: true)
        print("HDR q=0.40: \(m.frames) fotogrammi, PSNR \(m.meanPSNR) (p5 \(m.lowPSNR)), \(o.fileSize) byte")
        XCTAssertGreaterThan(m.meanPSNR, 30)
    }

    /// Ricerca completa su un video reale.
    func testQualityProbeOnRealVideo() async throws {
        let src = try sample("17A9C5DD")   // 1080p30 HEVC
        let info = try await VideoTranscoder.probe(url: src)
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let r = try await QualityProbe.search(source: src, info: info, preset: .balanced, workDirectory: dir)
        for t in r.trials {
            print(String(format: "  prova q=%.2f → PSNR %.2f (p5 %.2f), %.2f Mbit/s", t.quality, t.measurement.meanPSNR, t.measurement.lowPSNR, t.bytesPerSecond * 8 / 1e6))
        }
        print(String(format: "scelta q=%.2f, stima %.1f MB su %.1f MB", r.quality, Double(r.estimatedBytes) / 1e6, Double(info.fileSize) / 1e6))
        XCTAssertLessThanOrEqual(r.trials.count, 4)
    }
}
