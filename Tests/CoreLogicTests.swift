import AVFoundation
import XCTest

final class QualitySearchTests: XCTestCase {

    /// Synthetic model: PSNR grows linearly with q, bytes/s exponentially (like VideoToolbox).
    private func model(psnrAt: @escaping (Double) -> Double) -> (Double) async throws -> (QualityMeasurement, Double) {
        { q in
            let p = psnrAt(q)
            return (QualityMeasurement(frames: 100, meanPSNR: p, lowPSNR: p - 2, minPSNR: p - 3), 1_000_000 * exp(4 * q))
        }
    }

    func testFindsLowestPassingQualityWhenStartPasses() async throws {
        // target 39/36: met from about q >= 0.55 (PSNR = 25 + 25q)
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
        // very high PSNR everywhere: without the floor it would go down to 0.20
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
        // a very bad frame must weigh more than in an arithmetic mean in dB
        let m = FrameComparator.summarize([50, 50, 50, 20], frames: 4)
        // mean in MSE: 10·log10(4 / (3·1e-5 + 1e-2)) ≈ 26.0 dB; the arithmetic mean in dB would give 42.5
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
        // constant error 10 → MSE 100 → PSNR = 10·log10(255²/100) ≈ 28.13 dB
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
        XCTAssertEqual(pending, ["A/L0/001"], "an interrupted job goes back into the queue")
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
            $0.state = .verified; $0.newId = "N/L0/001"; $0.copyVersion = Job.currentCopyVersion
            $0.quality = 0.58; $0.meanPSNR = 39; $0.lowPSNR = 37; $0.wasHDR = false
        }
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "tutto", settings: PipelineSettings())
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.state, .verified)
        // verified in a test → adopted by the final batch, without re-encoding
        XCTAssertEqual(j?.batch, "tutto")
        let v = await s.verified(batch: "tutto").count
        XCTAssertEqual(v, 1)
    }

    private func tmpURL() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString).json") }

    /// A test copy below the preset of the final job is not adopted: it is re-compressed.
    func testTestCopyBelowNewPresetIsRecompressed() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "prova", settings: .test)
        try await s.update("A/L0/001") {
            $0.state = .verified; $0.newId = "N/L0/001"
            $0.quality = 0.52; $0.meanPSNR = 37; $0.lowPSNR = 34.5; $0.wasHDR = false   // from "Savings"
        }
        var maximum = PipelineSettings(); maximum.preset = .maximum
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "tutto", settings: maximum)
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.state, JobState.pending)
        XCTAssertNil(j?.newId, "the test copy must be neither reused nor deleted")
    }

    /// A test copy from an earlier version (without track metadata) is never adopted,
    /// even if its quality is enough: it is archived and re-compressed. A copy from the current version is.
    func testOldFormatTestCopyIsNeverAdopted() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1), ("B/L0/001", "b", 1)], batch: "prova", settings: .test)
        for (id, v) in [("A/L0/001", nil as Int?), ("B/L0/001", Job.currentCopyVersion)] {
            try await s.update(id) {
                $0.state = .verified; $0.newId = "N" + id; $0.copyVersion = v
                $0.quality = 0.70; $0.meanPSNR = 45; $0.lowPSNR = 43; $0.wasHDR = false
            }
        }
        try await s.enqueue([("A/L0/001", "a", 1), ("B/L0/001", "b", 1)], batch: "tutto", settings: PipelineSettings())
        let old = await s.job("A/L0/001"), cur = await s.job("B/L0/001")
        XCTAssertEqual(old?.state, .pending)
        XCTAssertNil(old?.newId)
        XCTAssertEqual(old?.archivedCopyIds, ["NA/L0/001"], "the old copy stays archived, never treated as an original")
        XCTAssertEqual(cur?.state, .verified)
        XCTAssertEqual(cur?.newId, "NB/L0/001")
    }

    /// Cleanup and queue of one batch don't touch the other batches.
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

    /// A failure goes back into the queue keeping the id of the copy already created.
    func testRetryKeepsCreatedCopy() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings())
        try await s.update("A/L0/001") { $0.state = .failed; $0.newId = "N/L0/001" }
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b2", settings: PipelineSettings())
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.state, JobState.pending)
        XCTAssertEqual(j?.newId, "N/L0/001")
    }

    /// A video can be taken on only once.
    func testClaimIsExclusive() async throws {
        let url = tmpURL(); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings())
        let first = try await s.claim("A/L0/001")
        let second = try await s.claim("A/L0/001")
        XCTAssertTrue(first); XCTAssertFalse(second)
    }

    /// If saving fails, memory does not change.
    func testFailedSaveDoesNotChangeMemory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let s = JobStore(url: dir.appendingPathComponent("jobs.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        do { try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings()); XCTFail("should have failed") } catch {}
        let n = await s.all().count
        XCTAssertEqual(n, 0)
    }

    /// An unreadable registry is not overwritten: it is set aside and reported.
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

    /// A verified job of a final run (e.g. in manual review) is not included in another job's cleanup.
    func testVerifiedFromDefinitiveRunIsNotAdopted() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "manuale", settings: .manual)
        try await s.update("A/L0/001") { $0.state = .verified }
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "auto", settings: PipelineSettings())
        let v = await s.verified(batch: "auto")
        XCTAssertTrue(v.isEmpty)
    }

    /// Resuming uses the batch's saved settings, even after a restart.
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

    /// A video moved from a final job to a test becomes a test video.
    func testPendingMovedToTestBecomesTest() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "def", settings: PipelineSettings())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "prova", settings: .test)
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.isTest, true)
        XCTAssertEqual(j?.batch, "prova")
    }

    /// A batch with a video still "running" is not finished.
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

    /// Final job finished but cleanup never run (paused at the last moment): it resumes even after a restart.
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
        XCTAssertNil(r3, "cleanup done: nothing to resume")
    }

    /// A test copy replaced by a re-compression stays excluded from the scan (never treated as an original).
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

/// Sample ranges start and end on the start of a displayed frame: a boundary inside a frame leaves a
/// sliver of it (even 1 µs) that the encoded sample doesn't reproduce.
final class SampleRangeAlignmentTests: XCTestCase {
    private func frames(_ n: Int, first: Int64, step: Double, timescale: CMTimeScale) -> [CMTime] {
        (0..<n).map { CMTime(value: first + Int64((Double($0) * step).rounded()), timescale: timescale) }
    }

    /// 30 fps video with a 1/1,000,000 timescale: the nominal start (6100/600 s) falls 0.33 µs before a frame.
    func testRangeStartsOnTheFrameInsteadOfASliverOfThePreviousOne() {
        let starts = frames(730, first: 0, step: 1_000_000 / 30.0, timescale: 1_000_000)
        let nominal = SampleRanges.make(duration: 24.334)
        XCTAssertEqual(nominal[1].start, CMTime(value: 6100, timescale: 600))
        let r = SampleRanges.aligned(nominal, toFrameStarts: starts, end: CMTime(value: 24_333_333, timescale: 1_000_000))
        XCTAssertEqual(r[1].start, CMTime(value: 10_166_667, timescale: 1_000_000))
        XCTAssertEqual(r[1].end, CMTime(value: 14_166_667, timescale: 1_000_000))
        XCTAssertEqual(r.count, 3)
    }

