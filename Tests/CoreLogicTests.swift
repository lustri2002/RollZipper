import AVFoundation
import XCTest

final class QualitySearchTests: XCTestCase {

    /// Modello sintetico: PSNR cresce linearmente con q, byte/s esponenziali (come VideoToolbox).
    private func model(psnrAt: @escaping (Double) -> Double) -> (Double) async throws -> (QualityMeasurement, Double) {
        { q in
            let p = psnrAt(q)
            return (QualityMeasurement(frames: 100, meanPSNR: p, lowPSNR: p - 2, minPSNR: p - 3), 1_000_000 * exp(4 * q))
        }
    }

    func testFindsLowestPassingQualityWhenStartPasses() async throws {
        // obiettivo 39/36: soddisfatto da q >= 0.55 circa (PSNR = 25 + 25q)
        let s = QualitySearch(target: QualityTarget(minMeanPSNR: 39, minLowPSNR: 36), start: 0.70)
        let r = try await s.run(durationSeconds: 10, evaluate: model { 25 + 25 * $0 })
        XCTAssertTrue(s.target.isMet(by: r.measurement))
        XCTAssertLessThanOrEqual(r.quality, 0.62)
        XCTAssertGreaterThanOrEqual(r.quality, 0.56)
        XCTAssertLessThanOrEqual(r.trials.count, s.maxTrials)
    }

    func testRaisesQualityWhenStartFails() async throws {
        let s = QualitySearch(target: QualityTarget(minMeanPSNR: 39, minLowPSNR: 36), start: 0.40)
        let r = try await s.run(durationSeconds: 10, evaluate: model { 25 + 25 * $0 })
        XCTAssertTrue(s.target.isMet(by: r.measurement))
        XCTAssertGreaterThanOrEqual(r.quality, 0.56)
    }

    func testNeverGoesBelowFloor() async throws {
        // PSNR altissimo ovunque: senza pavimento scenderebbe fino a 0.20
        var s = QualitySearch(target: QualityTarget(minMeanPSNR: 30, minLowPSNR: 28), start: 0.58)
        s.lowerBound = QualityStart.floor(preset: .balanced, hdr: false)
        let r = try await s.run(durationSeconds: 10, evaluate: model { 40 + 10 * $0 })
        XCTAssertEqual(r.quality, 0.58, accuracy: 0.001)
        XCTAssertTrue(r.trials.allSatisfy { $0.quality >= 0.58 - 0.001 })
    }

    func testFloorsAreOrderedByPreset() {
        for hdr in [false, true] {
            XCTAssertLessThan(QualityStart.floor(preset: .maxSavings, hdr: hdr), QualityStart.floor(preset: .balanced, hdr: hdr))
            XCTAssertLessThan(QualityStart.floor(preset: .balanced, hdr: hdr), QualityStart.floor(preset: .maximum, hdr: hdr))
        }
    }

    func testReturnsHighestTriedWhenNothingPasses() async throws {
        let s = QualitySearch(target: QualityTarget(minMeanPSNR: 60, minLowPSNR: 58), start: 0.5)
        let r = try await s.run(durationSeconds: 10, evaluate: model { 25 + 25 * $0 })
        XCTAssertFalse(s.target.isMet(by: r.measurement))
        XCTAssertEqual(r.quality, r.trials.map(\.quality).max())
    }

    func testEstimatedBytesUseDuration() async throws {
        let s = QualitySearch(target: QualityTarget(minMeanPSNR: 0, minLowPSNR: 0), start: 0.5)
        let r = try await s.run(durationSeconds: 100) { _ in (QualityMeasurement(frames: 1, meanPSNR: 50, lowPSNR: 50, minPSNR: 50), 1000) }
        XCTAssertEqual(r.estimatedBytes, 100_000)
    }
}

final class FrameComparatorTests: XCTestCase {
    func testSummaryAveragesInMSEDomain() {
        // un fotogramma pessimo deve pesare più di una media aritmetica in dB
        let m = FrameComparator.summarize([50, 50, 50, 20], frames: 4)
        // media in MSE: 10·log10(4 / (3·1e-5 + 1e-2)) ≈ 26,0 dB; la media aritmetica in dB darebbe 42,5
        XCTAssertEqual(m.meanPSNR, 26.0, accuracy: 0.05)
        XCTAssertEqual(m.minPSNR, 20)
    }

