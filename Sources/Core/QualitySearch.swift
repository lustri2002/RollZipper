import AVFoundation
import Foundation

/// Quality targets per preset (SPEC §7.2). The PSNR thresholds are calibrated offline against VMAF
/// (tools/calibrate_vt.py, docs/codec-research.md): the app cannot compute VMAF with Apple's frameworks alone.
public struct QualityTarget: Codable, Equatable {
    public var minMeanPSNR: Double      // dB, mean over the MSE of the sampled frames
    public var minLowPSNR: Double       // dB, 5th percentile (difficult scenes)

    public static func forPreset(_ preset: QualityPreset, hdr: Bool) -> QualityTarget {
        // Calibration of 6 December 2026 (tools/calibrate_vt.py, docs/codec-research.md §Calibration):
        // VMAF ≈ 93 ↔ mean PSNR-Y ≈ 38 dB on SDR. On 4K HDR the PSNR at native resolution
        // (the one the app measures) is ~1.5 dB below the 1080p one used for VMAF → 36.5 dB.
        // The 5th percentile allows ~2.5 dB less than the mean (difficult scenes).
        let base = hdr ? QualityTarget(minMeanPSNR: 36.5, minLowPSNR: 34.0)
                       : QualityTarget(minMeanPSNR: 38.0, minLowPSNR: 35.5)
        switch preset {
        case .maximum: return QualityTarget(minMeanPSNR: base.minMeanPSNR + 1.5, minLowPSNR: base.minLowPSNR + 1.5)
        case .balanced: return base
        case .maxSavings: return QualityTarget(minMeanPSNR: base.minMeanPSNR - 1.5, minLowPSNR: base.minLowPSNR - 1.5)
        }
    }

    public func isMet(by m: QualityMeasurement) -> Bool {
        m.meanPSNR >= minMeanPSNR && m.lowPSNR >= minLowPSNR
    }
}

/// Initial `Quality` value per source class (SPEC §7.2, from the benchmark).
public enum QualityStart {
    /// Quality floor per preset. PSNR alone is not enough: on calibration clip A
    /// (1080p60, little detail) 38 dB corresponds to VMAF ≈ 84, and VMAF 93 is reached only at ~42 dB
    /// (q ≈ 0.62). With q ≥ 0.58 every SDR calibration clip is at VMAF ≥ ~91; HDR at 0.40 gives 92.7.
    /// So the search never goes below the floor and uses PSNR only to go up.
    public static func floor(preset: QualityPreset, hdr: Bool) -> Double {
        switch (preset, hdr) {
        case (.maximum, false): return 0.64
        case (.balanced, false): return 0.58
        case (.maxSavings, false): return 0.52
        case (.maximum, true): return 0.45
        case (.balanced, true): return 0.40
        case (.maxSavings, true): return 0.35
        }
    }

    public static func initial(shortSide: Int, hdr: Bool) -> Double {
        if hdr { return 0.40 }
        return shortSide < 1000 ? 0.60 : 0.58
    }
}

/// Outcome of a trial with a given quality value.
public struct QualityTrial: Codable, Equatable {
    public var quality: Double
    public var measurement: QualityMeasurement
    public var bytesPerSecond: Double
}

public struct QualitySearchResult: Codable, Equatable {
    public var quality: Double
    public var measurement: QualityMeasurement
    public var estimatedBytes: Int64
    public var trials: [QualityTrial]
}

/// Search for the lowest quality value (smallest file) that meets the target.
/// Pure logic: encoding/measuring is injected (`evaluate`) so it can be tested.
public struct QualitySearch {
    public var target: QualityTarget
    public var start: Double
    public var lowerBound = 0.20
    public var upperBound = 0.90
    public var initialStep = 0.08
    public var maxTrials = 4
    public var tolerance = 0.02

    public init(target: QualityTarget, start: Double) {
        self.target = target; self.start = start
    }

    /// - Parameter evaluate: encodes the samples at the given quality and measures (PSNR, bytes/s).
    /// - Returns: the best trial that meets the target; if none does, the one with the highest quality tried.
    public func run(durationSeconds: Double,
                    evaluate: (Double) async throws -> (QualityMeasurement, Double)) async throws -> QualitySearchResult {
        var trials: [QualityTrial] = []
        func trial(_ q: Double) async throws -> QualityTrial {
            let q = (q * 100).rounded() / 100
            if let t = trials.first(where: { abs($0.quality - q) < 0.001 }) { return t }
            let (m, bps) = try await evaluate(q)
            let t = QualityTrial(quality: q, measurement: m, bytesPerSecond: bps)
            trials.append(t)
            return t
        }

        var lo = lowerBound, hi = upperBound   // invariant: hi satisfies (presumed), lo does not (presumed)
        var q = min(max(start, lowerBound), upperBound)
        var step = initialStep
        var best: QualityTrial?

        // 1) stepwise bracketing from the initial value
        let first = try await trial(q)
        if target.isMet(by: first.measurement) {
            best = first; hi = q
            while trials.count < maxTrials, q > lowerBound + 0.001 {
                q = max(lowerBound, q - step)      // the last step stops at the floor
                let t = try await trial(q)
                if target.isMet(by: t.measurement) { best = t; hi = q } else { lo = q; break }
                step *= 1.5
            }
        } else {
            lo = q
            while trials.count < maxTrials, q < upperBound - 0.001 {
                q = min(upperBound, q + step)      // the last step stops at the ceiling
                let t = try await trial(q)
                if target.isMet(by: t.measurement) { best = t; hi = q; break } else { lo = q }
                step *= 1.5
            }
        }
        // 2) bisection between lo (does not satisfy) and hi (satisfies)
        while trials.count < maxTrials, best != nil, hi - lo > tolerance {
            let mid = (lo + hi) / 2
            let t = try await trial(mid)
            if target.isMet(by: t.measurement) { best = t; hi = t.quality } else { lo = t.quality }
        }

        let chosen = best ?? trials.max(by: { $0.quality < $1.quality })!
        return QualitySearchResult(
            quality: chosen.quality,
            measurement: chosen.measurement,
            estimatedBytes: Int64(chosen.bytesPerSecond * durationSeconds),
            trials: trials)
    }
}