    /// First frame at 0.0667 s: the range starts there, not in the gap before it.
    func testRangeSkipsTheGapBeforeTheFirstFrame() {
        let starts = frames(91, first: 1024, step: 512, timescale: 15360)
        let nominal = SampleRanges.make(duration: 3.067318)
        XCTAssertEqual(nominal.count, 1)
        let r = SampleRanges.aligned(nominal, toFrameStarts: starts, end: CMTime(value: 47_115, timescale: 15360))
        XCTAssertEqual(r[0].start, CMTime(value: 1024, timescale: 15360))
        XCTAssertEqual(r[0].end, CMTime(value: 1024 + 512 * 90, timescale: 15360), "ends on the start of the last frame")
    }

    /// A range ending past the last frame ends at the end of the video; without frames it stays as it is.
    func testRangePastTheLastFrameEndsAtTheVideoEndAndNoFramesKeepsIt() {
        let starts = frames(10, first: 0, step: 20, timescale: 600)
        let end = CMTime(value: 200, timescale: 600)
        let past = CMTimeRange(start: CMTime(value: 150, timescale: 600), duration: CMTime(value: 300, timescale: 600))
        let r = SampleRanges.aligned([past], toFrameStarts: starts, end: end)
        XCTAssertEqual(r[0].start, CMTime(value: 160, timescale: 600))
        XCTAssertEqual(r[0].end, end)
        XCTAssertEqual(SampleRanges.aligned([past], toFrameStarts: [], end: end), [past])
    }
}

final class QualitySearchBoundsTests: XCTestCase {
    /// Three failures must not waste the fourth trial: the last step stops at the ceiling.
    func testLastStepIsClampedToUpperBound() async throws {
        var s = QualitySearch(target: QualityTarget(minMeanPSNR: 40, minLowPSNR: 0), start: 0.58)
        s.lowerBound = 0.58
        // satisfied only by q >= 0.89
        let r = try await s.run(durationSeconds: 1) { q in
            (QualityMeasurement(frames: 10, meanPSNR: q >= 0.89 ? 41 : 30, lowPSNR: 30, minPSNR: 30), 1)
        }
        XCTAssertTrue(s.target.isMet(by: r.measurement), "trials: \(r.trials.map(\.quality))")
        XCTAssertEqual(r.quality, 0.90, accuracy: 0.001)
    }

    /// Starting above the floor, the descent lands exactly on the floor.
    func testDescentReachesFloor() async throws {
        var s = QualitySearch(target: QualityTarget(minMeanPSNR: 0, minLowPSNR: 0), start: 0.58)
        s.lowerBound = 0.52
        let r = try await s.run(durationSeconds: 1) { _ in (QualityMeasurement(frames: 10, meanPSNR: 50, lowPSNR: 50, minPSNR: 50), 1) }
        XCTAssertEqual(r.quality, 0.52, accuracy: 0.001)
    }
}

final class LocalizationTests: XCTestCase {
    /// The app's albums renamed into the app's language; never an album the user renamed.
    func testAppAlbumsFollowLanguage() {
        let key = OriginalsCleaner.reviewAlbumTitle
        XCTAssertEqual(LegacyName.renamedTitle(current: "RollZipper — Originali sostituiti", key: key, english: true), "RollZipper — Replaced Originals")
        XCTAssertEqual(LegacyName.renamedTitle(current: "RollZipper — Replaced Originals", key: key, english: false), "RollZipper — Originali sostituiti")
        XCTAssertEqual(LegacyName.renamedTitle(current: "OSxPhotoCompressor — Originali sostituiti", key: key, english: true), "RollZipper — Replaced Originals")
        XCTAssertNil(LegacyName.renamedTitle(current: "RollZipper — Replaced Originals", key: key, english: true))
        XCTAssertNil(LegacyName.renamedTitle(current: "Da eliminare", key: key, english: true))
        XCTAssertEqual(OriginalsCleaner.displayTitle(OriginalsCleaner.testAlbumTitle, english: true), "RollZipper — Test")
    }

    /// Every catalog text has Italian and English. Italian must be written even if equal to the key:
    /// the app's fallback language is English, and without the Italian table macOS would show English
    /// even to people using the app in Italian.
    func testStringCatalogIsComplete() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Sources/App/Localizable.xcstrings").standardizedFileURL
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = try XCTUnwrap(json?["strings"] as? [String: [String: Any]])
        XCTAssertGreaterThan(strings.count, 100)
        for (key, entry) in strings where entry["shouldTranslate"] as? Bool != false {
            let locs = entry["localizations"] as? [String: Any] ?? [:]
            for lang in ["it", "en"] { XCTAssertNotNil(locs[lang], "\(lang) missing: \(key)") }
            XCTAssertNil(entry["extractionState"].flatMap { $0 as? String == "stale" ? $0 : nil }, "text no longer used: \(key)")
        }
    }

    /// Notes stay Italian in the registry and are translated whole when shown.
    func testNotesTranslateToEnglish() {
        let cases = [
            ("risparmio insufficiente (87 % dell'originale)", "not enough savings (87% of the original)"),
            ("spazio su disco insufficiente: servono altri 3.2 GB liberi", "not enough disk space: another 3.2 GB of free space is needed"),
            ("escluso: modalità cinema", "excluded: cinematic mode"),
            ("verifica fallita: fotogramma 12 dura 0.0333 s invece di 0.0334 s", "verification failed: frame 12 lasts 0.0333 s instead of 0.0334 s"),
            ("verifica fallita: qualità 38.2 dB (p5 35.0) sotto l'obiettivo 40.0 (p5 37.0)", "verification failed: quality 38.2 dB (p5 35.0) below the target 40.0 (p5 37.0)"),
            ("verifica fallita: metadati: data mancante, posizione, preferito", "verification failed: metadata: missing date, location, favorite"),
            ("verifica fallita: traccia di metadati 2: campione 4 diverso", "verification failed: metadata track 2: sample 4 differs"),
            ("verifica fallita: date della traccia soun 1 diverse dall'originale", "verification failed: dates of soun track 1 differ from the original"),
            ("posizione diversa tra originale e copia: originale conservato", "location differs between original and copy: original kept"),
            ("originale cambiato dopo la verifica (modificato in foto): originale tolto dall'album di revisione",
             "original changed after verification (edited in photos): original removed from the review album"),
            (Job.lostCopyNote, "copy disappeared during confirmation: recover the original from Recently Deleted"),
            ("download da iCloud fermo da 120 s: interrotto", "iCloud download stalled for 120 s: stopped"),
            ("errore NSCocoaErrorDomain 4", "error NSCocoaErrorDomain 4"),
        ]
        for (it, en) in cases { XCTAssertEqual(NoteText.english(it), en) }
    }

    /// Every fixed note written by the app has a translation: no Italian word remains in the English text.
    func testFixedNotesLeaveNoItalian() {
        let notes = [PipelineError.assetMissing.description, PipelineError.verification("ordine delle tracce diverso").description,
                     PipelineError.verification("rotazione diversa").description,
                     PipelineError.verification("metadati in formato non standard (file riscritto da un altro programma): video lasciato intatto").description,
                     "copia ritrovata dopo un'interruzione: da riverificare", "originale non più presente in Foto",
                     "copia di prova sotto il nuovo preset: ricompressa (la copia di prova resta nell'album di prova)"]
            + SkipReason.allCases.map { PipelineError.excluded($0).description }
        let italian = ["della", "originale ", "copia", "verifica ", "escluso", "traccia", " è ", "già", "diverso", "intatto"]
        for n in notes {
            let en = NoteText.english(n)
            for w in italian { XCTAssertFalse(en.contains(w), "\(n) → \(en)") }
        }
    }
}