    func testIdenticalBuffersGiveMaxPSNR() throws {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pb)
        let b = try XCTUnwrap(pb)
        CVPixelBufferLockBaseAddress(b, [])
        memset(CVPixelBufferGetBaseAddressOfPlane(b, 0), 128, CVPixelBufferGetBytesPerRowOfPlane(b, 0) * 32)
        CVPixelBufferUnlockBaseAddress(b, [])
        XCTAssertEqual(try FrameComparator.lumaPSNR(b, b), QualityMeasurement.identicalPSNR)
    }

    func testKnownErrorGivesExpectedPSNR() throws {
        func make(_ v: UInt8) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pb)
            let b = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(b, [])
            memset(CVPixelBufferGetBaseAddressOfPlane(b, 0), Int32(v), CVPixelBufferGetBytesPerRowOfPlane(b, 0) * 32)
            CVPixelBufferUnlockBaseAddress(b, [])
            return b
        }
        // errore costante 10 → MSE 100 → PSNR = 10·log10(255²/100) ≈ 28,13 dB
        XCTAssertEqual(try FrameComparator.lumaPSNR(try make(100), try make(110)), 28.13, accuracy: 0.01)
    }
}

final class SavingsAndRangesTests: XCTestCase {
    func testWorthItThreshold() {
        XCTAssertTrue(SavingsEstimator.isWorthIt(fileSize: 100, estimated: 85))
        XCTAssertFalse(SavingsEstimator.isWorthIt(fileSize: 100, estimated: 86))
    }

    func testEstimateNeverExceedsOriginal() {
        let e = SavingsEstimator.estimate(fileSize: 1_000, duration: 60, width: 1920, height: 1080, fps60: false, hdr: false)
        XCTAssertEqual(e, 1_000)
    }

    func testSampleRangesShortVideoUsesWholeClip() {
        let r = SampleRanges.make(duration: 8)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].duration.seconds, 8, accuracy: 0.01)
    }

    func testSampleRangesLongVideoStayInside() {
        let r = SampleRanges.make(duration: 100)
        XCTAssertEqual(r.count, 3)
        for x in r {
            XCTAssertGreaterThanOrEqual(x.start.seconds, 0)
            XCTAssertLessThanOrEqual(x.end.seconds, 100.001)
        }
    }

    func testQualityTargetPresetsAreOrdered() {
        let lo = QualityTarget.forPreset(.maxSavings, hdr: false)
        let mid = QualityTarget.forPreset(.balanced, hdr: false)
        let hi = QualityTarget.forPreset(.maximum, hdr: false)
        XCTAssertLessThan(lo.minMeanPSNR, mid.minMeanPSNR)
        XCTAssertLessThan(mid.minMeanPSNR, hi.minMeanPSNR)
    }
}

final class JobStoreTests: XCTestCase {
    func testPersistsAndResumesRunningJobs() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let s1 = JobStore(url: url)
        try await s1.enqueue([("A/L0/001", "IMG_1.MOV", 1000), ("B/L0/001", "IMG_2.MOV", 2000)], batch: "b1", settings: PipelineSettings())
        try await s1.update("A/L0/001") { $0.state = .running }
        try await s1.update("B/L0/001") { $0.state = .verified; $0.newId = "N/L0/001"; $0.newBytes = 500 }

