import AVFoundation
import XCTest

/// Integration tests on real videos. They run only if the folder given by
/// ROLLZIPPER_SAMPLES exists (default: spike-output/samples at the repo root), with files named by role:
/// - `sdr-1440p30-fullrange.mov`: 1440p30 H.264 full range
/// - `hdr-4k60-hlg.mov`: 4K60 HEVC HLG 10 bit
/// - `sdr-1080p30-hevc.mov`: 1080p30 HEVC
/// - `preroll-dolbyvision.mov`: iPhone with pre-roll in the edit list (e.g. iPhone 13, Dolby Vision)
/// - `metadata-edit-offset.mov`: iPhone with a metadata track (faces) whose edit list starts at 1/30 s into the media
/// - `last-frame-trimmed.mov`: iPhone at 600 ticks/s with the last frame cut by the edit list and timed metadata tracks
/// - `video-ends-early.mov`: iPhone where the video track ends one tick before the movie (a metadata track is longer)
/// - `metadata-10000.mov`: iPhone with a metadata track at 10000 ticks/s in a movie at 600
/// - `untagged-color.mov`: video saved from the web, H.264 without colour tags
/// - `non-square-pixels.mov`: H.264 640×1136 with non-square pixels (639:640)
/// - `clean-aperture.mov`: 1920×1440 with a 1744×1308 clean aperture
/// - `clean-aperture-too-wide.mov`: 606×1080 declaring a 607×1080 aperture (wider than the picture)
/// - `iso-software.mov`: Instagram video with the software in ISO format (`udta/swre`)
/// - `last-frame-long-h264.mov`: H.264 with B-frames and variable frame rate, last frame longer than the others
/// - `last-frame-long-60fps.mov`: iPhone H.264 at 60 fps, last frame of about 1/30 s
/// - `last-frame-long-hevc.mov`: HEVC (also a renamed .mp4) with the last frame longer than the interval
/// - `sample-start-sliver.mov`: 30 fps at 1/1,000,000 s (Dreamina, ffmpeg): the middle sample range starts 0.33 µs before a frame
/// - `sample-start-gap.mov`: renamed .mp4 with B-frames whose first frame is at 0.0667 s (gap at the start)
/// - `empty-metadata-track.mov`: iPhone 11 (iOS 15.4) with a video-orientation metadata track that has no samples
/// Without the files the test is skipped. No video is included in the repository.
final class TranscodeIntegrationTests: XCTestCase {