final class DiagnosticsTests: XCTestCase {
    func testTrackMetadataNoteHidesValues() {
        let n = DiagnosticReport.reportNote("verifica fallita: metadati delle tracce mancanti: traccia vide 1: mdta/com.apple.quicktime.camera.lens_model [] = UTF-8:Obiettivo segreto")
        XCTAssertEqual(n, "verifica fallita: metadati delle tracce mancanti")
        let f = DiagnosticReport.reportNote("verifica fallita: metadati in formato non standard (file riscritto da un altro programma): video lasciato intatto")
        XCTAssertTrue(f.hasPrefix("verifica fallita: metadati in formato non standard"))
    }

    func testScrubRemovesIdentifiersNamesAndPaths() {
        let s = DiagnosticReport.scrub("esiste già una copia (11111111-2222-4333-8444-555555555555/L0/001) di IMG_1234.MOV in /Users/mario/Pictures/x")
        XCTAssertFalse(s.contains("11111111-2222"))
        XCTAssertFalse(s.contains("IMG_1234"))
        XCTAssertFalse(s.contains("/Users/"))
    }

    func testReportHasNoPersonalData() {
        var j = Job(originalId: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE/L0/001", filename: "IMG_0001.MOV", originalBytes: 500_000_000)
        j.state = .failed
        j.note = "verifica fallita: copia 12345678-9ABC-4DEF-8123-456789ABCDEF/L0/001"
        let r = DiagnosticReport.make(jobs: [j], appVersion: "0.2.0-beta.1 (1)", osVersion: "test")
        XCTAssertFalse(r.contains("AAAAAAAA-BBBB"))
        XCTAssertFalse(r.contains("IMG_0001"))
        XCTAssertFalse(r.contains("12345678-9ABC"))
        XCTAssertTrue(r.contains("failed"))
    }

    func testReleaseVersionOrdering() {
        XCTAssertTrue(ReleaseVersion.isOlder("0.2.0-beta.1", than: "v0.2.0-beta.2"))
        XCTAssertTrue(ReleaseVersion.isOlder("0.2.0-beta.9", than: "v0.2.0-beta.10"))
        XCTAssertTrue(ReleaseVersion.isOlder("0.2.0-beta.3", than: "v0.2.0"))
        XCTAssertTrue(ReleaseVersion.isOlder("0.2.0", than: "v0.3.0-beta.1"))
        XCTAssertFalse(ReleaseVersion.isOlder("0.2.0", than: "v0.2.0-beta.3"))
        XCTAssertFalse(ReleaseVersion.isOlder("1.0.0", than: "v1.0.0"))
    }

    func testReleaseVersionRejectsMalformedTags() {
        XCTAssertTrue(ReleaseVersion.isValid("v1.2.3-rc-hotfix"))
        XCTAssertTrue(ReleaseVersion.isValid("v1.2.3-beta.1+build.7"))
        for bad in ["v", "", "vX.Y", "v1..2", "v1.2", "v1.2.3-", "v1.2.3.4", "v99.0.0+", "v1.2.3-beta..1", "v01.2.3", "v1.2.3-rc.01", "nightly"] {
            XCTAssertFalse(ReleaseVersion.isValid(bad), bad)
            XCTAssertFalse(ReleaseVersion.isOlder("0.2.0", than: bad), bad)
            XCTAssertFalse(ReleaseVersion.isOlder(bad, than: "9.9.9"), bad)
        }
        XCTAssertTrue(ReleaseVersion.isOlder("1.0.0-alpha", than: "1.0.0-alpha.1"))
        XCTAssertTrue(ReleaseVersion.isOlder("1.0.0-beta.2", than: "1.0.0-beta.11"))
        XCTAssertTrue(ReleaseVersion.isOlder("1.0.0-1", than: "1.0.0-alpha"))
        XCTAssertFalse(ReleaseVersion.isOlder("1.0.0+build.5", than: "1.0.0"))
        XCTAssertTrue(ReleaseVersion.isOlder("1.2.3-1", than: "1.2.3--1"))
        XCTAssertFalse(ReleaseVersion.isOlder("1.2.3--1", than: "1.2.3-1"))
        XCTAssertFalse(ReleaseVersion.isValid("v1.2.3-1٢"))
        XCTAssertTrue(ReleaseVersion.isOlder("1.2.3-9223372036854775808", than: "1.2.3-alpha"))
        XCTAssertTrue(ReleaseVersion.isOlder("1.2.3-9", than: "1.2.3-10"))
    }

    func testReportNeverIncludesMetadataValuesOrSystemErrorText() {
        var j = Job(originalId: "X/L0/001", filename: "Vacanza Roma.mov", originalBytes: 100)
        j.state = .failed
        j.note = "verifica fallita: metadati del file mancanti: mdta/com.apple.quicktime.location.ISO6709 [] = UTF-8:+41.9028+012.4964/, mdta/com.apple.quicktime.description [it-it] = UTF-8:Compleanno di Maria"
        var k = Job(originalId: "Y/L0/001", filename: "a.mov", originalBytes: 100)
        k.state = .failed
        k.note = "Error Domain=AVFoundationErrorDomain Code=-11800 \"Impossibile\" UserInfo={NSURL=file:///Users/mario/Cartella con spazi/Vacanza Roma.mov}"
        var c = Job(originalId: "Z/L0/001", filename: "b.mov", originalBytes: 100)
        c.state = .failed
        c.note = "verifica fallita: metadati del file mancanti: mdta/com.apple.quicktime.description [] = UTF-8:vedi mdta/segreto.Maria [x]"
        let r = DiagnosticReport.make(jobs: [j, k, c], appVersion: "t", osVersion: "t", excluded: ["Slow motion": 3])
        XCTAssertTrue(r.contains("Slow motion 3"))
        XCTAssertFalse(r.contains("segreto"))
        XCTAssertTrue(r.contains("com.apple.quicktime.location.ISO6709"))
        XCTAssertFalse(r.contains("41.9028"))
        XCTAssertFalse(r.contains("Maria"))
        XCTAssertFalse(r.contains("Roma"))
        XCTAssertFalse(r.contains("mario"))
        XCTAssertTrue(r.contains("AVFoundationErrorDomain -11800"))
        XCTAssertTrue(r.contains("missing file metadata: mdta/com.apple.quicktime.location.ISO6709"))
        XCTAssertTrue(r.contains("| error AVFoundationErrorDomain -11800 |"))
    }

    func testReportCapsDetailRowsKeepingFailuresFirst() {
        var jobs = (0..<300).map { i -> Job in
            var j = Job(originalId: "\(i)/L0/001", filename: "v.mov", originalBytes: 100)
            j.state = .verified; j.newBytes = 20; return j
        }
        jobs[299].state = .failed; jobs[299].note = "verifica fallita: rotazione diversa"
        let r = DiagnosticReport.make(jobs: jobs, appVersion: "t", osVersion: "t", maxRows: 10)
        XCTAssertTrue(r.contains("verification failed: different rotation"))
        XCTAssertTrue(r.contains("290 more videos omitted"))
        XCTAssertTrue(r.contains("−80 %"))
    }

}

final class InterruptedTestCopyTests: XCTestCase {
    func testUnverifiedTestCopyBelowPresetIsArchivedAndReencoded() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "prova", settings: .test)
        _ = try await s.claim("A/L0/001")
        try await s.update("A/L0/001") { $0.newId = "COPIA/L0/001"; $0.quality = 0.52; $0.meanPSNR = 40; $0.lowPSNR = 37; $0.wasHDR = false; $0.state = .failed }
        var max = PipelineSettings.test; max.preset = .maximum   // also a new test with a higher preset
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "tutto", settings: max)
        let j = await s.job("A/L0/001")
        XCTAssertNil(j?.newId)
        XCTAssertEqual(j?.archivedCopyIds, ["COPIA/L0/001"])
        XCTAssertEqual(j?.state, JobState.pending)
        XCTAssertEqual(j?.isTest, true)   // the new run is a test too
    }

    func testUnverifiedTestCopyIsArchivedWhenMovingToDefinitiveRun() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let s = JobStore(url: url)
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "prova", settings: .test)
        _ = try await s.claim("A/L0/001")
        try await s.update("A/L0/001") { $0.newId = "COPIA/L0/001"; $0.quality = 0.9; $0.meanPSNR = 45; $0.lowPSNR = 42; $0.wasHDR = false; $0.state = .failed }
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "tutto", settings: PipelineSettings())
        let j = await s.job("A/L0/001")
        XCTAssertNil(j?.newId)
        XCTAssertEqual(j?.archivedCopyIds, ["COPIA/L0/001"])
        XCTAssertEqual(j?.isTest, false)
    }
}