        let s2 = JobStore(url: url)
        let pending = await s2.pending().map(\.originalId)
        XCTAssertEqual(pending, ["A/L0/001"], "un lavoro interrotto torna in coda")
        let produced = await s2.producedIdentifiers()
        XCTAssertEqual(produced, ["N/L0/001"])
        let saved = await s2.job("B/L0/001")?.savedBytes
        XCTAssertEqual(saved, 1500)
    }

    func testEnqueueDoesNotResetVerifiedJobs() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "prova", settings: .test)
        try await s.update("A/L0/001") {
            $0.state = .verified; $0.newId = "N/L0/001"
            $0.quality = 0.58; $0.meanPSNR = 39; $0.lowPSNR = 37; $0.wasHDR = false
        }
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "tutto", settings: PipelineSettings())
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.state, .verified)
        // verificato in prova → adottato dal lotto definitivo, senza ricodificare
        XCTAssertEqual(j?.batch, "tutto")
        let v = await s.verified(batch: "tutto").count
        XCTAssertEqual(v, 1)
    }

    private func tmpURL() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString).json") }

    /// Una copia di prova sotto il preset del lavoro definitivo non viene adottata: si ricomprime.
    func testTestCopyBelowNewPresetIsRecompressed() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "prova", settings: .test)
        try await s.update("A/L0/001") {
            $0.state = .verified; $0.newId = "N/L0/001"
            $0.quality = 0.52; $0.meanPSNR = 37; $0.lowPSNR = 34.5; $0.wasHDR = false   // da "Massimo risparmio"
        }
        var maximum = PipelineSettings(); maximum.preset = .maximum
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "tutto", settings: maximum)
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.state, .pending)
        XCTAssertNil(j?.newId, "la copia di prova non va riusata né eliminata")
    }

    /// Pulizia e coda di un lotto non toccano gli altri lotti.
    func testBatchesAreIsolated() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings())
        try await s.enqueue([("B/L0/001", "b", 1)], batch: "b2", settings: PipelineSettings())
        try await s.update("A/L0/001") { $0.state = .verified }
        try await s.update("B/L0/001") { $0.state = .verified }
        let v1 = await s.verified(batch: "b1").map(\.originalId)
        XCTAssertEqual(v1, ["A/L0/001"])
        try await s.enqueue([("C/L0/001", "c", 1)], batch: "b3", settings: PipelineSettings())
        let p = await s.pending(batch: "b1")
        XCTAssertTrue(p.isEmpty)
    }

    /// Un fallimento rientra in coda conservando l'id della copia già creata.
    func testRetryKeepsCreatedCopy() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings())
        try await s.update("A/L0/001") { $0.state = .failed; $0.newId = "N/L0/001" }
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b2", settings: PipelineSettings())
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.state, .pending)
        XCTAssertEqual(j?.newId, "N/L0/001")
    }

    /// Un video si può prendere in carico una sola volta.
    func testClaimIsExclusive() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings())
        let first = try await s.claim("A/L0/001")
        let second = try await s.claim("A/L0/001")
        XCTAssertTrue(first); XCTAssertFalse(second)
    }

    /// Se il salvataggio fallisce, la memoria non cambia.
    func testFailedSaveDoesNotChangeMemory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let s = JobStore(url: dir.appendingPathComponent("jobs.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        do { try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings()); XCTFail("doveva fallire") } catch {}
        let n = await s.all().count
        XCTAssertEqual(n, 0)
    }

    /// Un registro illeggibile non viene sovrascritto: è messo da parte e segnalato.
    func testCorruptRegistryIsSetAside() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("jobs.json")
        try Data("non è json".utf8).write(to: url)
        let s = JobStore(url: url)
        let err = await s.loadError
        XCTAssertNotNil(err)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("jobs.corrotto-") })
    }
}

extension PipelineSettings {
    static var test: PipelineSettings { var s = PipelineSettings(); s.testAlbumTitle = "Prova"; return s }
    static var manual: PipelineSettings { var s = PipelineSettings(); s.deleteMode = .manualReview; s.preset = .maximum; return s }
}

final class JobStoreBatchTests: XCTestCase {
    private func tmpURL() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("js-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("jobs.json")
    }