/// Sampling ranges for the search: 3 ranges of `length` s at 15 %, 50 %, 85 % of the duration
/// (a short video is sampled whole, as a single range).
public enum SampleRanges {
    public static func make(duration: Double, length: Double = 4, timescale: CMTimeScale = 600) -> [CMTimeRange] {
        if duration <= length * 3 + 1 {
            return [CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: timescale))]
        }
        return [0.15, 0.50, 0.85].map { f in
            let s = max(0, min(duration - length, duration * f - length / 2))
            return CMTimeRange(start: CMTime(seconds: s, preferredTimescale: timescale),
                               duration: CMTime(seconds: length, preferredTimescale: timescale))
        }
    }

    /// `make`, with each range aligned to the displayed frames of `source` (see `aligned`).
    public static func frameAligned(source: URL, duration: Double, length: Double = 4) async throws -> [CMTimeRange] {
        let frames = try await CompressionPipeline.displayedFrameStarts(source)
        return aligned(make(duration: duration, length: length), toFrameStarts: frames.starts, end: frames.end)
    }

    /// Moves each range's start and end onto the start of a displayed frame (`starts`, sorted), within 1 ms.
    /// A boundary inside a frame leaves a sliver of it (even 1 µs, from rounding to `timescale`) that the
    /// encoded sample doesn't reproduce as a frame of its own, and a range starting in the gap before the
    /// first frame gets an extra frame in the sample: either way the frames no longer pair up by index.
    /// An end past the last frame becomes `end` (the end of the video). Without frames, ranges stay as they are.
    public static func aligned(_ ranges: [CMTimeRange], toFrameStarts starts: [CMTime], end: CMTime) -> [CMTimeRange] {
        guard !starts.isEmpty else { return ranges }
        let tolerance = CMTime(value: 1, timescale: 1000)
        func firstStart(atOrAfter t: CMTime) -> CMTime? {
            let limit = CMTimeSubtract(t, tolerance)
            var lo = 0, hi = starts.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if CMTimeCompare(starts[mid], limit) < 0 { lo = mid + 1 } else { hi = mid }
            }
            return lo < starts.count ? starts[lo] : nil
        }
        return ranges.map { r in
            guard let s = firstStart(atOrAfter: r.start) else { return r }
            let e = firstStart(atOrAfter: r.end) ?? end
            guard CMTimeCompare(e, s) > 0 else { return r }
            return CMTimeRange(start: s, end: e)
        }
    }
}

/// Runs the real search: encodes the samples with VideoToolbox and measures PSNR by index.
public enum QualityProbe {
    public static func search(
        source: URL,
        info: SourceVideoInfo,
        preset: QualityPreset,
        workDirectory: URL
    ) async throws -> QualitySearchResult {
        let nominal = SampleRanges.make(duration: info.durationSeconds)
        let frames = try await CompressionPipeline.displayedFrameStarts(source)
        let ranges = SampleRanges.aligned(nominal, toFrameStarts: frames.starts, end: frames.end)
        let floor = QualityStart.floor(preset: preset, hdr: info.isHDR)
        var search = QualitySearch(
            target: .forPreset(preset, hdr: info.isHDR),
            start: floor)   // start from the floor: never below it, above it only if needed
        search.lowerBound = floor
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        return try await search.run(durationSeconds: info.durationSeconds) { q in
            var psnrs: [QualityMeasurement] = []
            var bytes: Int64 = 0, seconds = 0.0
            for (i, r) in ranges.enumerated() {
                let out = workDirectory.appendingPathComponent("sample-\(Int(q * 100))-\(i).mov")
                defer { try? FileManager.default.removeItem(at: out) }
                try await VideoTranscoder.transcode(source: source, destination: out, rate: .quality(q),
                                                    timeRange: r, includeAudio: false)
                bytes += (try FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int64) ?? 0
                // bytes per second over the nominal range, as before the alignment: an aligned range can be
                // shorter than the movie it stands for (e.g. a video track that ends before the audio)
                seconds += nominal[i].duration.seconds
                psnrs.append(try await FrameComparator.measure(reference: source, distorted: out, timeRange: r, distortedIsSample: true))
            }
            // combine the ranges: mean weighted by frame count (in MSE), worst of the percentiles
            let frames = psnrs.reduce(0) { $0 + $1.frames }
            let mse = psnrs.reduce(0.0) { $0 + pow(10, -$1.meanPSNR / 10) * Double($1.frames) } / Double(max(1, frames))
            let m = QualityMeasurement(
                frames: frames,
                meanPSNR: mse > 0 ? -10 * log10(mse) : QualityMeasurement.identicalPSNR,
                lowPSNR: psnrs.map(\.lowPSNR).min() ?? 0,
                minPSNR: psnrs.map(\.minPSNR).min() ?? 0)
            return (m, seconds > 0 ? Double(bytes) / seconds : 0)
        }
    }
}