final class RobustnessTests: XCTestCase {
    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testDiskBudgetReservesAndFailsWhenNothingToWaitFor() async throws {
        let b = DiskBudget(volume: tmp(), margin: 100, available: { _ in 1_000 })
        try await b.reserve(800)                          // 1000 - 0 - 100 >= 800
        let r1 = await b.reservedBytes
        XCTAssertEqual(r1, 800)
        await b.release(800)
        do { try await b.reserve(950); XCTFail("should have failed") } catch PipelineError.noDiskSpace(let n) {
            XCTAssertEqual(n, 50)                          // 950 + 100 - 1000
        }
    }

    func testDiskBudgetWaitsForAnotherJobToRelease() async throws {
        let b = DiskBudget(volume: tmp(), margin: 0, available: { _ in 1_000 })
        try await b.reserve(700)
        let waiter = Task { try await b.reserve(600, pollNanoseconds: 10_000_000) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let r1 = await b.reservedBytes
        XCTAssertEqual(r1, 700)                            // the second one waits
        await b.release(700)
        try await waiter.value
        let r2 = await b.reservedBytes
        XCTAssertEqual(r2, 600)
    }

    func testDiskBudgetUnknownSpaceDoesNotBlock() async throws {
        let b = DiskBudget(volume: tmp(), available: { _ in nil })
        try await b.reserve(10_000_000_000_000)
    }

    func testRecoverImportsRelinksCopyMissingFromRegistry() async throws {
        let dir = tmp()
        let s = JobStore(url: dir.appendingPathComponent("jobs.json"))
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000), ("B/L0/001", "IMG_2.MOV", 1000)], batch: "b", settings: PipelineSettings())
        _ = try await s.claim("A/L0/001")
        let journal = ImportJournal(storeURL: s.url)
        try journal.record(.init(originalId: "A/L0/001", newId: "COPIA-A/L0/001", newBytes: 200, wasHDR: false,
                                 quality: 0.6, meanPSNR: 40, lowPSNR: 37, testCopy: false))
        try journal.record(.init(originalId: "B/L0/001", newId: "MAI-CREATA/L0/001", newBytes: 200, wasHDR: false,
                                 quality: 0.6, meanPSNR: 40, lowPSNR: 37, testCopy: false))
        let n = await s.recoverImports(journal) { $0 == "COPIA-A/L0/001" }
        XCTAssertEqual(n, 1)
        let a = await s.job("A/L0/001")
        XCTAssertEqual(a?.newId, "COPIA-A/L0/001")
        XCTAssertEqual(a?.quality, 0.6)
        XCTAssertEqual(a?.state, .pending)                  // to verify again, not to encode again
        let b = await s.job("B/L0/001")
        XCTAssertNil(b?.newId)                              // commit never happened: no link
        XCTAssertTrue(journal.entries().isEmpty)
        let produced = await s.producedIdentifiers()
        XCTAssertTrue(produced.contains("COPIA-A/L0/001"))  // excluded from later scans
    }

    func testRecoverImportsKeepsPreviousCopyArchived() async throws {
        let dir = tmp()
        let s = JobStore(url: dir.appendingPathComponent("jobs.json"))
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "b", settings: PipelineSettings())
        try await s.update("A/L0/001") { $0.newId = "VECCHIA/L0/001"; $0.state = .failed }
        let journal = ImportJournal(storeURL: s.url)
        try journal.record(.init(originalId: "A/L0/001", newId: "NUOVA/L0/001", newBytes: 200, wasHDR: false,
                                 quality: 0.6, meanPSNR: 40, lowPSNR: 37, testCopy: true))
        await s.recoverImports(journal) { _ in true }
        let a = await s.job("A/L0/001")
        XCTAssertEqual(a?.newId, "NUOVA/L0/001")
        XCTAssertEqual(a?.archivedCopyIds, ["VECCHIA/L0/001"])
        XCTAssertEqual(a?.testCopy, true)
    }

    func testVariedSetSpreadsAcrossGroupsAndIsStable() {
        func c(_ id: String, w: Int, year: Int, gps: Bool, d: Double, skip: SkipReason? = nil) -> VideoCandidate {
            VideoCandidate(localIdentifier: id, filename: id + ".mov",
                           creationDate: Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: 6, day: 1)),
                           durationSeconds: d, pixelWidth: w, pixelHeight: w * 9 / 16, fileSize: 100_000_000,
                           isFavorite: false, hasLocation: gps, skipReason: skip, estimatedOutputSize: 10_000_000)
        }
        var all: [VideoCandidate] = []
        for i in 0..<20 { all.append(c("recenti\(i)", w: 1920, year: 2024, gps: true, d: 30)) }
        all.append(c("vecchio", w: 640, year: 2012, gps: false, d: 20))
        all.append(c("4k", w: 3840, year: 2020, gps: true, d: 40))
        all.append(c("breve", w: 1280, year: 2018, gps: false, d: 5))
        all.append(c("lungo", w: 640, year: 2012, gps: false, d: 600))
        all.append(c("modificato", w: 640, year: 2010, gps: false, d: 20, skip: .edited))
        let set = LibraryScanner.pickVariedSet(all.shuffled(), count: 6)
        let ids = Set(set.map(\.localIdentifier))
        XCTAssertEqual(set.count, 6)
        XCTAssertTrue(ids.isSuperset(of: ["vecchio", "4k", "breve"]))
        XCTAssertFalse(ids.contains("lungo"))
        XCTAssertFalse(ids.contains("modificato"))
        XCTAssertEqual(Set(LibraryScanner.pickVariedSet(all.shuffled(), count: 6).map(\.localIdentifier)), ids)
        XCTAssertEqual(LibraryScanner.pickVariedSet(all, count: 100).count, 23)
    }

    func testColorComparison() {
        func info(_ p: String?, _ t: String?, _ m: String?, full: Bool = false, ten: Bool = false) -> SourceVideoInfo {
            SourceVideoInfo(width: 1920, height: 1080, nominalFPS: 30, durationSeconds: 10, fileSize: 1, codec: "avc1",
                            tenBit: ten, fullRange: full, colorPrimaries: p, transferFunction: t, yCbCrMatrix: m,
                            rotationDegrees: 0, audioTrackCount: 1)
        }
        let bt709 = info("ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2")
        let untagged = info(nil, nil, nil)
        XCTAssertFalse(CompressionPipeline.colorDiffers(bt709, bt709))
        XCTAssertFalse(CompressionPipeline.colorDiffers(untagged, info("SMPTE_C", "ITU_R_709_2", "ITU_R_601_4")))
        XCTAssertTrue(CompressionPipeline.colorDiffers(untagged, info("SMPTE_C", "ITU_R_709_2", "ITU_R_601_4", full: true)))
        XCTAssertTrue(CompressionPipeline.colorDiffers(bt709, info("SMPTE_C", "ITU_R_709_2", "ITU_R_601_4")))
        XCTAssertTrue(CompressionPipeline.colorDiffers(bt709, info("ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2", ten: true)))
        XCTAssertTrue(CompressionPipeline.colorDiffers(untagged, info("ITU_R_2020", "ITU_R_2100_HLG", "ITU_R_2020", ten: true)))
    }

    func testGeometryComparison() {
        func info(_ w: Int, _ h: Int, par: [Int]? = nil, clap: [String: Double]? = nil) -> SourceVideoInfo {
            SourceVideoInfo(width: w, height: h, nominalFPS: 30, durationSeconds: 10, fileSize: 1, codec: "avc1",
                            tenBit: false, fullRange: false, colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil,
                            rotationDegrees: 0, audioTrackCount: 1, pixelAspect: par, cleanAperture: clap)
        }
        XCTAssertFalse(CompressionPipeline.geometryDiffers(info(640, 1136, par: [639, 640]), info(640, 1136, par: [1278, 1280])))
        XCTAssertTrue(CompressionPipeline.geometryDiffers(info(640, 1136, par: [639, 640]), info(638, 1136)))
        XCTAssertTrue(CompressionPipeline.geometryDiffers(info(640, 1136, par: [639, 640]), info(640, 1136)))
        XCTAssertFalse(CompressionPipeline.geometryDiffers(info(1920, 1080), info(1920, 1080, par: nil)))
        XCTAssertTrue(CompressionPipeline.geometryDiffers(info(1920, 1080, clap: ["Width": 1916, "Height": 1080]), info(1920, 1080)))
        // aperture wider than the picture (607 on 606): players show everything, same as none
        let wide = info(606, 1080, clap: ["Width": 607, "Height": 1080, "HorizontalOffset": 0, "VerticalOffset": 0])
        XCTAssertNil(VideoTranscoder.effectiveCleanAperture(wide))
        XCTAssertFalse(CompressionPipeline.geometryDiffers(wide, info(606, 1080)))
        XCTAssertTrue(VideoTranscoder.cleanApertureFits(["Width": 1744, "Height": 1308], width: 1920, height: 1440))
        XCTAssertFalse(VideoTranscoder.cleanApertureFits(["Width": 1744, "Height": 1308, "HorizontalOffset": 100], width: 1920, height: 1440))
        XCTAssertFalse(VideoTranscoder.cleanApertureFits(["Width": 607, "Height": 1080], width: 606, height: 1080))
    }

    /// Local test: the "verified locally" state never makes the original deletable, the next
    /// test picks other videos and the final job puts it back in the queue (there is no copy in Photos).
    func testLocalTestNeverMakesOriginalsDeletable() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jobs-\(UUID().uuidString).json"); defer { try? FileManager.default.removeItem(at: url) }
        let s = JobStore(url: url)
        var local = PipelineSettings(); local.localTestFolder = "/tmp/prova"
        XCTAssertTrue(local.isTest)
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "prova", settings: local)
        try await s.update("A/L0/001") {
            $0.state = .checkedLocally; $0.newBytes = 400; $0.localCopyPath = "/tmp/prova/IMG_1 — compresso.MOV"
            $0.localOriginalPath = "/tmp/prova/IMG_1.MOV"
        }
        let verified = await s.verified().count
        XCTAssertEqual(verified, 0)
        let resumable = await s.resumableBatch()
        XCTAssertNil(resumable)
        try await s.enqueue([("A/L0/001", "IMG_1.MOV", 1000)], batch: "tutto", settings: PipelineSettings())
        let j = await s.job("A/L0/001")
        XCTAssertEqual(j?.state, JobState.pending)
        XCTAssertNil(j?.newId)
        XCTAssertNil(j?.localCopyPath)
    }

    /// Test folder: original with its name, copy "— compresso", numbered if the name is already there;
    /// emptying it removes all the content.
    func testLocalTestFolderNamesAndEmptying() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("prova-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("cartella")
        func files() throws -> (URL, URL) {
            let a = root.appendingPathComponent(UUID().uuidString + ".MOV"), b = root.appendingPathComponent(UUID().uuidString + ".mp4")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("c".utf8).write(to: a); try Data("o".utf8).write(to: b)
            return (a, b)
        }
        var (c, o) = try files()
        let first = try CompressionPipeline.keepLocally(copy: c, original: o, filename: "IMG_1.mp4", in: folder, english: false)
        XCTAssertEqual(first.copy.lastPathComponent, "IMG_1 — compresso.MOV")
        XCTAssertEqual(first.original.lastPathComponent, "IMG_1.mp4")
        (c, o) = try files()
        let second = try CompressionPipeline.keepLocally(copy: c, original: o, filename: "IMG_1.mp4", in: folder, english: false)
        XCTAssertEqual(second.copy.lastPathComponent, "IMG_1 (2) — compresso.MOV")
        XCTAssertEqual(try String(contentsOf: second.original, encoding: .utf8), "o")
        try CompressionPipeline.emptyLocalTestFolder(folder)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [])
        (c, o) = try files()
        let english = try CompressionPipeline.keepLocally(copy: c, original: o, filename: "IMG_1.mp4", in: folder, english: true)
        XCTAssertEqual(english.copy.lastPathComponent, "IMG_1 — compressed.MOV")
    }

    /// Test folder in both languages: the existing one is found; a new test uses the app's
    /// language and deletes the other language's one, without touching the rest of Movies.
    func testLocalTestFolderFollowsLanguage() throws {
        let fm = FileManager.default
        let movies = fm.temporaryDirectory.appendingPathComponent("filmati-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: movies) }
        let it = movies.appendingPathComponent("RollZipper — Prova"), en = movies.appendingPathComponent("RollZipper — Test")
        let mine = movies.appendingPathComponent("Vacanze")
        try fm.createDirectory(at: mine, withIntermediateDirectories: true)
        // no folder: the one in the app's language
        XCTAssertEqual(CompressionPipeline.localTestFolder(in: movies, english: true).lastPathComponent, en.lastPathComponent)
        // test run in Italian, app now in English: the Italian folder is shown
        try fm.createDirectory(at: it, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: it.appendingPathComponent("IMG_1.MOV"))
        XCTAssertEqual(CompressionPipeline.localTestFolder(in: movies, english: true).lastPathComponent, it.lastPathComponent)
        // new test in English: English folder empty, Italian one deleted, the rest intact
        let folder = try CompressionPipeline.newLocalTestFolder(in: movies, english: true)
        XCTAssertEqual(folder.lastPathComponent, en.lastPathComponent)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [".rollzipper-prova"])
        XCTAssertFalse(fm.fileExists(atPath: it.path))
        XCTAssertTrue(fm.fileExists(atPath: mine.path))
        XCTAssertEqual(CompressionPipeline.localTestFolder(in: movies, english: true).lastPathComponent, en.lastPathComponent)
        // the new folder is marked: switching back to Italian deletes it
        _ = try CompressionPipeline.newLocalTestFolder(in: movies, english: false)
        XCTAssertFalse(fm.fileExists(atPath: en.path))
    }

    /// A user folder with the test's English name is never emptied or deleted.
    func testUserFolderWithTestNameIsNeverDeleted() throws {
        let fm = FileManager.default
        let movies = fm.temporaryDirectory.appendingPathComponent("filmati-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: movies) }
        let en = movies.appendingPathComponent("RollZipper — Test")
        try fm.createDirectory(at: en, withIntermediateDirectories: true)
        try Data("mio".utf8).write(to: en.appendingPathComponent("video.mov"))
        // app in Italian: the user's English folder stays
        _ = try CompressionPipeline.newLocalTestFolder(in: movies, english: false)
        XCTAssertTrue(fm.fileExists(atPath: en.appendingPathComponent("video.mov").path))
        // app in English: the test refuses to start
        XCTAssertThrowsError(try CompressionPipeline.checkNewLocalTestFolder(in: movies, english: true))
        XCTAssertThrowsError(try CompressionPipeline.newLocalTestFolder(in: movies, english: true))
        XCTAssertTrue(fm.fileExists(atPath: en.appendingPathComponent("video.mov").path))
    }

    /// Metadata a .mov copy would lose: ffmpeg keys (`itsk/`) and ISO keys except the software.
    func testUnportableMetadataDetection() {
        func item(_ key: String, _ space: AVMetadataKeySpace) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = AVMetadataItem.identifier(forKey: key as NSString, keySpace: space)
            m.value = "x" as NSString
            return m
        }
        let iso = AVMetadataKeySpace(rawValue: "uiso")
        XCTAssertFalse(VideoTranscoder.hasUnportableMetadata([item("swre", iso), item("com.apple.quicktime.make", .quickTimeMetadata)]))
        XCTAssertTrue(VideoTranscoder.hasUnportableMetadata([item("swre", iso), item("date", iso)]))
        XCTAssertTrue(VideoTranscoder.hasUnportableMetadata([item("\0\0\0\u{1}", AVMetadataKeySpace(rawValue: "itsk"))]))
    }
}