    private var samplesDir: URL {
        if let p = ProcessInfo.processInfo.environment["ROLLZIPPER_SAMPLES"] { return URL(fileURLWithPath: p) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("spike-output/samples")
    }

    private func sample(_ role: String) throws -> URL {
        let f = samplesDir.appendingPathComponent(role + ".mov")
        guard FileManager.default.fileExists(atPath: f.path) else {
            throw XCTSkip("sample video \(role).mov not available in \(samplesDir.path)")
        }
        return f
    }

    private var tmp: URL { FileManager.default.temporaryDirectory.appendingPathComponent("rollzipper-it-\(UUID().uuidString)") }

    /// A timed metadata track with no samples and no metadata of its own carries nothing: AVAssetWriter can't
    /// write it, so the copy goes without it and the verification doesn't count it.
    func testEmptyTimedMetadataTrackIsLeftOut() async throws {
        let src = try sample("empty-metadata-track")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("copy.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let source = try await AVURLAsset(url: src).loadTracks(withMediaType: .metadata).count
        let copy = try await AVURLAsset(url: out).loadTracks(withMediaType: .metadata).count
        XCTAssertEqual(source, 3)
        XCTAssertEqual(copy, 2, "the two tracks with samples (faces, Live Photo) are copied")
        let missing = try await CompressionPipeline.missingTrackMetadata(source: src, output: out)
        XCTAssertEqual(missing, [], "each copied track ends where its own original ends")
        XCTAssertNil(try CompressionPipeline.containerDatesDifference(source: src, output: out))
        // declared ends: each copied metadata track ends where its own original ends (19795 and 19805 ticks)
        let ends = { (m: TrackEnds.Movie) in m.tracks.filter { $0.handler == "meta" }.map { $0.edit?.duration } }
        XCTAssertEqual(ends(try TrackEnds.read(out)), ends(try TrackEnds.read(src)))
        XCTAssertEqual(try TrackEnds.read(src).tracks.filter { $0.handler == "meta" }.count, 2, "the empty track isn't paired")
        let a = try await CompressionPipeline.displayedFrames(src), b = try await CompressionPipeline.displayedFrames(out)
        XCTAssertNil(CompressionPipeline.frameTimingDifference(a, b))
    }

    /// Quality search on sample ranges: boundaries aligned to frames, no "frames not aligned".
    func testQualityProbeOnASampleStartingInsideAFrame() async throws { try await qualityProbeOnSampleBoundaries("sample-start-sliver") }
    func testQualityProbeOnASampleStartingBeforeTheFirstFrame() async throws { try await qualityProbeOnSampleBoundaries("sample-start-gap") }

    private func qualityProbeOnSampleBoundaries(_ role: String) async throws {
        let src = try sample(role)
        let info = try await VideoTranscoder.probe(url: src)
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let found = try await QualityProbe.search(source: src, info: info, preset: .balanced, workDirectory: dir)
        print("\(role): quality \(found.quality), PSNR \(found.measurement.meanPSNR)")
        XCTAssertGreaterThan(found.measurement.meanPSNR, 30, "\(role): frames paired correctly")
        // final check on the whole copy, as the pipeline does it
        let out = dir.appendingPathComponent("full.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(found.quality))
        for r in try await CompressionPipeline.verificationRanges(source: src, duration: info.durationSeconds) {
            let m = try await FrameComparator.measure(reference: src, distorted: out, timeRange: r)
            XCTAssertGreaterThan(m.meanPSNR, 30, "\(role): whole copy, frames paired correctly")
        }
    }

    /// Constant quality on 8-bit SDR: the writer accepts the key, the measured quality grows with q.
    func testConstantQualitySDRSampleAndPSNR() async throws {
        let src = try sample("sdr-1440p30-fullrange")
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
            print("SDR q=\(q): \(m.frames) frames, PSNR \(m.meanPSNR) (p5 \(m.lowPSNR)), \(size) bytes")
        }
        XCTAssertGreaterThan(results[0].1.frames, 60)
        XCTAssertEqual(results[0].1.frames, results[1].1.frames)
        XCTAssertGreaterThan(results[1].1.meanPSNR, results[0].1.meanPSNR + 1, "more quality → more PSNR")
        XCTAssertGreaterThan(results[1].2, results[0].2, "more quality → bigger file")
        XCTAssertGreaterThan(results[0].1.meanPSNR, 30, "plausible PSNR: frames aligned")
    }

    /// Real case from the end-to-end test: iPhone 13 Dolby Vision with 8 pre-roll frames
    /// (negative timestamps). The copy must have the same **visible** frames, at the same instants.
    func testPreRollFramesAreNotCounted() async throws {
        let src = try sample("preroll-dolbyvision")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("preroll.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let a = try await CompressionPipeline.displayedFrames(src)
        let b = try await CompressionPipeline.displayedFrames(out)
        print("visible frames: original \(a.count), copy \(b.count)")
        XCTAssertEqual(a.count, b.count)
        XCTAssertEqual(zip(a, b).map { abs($0.time - $1.time) }.max() ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(zip(a, b).map { abs($0.duration - $1.duration) }.max() ?? 1, 0, accuracy: 0.001, "presentation durations")
    }

    /// Whole file (final verification): colour range and container metadata kept,
    /// comparison with identical timestamps over the same range.
    func testFullTranscodeKeepsRangeAndFileMetadata() async throws {
        let src = try sample("sdr-1440p30-fullrange")
        let info = try await VideoTranscoder.probe(url: src)
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("full.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.58),
                                            extraMetadata: [VideoTranscoder.metadataItem(key: CompressionPipeline.sourceKey, value: "x")])
        let o = try await VideoTranscoder.probe(url: out)
        XCTAssertEqual(o.fullRange, info.fullRange, "colour range")
        XCTAssertEqual(o.colorPrimaries, info.colorPrimaries)
        XCTAssertEqual(o.transferFunction, info.transferFunction)
        XCTAssertEqual(o.yCbCrMatrix, info.yCbCrMatrix)
        let missing = try await CompressionPipeline.missingFileMetadata(source: src, output: out)
        XCTAssertEqual(missing, [], "file metadata lost")
        let timed = try await AVURLAsset(url: src).loadTracks(withMediaType: .metadata)
        XCTAssertFalse(timed.isEmpty, "the sample has timed metadata")
        let trackMissing = try await CompressionPipeline.missingTrackMetadata(source: src, output: out)
        XCTAssertEqual(trackMissing, [], "track metadata lost")
        // movie, track and media dates of the original; an altered date does not pass the verification
        XCTAssertNil(try CompressionPipeline.containerDatesDifference(source: src, output: out))
        var altered = try ContainerDates.read(src)
        altered.movie.created += 86_400
        try ContainerDates.copy(from: altered, to: out)
        XCTAssertNotNil(try CompressionPipeline.containerDatesDifference(source: src, output: out))
        let r = SampleRanges.make(duration: info.durationSeconds, length: 3)[1]
        let m = try await FrameComparator.measure(reference: src, distorted: out, timeRange: r)
        XCTAssertGreaterThan(m.frames, 30)
        XCTAssertGreaterThan(m.meanPSNR, 35)
    }

    /// Real test: the original cuts the last frame (edit list shorter than the samples). The copy must
    /// end at the same instant and keep track metadata and timed tracks with their links.
    func testTrimmedLastFrameAndTimedMetadata() async throws {
        let src = try sample("last-frame-trimmed")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("trimmed.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let a = try await CompressionPipeline.displayedFrames(src)
        let b = try await CompressionPipeline.displayedFrames(out)
        XCTAssertEqual(a.count, b.count)
        XCTAssertEqual(a.last?.duration ?? 0, b.last?.duration ?? 1, accuracy: 0.001, "duration of the last frame")
        XCTAssertEqual(zip(a, b).map { abs($0.duration - $1.duration) }.max() ?? 1, 0, accuracy: 0.001)
        let trackMissing = try await CompressionPipeline.missingTrackMetadata(source: src, output: out)
        XCTAssertEqual(trackMissing, [])
    }

    /// Real test: the last frame lasts longer (or shorter) than the interval between frames. The decoder
    /// delivers frames without duration, so without correction the encoder invents the last one's.
    /// Without frame reordering (the pipeline's second attempt) the real duration always reaches the copy.
    func testLastFrameKeepsItsOwnDurationWithoutReordering() async throws {
        for role in ["last-frame-long-h264", "last-frame-long-60fps", "last-frame-long-hevc"] {
            let src = try sample(role)
            let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
            let out = dir.appendingPathComponent(role + ".mov")
            try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40), allowFrameReordering: false)
            let a = try await CompressionPipeline.displayedFrames(src)
            let b = try await CompressionPipeline.displayedFrames(out)
            XCTAssertEqual(a.count, b.count, role)
            XCTAssertEqual(a.last?.duration ?? 0, b.last?.duration ?? 1, accuracy: 0.001, "\(role): duration of the last frame")
            XCTAssertEqual(zip(a, b).map { abs($0.duration - $1.duration) }.max() ?? 1, 0, accuracy: 0.001, role)
        }
    }

    /// Real test: every track of the copy ends exactly where it ends in the original, even when the
    /// video track is shorter than the movie or a track has a timescale different from the movie's.
    func testEveryTrackEndsWhereTheOriginalEnds() async throws {
        for role in ["video-ends-early", "metadata-10000"] {
            let src = try sample(role)
            let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
            let out = dir.appendingPathComponent(role + ".mov")
            try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
            let s = try TrackEnds.read(src), o = try TrackEnds.read(out)
            XCTAssertEqual(o.scale, s.scale, role)
            for h in Set(s.tracks.map(\.handler)) {
                XCTAssertEqual(o.tracks.filter { $0.handler == h }.map(\.duration),
                               s.tracks.filter { $0.handler == h }.map(\.duration), "\(role): end of the \(h) tracks")
            }
            let a = try await CompressionPipeline.displayedFrames(src), b = try await CompressionPipeline.displayedFrames(out)
            XCTAssertEqual(a.count, b.count, role)
            XCTAssertEqual(zip(a, b).map { abs($0.duration - $1.duration) }.max() ?? 1, 0, accuracy: 0.001, role)
            let problems = try await CompressionPipeline.missingTrackMetadata(source: src, output: out)
            XCTAssertEqual(problems, [], role)
        }
    }

    /// Real test: an original without colour tags gets the ones players already assign to it,
    /// and the verification accepts it; range and bit depth are still compared.
    func testUntaggedColorIsAccepted() async throws {
        let src = try sample("untagged-color")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("untagged.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let si = try await VideoTranscoder.probe(url: src), oi = try await VideoTranscoder.probe(url: out)
        XCTAssertNil(si.colorPrimaries)
        XCTAssertFalse(CompressionPipeline.colorDiffers(si, oi))
    }

    /// Real test: non-square pixels. The copy must have the same encoded pixels (640, not the 639 of
    /// `naturalSize` rounded to 638) and the same pixel aspect ratio, so the frames can be compared.
    func testNonSquarePixelsKeepTheirGeometry() async throws {
        let src = try sample("non-square-pixels")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("par.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let si = try await VideoTranscoder.probe(url: src), oi = try await VideoTranscoder.probe(url: out)
        XCTAssertEqual(si.width, 640)
        XCTAssertEqual(si.pixelAspect, [639, 640])
        XCTAssertFalse(CompressionPipeline.geometryDiffers(si, oi))
        let natural = { (u: URL) in try await AVURLAsset(url: u).loadTracks(withMediaType: .video)[0].load(.naturalSize) }
        let ns = try await natural(src), no = try await natural(out)
        XCTAssertEqual(ns, no)
        let m = try await FrameComparator.measure(reference: src, distorted: out, stride: 10)
        XCTAssertGreaterThan(m.meanPSNR, 35)
    }

    /// The copy shows the same area as the original: the clean aperture passes to the copy; one wider
    /// than the picture (it used to make AVAssetWriterInput throw an exception and crash the app) counts as absent.
    func testCleanApertureIsKept() async throws {
        for role in ["clean-aperture", "clean-aperture-too-wide"] {
            let src = try sample(role)
            let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
            let out = dir.appendingPathComponent("clap.mov")
            try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
            let si = try await VideoTranscoder.probe(url: src), oi = try await VideoTranscoder.probe(url: out)
            XCTAssertNotNil(si.cleanAperture, role)
            XCTAssertFalse(CompressionPipeline.geometryDiffers(si, oi), role)
            let natural = { (u: URL) in try await AVURLAsset(url: u).loadTracks(withMediaType: .video)[0].load(.naturalSize) }
            let ns = try await natural(src), no = try await natural(out)
            XCTAssertEqual(ns, no, role)
        }
    }

    /// Real test: the software that created the file (Instagram, in ISO format) passes to the copy as ©swr,
    /// with the same text and the same language, and the verification checks it.
    func testISOSoftwareIsKept() async throws {
        let src = try sample("iso-software")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("swre.mov")
        let hasUnportable = try await CompressionPipeline.hasNonStandardMetadata(src)
        XCTAssertFalse(hasUnportable)
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let missing = try await CompressionPipeline.missingFileMetadata(source: src, output: out)
        XCTAssertEqual(missing, [])
        let sw = try await AVURLAsset(url: out).load(.metadata).first { $0.identifier == .quickTimeUserDataSoftware }
        let text = try await sw?.load(.stringValue)
        XCTAssertEqual(text, "com.burbn.instagram")
        XCTAssertEqual(sw?.extendedLanguageTag, "und")
    }

    /// Real test: the original's faces track has an edit list that skips the first 20/600 s of the media;
    /// the copy writes it without the skip but the presentation is identical, and the verification must accept it.
    func testTimedMetadataWithEditOffsetIsComparedAsShown() async throws {
        let src = try sample("metadata-edit-offset")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("offset.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40))
        let problems = try await CompressionPipeline.missingTrackMetadata(source: src, output: out)
        XCTAssertEqual(problems, [])
    }

    /// The verification notices if the copy loses its timed metadata tracks.
    func testVerificationDetectsMissingTimedMetadata() async throws {
        let src = try sample("sdr-1080p30-hevc")
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("nometa.mov")
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600))
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40), timeRange: range, includeAudio: false)
        let problems = try await CompressionPipeline.missingTrackMetadata(source: src, output: out)
        XCTAssertTrue(problems.contains { $0.hasPrefix("tracce di metadati") }, "\(problems)")
    }

    /// 10-bit HLG HDR: Main10 + constant quality + HDRMetadataInsertionMode accepted, HLG preserved.
    func testConstantQualityHDRKeepsHLG() async throws {
        let src = try sample("hdr-4k60-hlg")
        let info = try await VideoTranscoder.probe(url: src)
        XCTAssertTrue(info.isHDR)
        let range = CMTimeRange(start: CMTime(seconds: 5, preferredTimescale: 600), duration: CMTime(seconds: 2, preferredTimescale: 600))
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("hdr.mov")
        try await VideoTranscoder.transcode(source: src, destination: out, rate: .quality(0.40), timeRange: range, includeAudio: false)
        let o = try await VideoTranscoder.probe(url: out)
        XCTAssertTrue(o.isHDR, "HLG preserved")
        XCTAssertTrue(o.tenBit)
        XCTAssertEqual(o.rotationDegrees, info.rotationDegrees)
        let m = try await FrameComparator.measure(reference: src, distorted: out, timeRange: range, distortedIsSample: true)
        print("HDR q=0.40: \(m.frames) frames, PSNR \(m.meanPSNR) (p5 \(m.lowPSNR)), \(o.fileSize) bytes")
        XCTAssertGreaterThan(m.meanPSNR, 30)
    }

    /// Full search on a real video.
    func testQualityProbeOnRealVideo() async throws {
        let src = try sample("sdr-1080p30-hevc")
        let info = try await VideoTranscoder.probe(url: src)
        let dir = tmp; defer { try? FileManager.default.removeItem(at: dir) }
        let r = try await QualityProbe.search(source: src, info: info, preset: .balanced, workDirectory: dir)
        for t in r.trials {
            print(String(format: "  trial q=%.2f → PSNR %.2f (p5 %.2f), %.2f Mbit/s", t.quality, t.measurement.meanPSNR, t.measurement.lowPSNR, t.bytesPerSecond * 8 / 1e6))
        }
        print(String(format: "chosen q=%.2f, estimate %.1f MB of %.1f MB", r.quality, Double(r.estimatedBytes) / 1e6, Double(info.fileSize) / 1e6))
        XCTAssertLessThanOrEqual(r.trials.count, 4)
    }
}