    /// Un verificato di un lavoro definitivo (es. in revisione manuale) non entra nella pulizia di un altro lavoro.
    func testVerifiedFromDefinitiveRunIsNotAdopted() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "manuale", settings: .manual)
        try await s.update("A/L0/001") { $0.state = .verified }
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "auto", settings: PipelineSettings())
        let v = await s.verified(batch: "auto")
        XCTAssertTrue(v.isEmpty)
    }

    /// La ripresa usa le impostazioni salvate del lotto, anche dopo il riavvio.
    func testResumeUsesSavedBatchSettings() async throws {
        let url = tmpURL()
        let s1 = JobStore(url: url)
        try await s1.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: .manual)
        let s2 = JobStore(url: url)
        let r = await s2.resumableBatch()
        XCTAssertEqual(r?.batch, "b1")
        XCTAssertEqual(r?.deleteMode, .manualReview)
        XCTAssertEqual(r?.preset, .maximum)
    }

    /// Un video spostato da un lavoro definitivo a una prova diventa di prova.
    func testPendingMovedToTestBecomesTest() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "def", settings: PipelineSettings())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "prova", settings: .test)
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.isTest, true)
        XCTAssertEqual(j?.batch, "prova")
    }

    /// Un lotto con un video ancora "running" non è concluso.
    func testBatchWithRunningJobIsNotFinished() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1), ("B/L0/001", "b", 1)], batch: "b1", settings: PipelineSettings())
        try await s.update("A/L0/001") { $0.state = .verified }
        try await s.update("B/L0/001") { $0.state = .running }
        let f1 = await s.isBatchFinished("b1")
        XCTAssertFalse(f1)
        try await s.update("B/L0/001") { $0.state = .failed }
        let f2 = await s.isBatchFinished("b1")
        XCTAssertTrue(f2)
    }

    /// Lavoro definitivo concluso ma pulizia mai eseguita (pausa all'ultimo istante): si riprende anche dopo il riavvio.
    func testFinishedBatchWithPendingCleanupIsResumable() async throws {
        let url = tmpURL()
        let s1 = JobStore(url: url)
        try await s1.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings())
        try await s1.update("A/L0/001") { $0.state = .verified }
        let s2 = JobStore(url: url)
        let r = await s2.resumableBatch()
        XCTAssertEqual(r?.batch, "b1")
        await s2.markCleanupDone(batch: "b1")
        let s3 = JobStore(url: url)
        let r3 = await s3.resumableBatch()
        XCTAssertNil(r3, "pulizia eseguita: niente da riprendere")
    }

    /// Una copia di prova sostituita da una ricompressione resta esclusa dalla scansione (mai trattata come originale).
    func testArchivedTestCopyStaysExcluded() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "prova", settings: .test)
        try await s.update("A/L0/001") { $0.state = .verified; $0.newId = "OLD/L0/001"; $0.quality = 0.52; $0.meanPSNR = 37; $0.lowPSNR = 34.5 }
        var maximum = PipelineSettings(); maximum.preset = .maximum
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "tutto", settings: maximum)
        let produced = await s.producedIdentifiers()
        XCTAssertTrue(produced.contains("OLD/L0/001"))
    }

    func testUpdateManyIsAllOrNothingInMemory() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1), ("B/L0/001", "b", 1)], batch: "b1", settings: PipelineSettings())
        try await s.updateMany(["A/L0/001", "B/L0/001"]) { $0.state = .originalDeleted }
        let n = await s.all().filter { $0.state == .originalDeleted }.count
        XCTAssertEqual(n, 2)
    }
}

final class QualitySearchBoundsTests: XCTestCase {
    /// Tre insuccessi non devono sprecare la quarta prova: l'ultimo passo si ferma al tetto.
    func testLastStepIsClampedToUpperBound() async throws {
        var s = QualitySearch(target: QualityTarget(minMeanPSNR: 40, minLowPSNR: 0), start: 0.58)
        s.lowerBound = 0.58
        // soddisfatto solo da q >= 0.89
        let r = try await s.run(durationSeconds: 1) { q in
            (QualityMeasurement(frames: 10, meanPSNR: q >= 0.89 ? 41 : 30, lowPSNR: 30, minPSNR: 30), 1)
        }
        XCTAssertTrue(s.target.isMet(by: r.measurement), "prove: \(r.trials.map(\.quality))")
        XCTAssertEqual(r.quality, 0.90, accuracy: 0.001)
    }

    /// Partendo sopra il pavimento, la discesa arriva esattamente al pavimento.
    func testDescentReachesFloor() async throws {
        var s = QualitySearch(target: QualityTarget(minMeanPSNR: 0, minLowPSNR: 0), start: 0.58)
        s.lowerBound = 0.52
        let r = try await s.run(durationSeconds: 1) { _ in (QualityMeasurement(frames: 10, meanPSNR: 50, lowPSNR: 50, minPSNR: 50), 1) }
        XCTAssertEqual(r.quality, 0.52, accuracy: 0.001)
    }
}