final class FrameTimingTests: XCTestCase {
    private func frames(_ d: [Double]) -> [CompressionPipeline.ShownFrame] {
        var t = 0.0
        return d.map { x in defer { t += x }; return CompressionPipeline.ShownFrame(time: t, duration: x) }
    }

    func testIdenticalFramesHaveNoDifference() {
        let a = frames([0.033, 0.033, 0.06])
        XCTAssertNil(CompressionPipeline.frameTimingDifference(a, a))
    }

    /// Only the last frame has a different duration: the case retried without frame reordering.
    func testOnlyLastFrameDurationIsRecognized() {
        let d = CompressionPipeline.frameTimingDifference(frames([0.033, 0.033, 0.06]), frames([0.033, 0.033, 0.03]))
        XCTAssertEqual(d, .duration(index: 2, copy: 0.03, original: 0.06, isLast: true))
    }

    func testMiddleFrameDurationIsNotTheLast() {
        let a = frames([0.033, 0.033, 0.033])
        let b = [a[0], CompressionPipeline.ShownFrame(time: a[1].time, duration: 0.02), a[2]]
        XCTAssertEqual(CompressionPipeline.frameTimingDifference(a, b), .duration(index: 1, copy: 0.02, original: 0.033, isLast: false))
    }

    func testTimesAndCountComeFirst() {
        let a = frames([0.033, 0.033])
        XCTAssertEqual(CompressionPipeline.frameTimingDifference(a, frames([0.033])), .count(original: 2, copy: 1))
        XCTAssertEqual(CompressionPipeline.frameTimingDifference([], []), .count(original: 0, copy: 0))
        let shifted = [a[0], CompressionPipeline.ShownFrame(time: 0.05, duration: 0.03)]
        XCTAssertEqual(CompressionPipeline.frameTimingDifference(a, shifted), .time(index: 1, copy: 0.05, original: 0.033))
    }
}

final class HoldLastFrameTests: XCTestCase {
    /// Frames come out one step late; at the end the last one remains, to be adjusted.
    func testFramesAreDelayedByOneAndTheLastIsKept() {
        var h = HoldLastFrame<String>()
        XCTAssertEqual(h.push("A", isFrame: true), [])
        XCTAssertEqual(h.push("B", isFrame: true), ["A"])
        XCTAssertEqual(h.finish(), "B")
        XCTAssertNil(h.finish())
    }

    /// A marker never jumps over the frame held back; after a final marker there is no
    /// "last frame" to adjust (its duration is defined by the marker).
    func testMarkerFlushesTheHeldFrameFirst() {
        var h = HoldLastFrame<String>()
        _ = h.push("A", isFrame: true)
        XCTAssertEqual(h.push("B", isFrame: true), ["A"])
        XCTAssertEqual(h.push("M", isFrame: false), ["B", "M"])
        XCTAssertNil(h.finish())
    }
}

/// Data created when the app was called OSxPhotoCompressor: registry and preferences must not be lost.
final class LegacyNameTests: XCTestCase {
    private var base: URL!
    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("rollzipper-legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func write(_ text: String, _ path: String) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func read(_ path: String) -> String? { try? String(contentsOf: base.appendingPathComponent(path), encoding: .utf8) }

    func testOldSupportFolderMovesToNewName() throws {
        try write("registro", "OSxPhotoCompressor/jobs.json")
        try write("diario", "OSxPhotoCompressor/importazioni-in-corso/x.json")
        let dir = LegacyName.supportDirectory(in: base, newName: "RollZipper")
        XCTAssertEqual(dir.lastPathComponent, "RollZipper")
        XCTAssertEqual(read("RollZipper/jobs.json"), "registro")
        XCTAssertEqual(read("RollZipper/importazioni-in-corso/x.json"), "diario")
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("OSxPhotoCompressor").path))
    }

    func testNewSupportFolderWinsAndOldIsUntouched() throws {
        try write("vecchio", "OSxPhotoCompressor/jobs.json")
        try write("nuovo", "RollZipper/jobs.json")
        XCTAssertEqual(LegacyName.supportDirectory(in: base, newName: "RollZipper").lastPathComponent, "RollZipper")
        XCTAssertEqual(read("RollZipper/jobs.json"), "nuovo")
        XCTAssertEqual(read("OSxPhotoCompressor/jobs.json"), "vecchio")
    }

    func testEmptyNewFolderReceivesOldRegistry() throws {
        try write("registro", "OSxPhotoCompressor/jobs.json")
        try write("lotti", "OSxPhotoCompressor/batches.json")
        try write("altro", "RollZipper/batches.json")
        XCTAssertEqual(LegacyName.supportDirectory(in: base, newName: "RollZipper").lastPathComponent, "RollZipper")
        XCTAssertEqual(read("RollZipper/jobs.json"), "registro")
        XCTAssertEqual(read("RollZipper/batches.json"), "altro", "a file already in the new folder is not overwritten")
        XCTAssertEqual(read("OSxPhotoCompressor/batches.json"), "lotti", "and the old folder's one stays where it is")
    }

    func testLegacyTestAlbumTitleIsRenamedInSavedBatch() throws {
        let json = #"{"testAlbumTitle":"OSxPhotoCompressor — Prova"}"#.data(using: .utf8)!
        XCTAssertEqual(try JSONDecoder().decode(PipelineSettings.self, from: json).testAlbumTitle, OriginalsCleaner.testAlbumTitle)
    }

    func testNoFoldersGivesNewName() {
        XCTAssertEqual(LegacyName.supportDirectory(in: base, newName: "RollZipper").lastPathComponent, "RollZipper")
    }

    func testDefaultsMigrateOnceWithAlbumIdsUnderNewTitles() throws {
        let suite = "rollzipper-legacy-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(false, forKey: "giaImpostato")
        d.set([OriginalsCleaner.testAlbumTitle: "ALBUM-NUOVO"], forKey: "technicalAlbumIds")
        let legacy: [String: Any] = [
            "technicalAlbumIds": ["OSxPhotoCompressor — Originali sostituiti": "ALBUM-1", "OSxPhotoCompressor — Prova": "ALBUM-2"],
            "giaImpostato": true,
            "controllaAggiornamenti": false,
        ]
        LegacyName.migrateDefaults(to: d, from: legacy)
        XCTAssertEqual(d.dictionary(forKey: "technicalAlbumIds") as? [String: String],
                       [OriginalsCleaner.reviewAlbumTitle: "ALBUM-1", OriginalsCleaner.testAlbumTitle: "ALBUM-NUOVO"],
                       "missing albums are added, those already created under the new name stay")
        XCTAssertEqual(d.object(forKey: "controllaAggiornamenti") as? Bool, false)
        XCTAssertEqual(d.object(forKey: "giaImpostato") as? Bool, false, "a value already present is not overwritten")
        // second time: nothing to copy again, even if the value changed in the meantime
        d.set(true, forKey: "controllaAggiornamenti")
        LegacyName.migrateDefaults(to: d, from: legacy)
        XCTAssertEqual(d.object(forKey: "controllaAggiornamenti") as? Bool, true)
    }

    func testOldSourceMarkerIsIgnoredInMetadataComparison() async throws {
        func item(_ key: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = AVMetadataItem.identifier(forKey: key, keySpace: .quickTimeMetadata)
            m.value = "x" as NSString
            return m
        }
        let entries = try await CompressionPipeline.metadataEntries([item(LegacyName.sourceKey), item(CompressionPipeline.sourceKey)])
        XCTAssertEqual(entries, [:])
    }
}

/// Videos skipped for insufficient savings: they don't come back to the to-compress list on every run,
/// until a preset that compresses more than the one they were tried with is chosen.
final class RememberedSkipTests: XCTestCase {
    private func tmpURL() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("js-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("jobs.json")
    }

    private func skip(_ j: inout Job, _ preset: QualityPreset) {
        j.state = .skipped; j.note = PipelineError.notWorthIt(100, 95).description; j.markNotWorthIt(under: preset)
    }

    func testNotWorthItIsRememberedUntilAPresetThatCompressesMore() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1), ("B/L0/001", "b", 1), ("C/L0/001", "c", 1)],
                            batch: "b1", settings: PipelineSettings())
        try await s.update("A/L0/001") { self.skip(&$0, .balanced) }
        try await s.update("B/L0/001") { $0.state = .skipped; $0.note = PipelineError.excluded(.nonStandardMetadata).description }
        try await s.update("C/L0/001") { $0.state = .failed; $0.note = "verifica fallita: x" }
        let balanced = await s.notWorthItIdentifiers(preset: .balanced)
        let maximum = await s.notWorthItIdentifiers(preset: .maximum)
        let lighter = await s.notWorthItIdentifiers(preset: .maxSavings)
        XCTAssertEqual(balanced, ["A/L0/001"])
        XCTAssertEqual(maximum, ["A/L0/001"], "with more quality the copy would be even bigger")
        XCTAssertEqual(lighter, [], "with Savings the video is tried again")
    }

    /// Put back in the queue with Savings and never finished (pause, failed download): with Balanced it stays excluded.
    func testRequeuedVideoKeepsItsEarlierSkip() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: PipelineSettings())
        try await s.update("A/L0/001") { self.skip(&$0, .balanced) }
        var light = PipelineSettings(); light.preset = .maxSavings
        try await s.enqueue([("A/L0/001", "a", 1)], batch: "b2", settings: light)
        let balanced = await s.notWorthItIdentifiers(preset: .balanced)
        let lighter = await s.notWorthItIdentifiers(preset: .maxSavings)
        XCTAssertEqual(balanced, ["A/L0/001"])
        XCTAssertEqual(lighter, [])
        try await s.update("A/L0/001") { $0.state = .checkedLocally }
        let tested = await s.notWorthItIdentifiers(preset: .balanced)
        XCTAssertEqual(tested, ["A/L0/001"], "a successful local test does not compress the original in Photos")
        try await s.update("A/L0/001") { $0.state = .verified }
        let done = await s.notWorthItIdentifiers(preset: .balanced)
        XCTAssertEqual(done, [], "compressed with Savings: no longer excluded")
    }

    /// The lightest preset among those the video was rejected with is what counts.
    func testLightestPresetWins() {
        var j = Job(originalId: "A", filename: "a", originalBytes: 1)
        j.markNotWorthIt(under: .balanced); j.markNotWorthIt(under: .maxSavings); j.markNotWorthIt(under: .maximum)
        XCTAssertEqual(j.notWorthItPreset, .maxSavings)
    }

    /// Registry written before this field: the rejection is derived from the note and its batch's preset.
    func testOlderRegistryIsReadFromNoteAndBatch() async throws {
        let url = tmpURL()
        let s1 = JobStore(url: url)
        var maximum = PipelineSettings(); maximum.preset = .maximum
        try await s1.enqueue([("A/L0/001", "a", 1)], batch: "b1", settings: maximum)
        try await s1.update("A/L0/001") { $0.state = .skipped; $0.note = PipelineError.notWorthIt(100, 95).description }
        let s2 = JobStore(url: url)
        let atMaximum = await s2.notWorthItIdentifiers(preset: .maximum)
        let atBalanced = await s2.notWorthItIdentifiers(preset: .balanced)
        XCTAssertEqual(atMaximum, ["A/L0/001"])
        XCTAssertEqual(atBalanced, [], "rejected with Maximum: tried again with Balanced")
    }

    /// Non-standard metadata: the file does not change, the video is not tried again with any preset.
    func testNonStandardMetadataIsRememberedWithAnyPreset() async throws {
        let s = JobStore(url: tmpURL())
        try await s.enqueue([("A/L0/001", "a", 1), ("B/L0/001", "b", 1), ("C/L0/001", "c", 1), ("D/L0/001", "d", 1)],
                            batch: "b1", settings: PipelineSettings())
        try await s.update("A/L0/001") { $0.record(.excluded(.nonStandardMetadata), preset: .balanced) }
        try await s.update("B/L0/001") { $0.record(.notWorthIt(100, 95), preset: .balanced) }
        try await s.update("C/L0/001") { $0.record(.verification("x"), preset: .balanced) }
        try await s.update("D/L0/001") { $0.record(.excluded(.edited), preset: .balanced) }
        let lighter = await s.rememberedSkips(preset: .maxSavings)
        let balanced = await s.rememberedSkips(preset: .balanced)
        XCTAssertEqual(lighter, ["A/L0/001": .nonStandardMetadata])
        XCTAssertEqual(balanced, ["A/L0/001": .nonStandardMetadata, "B/L0/001": .notWorthIt],
                       "changes in Photos are checked again at every analysis, errors are retried")
        let job = await s.job("A/L0/001")
        XCTAssertEqual(job?.state, .skipped)
        XCTAssertEqual(job?.note, "escluso: metadati non standard")
        // put back in the queue: it doesn't go back to waiting (Resume would download it again) and stays excluded
        try await s.enqueue([("A/L0/001", "a", 1), ("D/L0/001", "d", 1)], batch: "b2", settings: PipelineSettings())
        let queued = await s.pending(batch: "b2").map(\.originalId)
        XCTAssertEqual(queued, ["D/L0/001"])
        let requeued = await s.rememberedSkips(preset: .maximum)
        XCTAssertEqual(requeued["A/L0/001"], .nonStandardMetadata)
        let finished = await s.isBatchFinished("b2")
        XCTAssertFalse(finished)
    }

    /// Registry written before this field: non-standard metadata is recognized from the note.
    func testOlderRegistryRemembersNonStandardMetadataFromNote() async throws {
        let url = tmpURL()
        let s1 = JobStore(url: url)
        try await s1.enqueue([("A/L0/001", "a", 1), ("B/L0/001", "b", 1)], batch: "b1", settings: PipelineSettings())
        try await s1.update("A/L0/001") { $0.state = .skipped; $0.note = "escluso: metadati non standard" }
        try await s1.update("B/L0/001") { $0.state = .skipped; $0.note = "escluso: modificato in foto" }
        let s2 = JobStore(url: url)
        let skips = await s2.rememberedSkips(preset: .maxSavings)
        XCTAssertEqual(skips, ["A/L0/001": .nonStandardMetadata])
    }

    func testRememberedMetadataSkipLeavesTheCandidateListAndComesBack() {
        func c(_ id: String, _ skip: SkipReason?) -> VideoCandidate {
            VideoCandidate(localIdentifier: id, filename: id + ".mov", creationDate: nil, durationSeconds: 10,
                           pixelWidth: 1920, pixelHeight: 1080, fileSize: 100, isFavorite: false, hasLocation: false,
                           skipReason: skip, estimatedOutputSize: 40)
        }
        let all = [c("ffmpeg", nil), c("leggero", .notWorthIt), c("tornato", .nonStandardMetadata), c("cinema", .cinematic)]
        let r = LibraryScanner.applyRememberedSkips(all, skips: ["ffmpeg": .nonStandardMetadata,
                                                                 "leggero": .nonStandardMetadata, "cinema": .nonStandardMetadata])
        XCTAssertEqual(r.map(\.skipReason), [.nonStandardMetadata, .nonStandardMetadata, nil, .cinematic])
        XCTAssertEqual(LibrarySummary(r).skipped[.nonStandardMetadata], 2)
    }

    func testRememberedSkipsLeaveTheCandidateListAndComeBack() {
        func c(_ id: String, _ skip: SkipReason?) -> VideoCandidate {
            VideoCandidate(localIdentifier: id, filename: id + ".mov", creationDate: nil, durationSeconds: 10,
                           pixelWidth: 1920, pixelHeight: 1080, fileSize: 100, isFavorite: false, hasLocation: false,
                           skipReason: skip, estimatedOutputSize: 40)
        }
        let all = [c("nuovo", nil), c("ricordato", nil), c("tornato", .notWorthIt), c("modificato", .edited)]
        let r = LibraryScanner.applyRememberedSkips(all, skips: ["ricordato": .notWorthIt, "modificato": .notWorthIt])
        XCTAssertEqual(r.map(\.skipReason), [nil, .notWorthIt, nil, .edited])
        XCTAssertEqual(r.map(\.estimatedSavings), [60, 0, 60, 0])
        XCTAssertEqual(LibrarySummary(r).skipped[.notWorthIt], 1)
        XCTAssertEqual(LibrarySummary(r).eligibleCount, 2)
    }
}
