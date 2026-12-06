import AVFoundation
import Foundation

/// Obiettivi di qualità per preset (SPEC §7.2). Le soglie PSNR sono tarate offline sul VMAF
/// (tools/calibrate_vt.py, docs/ricerca-codec.md): l'app non può calcolare il VMAF con i soli framework Apple.
public struct QualityTarget: Codable, Equatable {
    public var minMeanPSNR: Double      // dB, media sul MSE dei fotogrammi campionati
    public var minLowPSNR: Double       // dB, 5° percentile (scene difficili)

    public static func forPreset(_ preset: QualityPreset, hdr: Bool) -> QualityTarget {
        // Taratura del 6/12/2026 (tools/calibrate_vt.py, docs/ricerca-codec.md §Taratura):
        // VMAF ≈ 93 ↔ PSNR-Y medio ≈ 38 dB su SDR. Su HDR 4K il PSNR alla risoluzione nativa
        // (quello misurato dall'app) è ~1,5 dB sotto quello a 1080p usato per il VMAF → 36,5 dB.
        // Il 5° percentile tollera ~2,5 dB in meno della media (scene difficili).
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

/// Valore iniziale di `Quality` per classe di sorgente (SPEC §7.2, dal benchmark).
public enum QualityStart {
    /// Pavimento di qualità per preset. Il PSNR da solo non basta: sul clip A della taratura
    /// (1080p60, poco dettaglio) 38 dB corrispondono a VMAF ≈ 84, e il VMAF 93 arriva solo a ~42 dB
    /// (q ≈ 0,62). Con q ≥ 0,58 tutti i clip SDR di taratura stanno a VMAF ≥ ~91; l'HDR a 0,40 dà 92,7.
    /// La ricerca quindi non scende mai sotto il pavimento e usa il PSNR solo per salire.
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

/// Esito di una prova con un certo valore di qualità.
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

/// Ricerca del valore di qualità più basso (file più piccolo) che rispetta l'obiettivo.
/// Logica pura: la codifica/misura è iniettata (`evaluate`) per poterla testare.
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

    /// - Parameter evaluate: codifica i campioni con la qualità data e misura (PSNR, byte/s).
    /// - Returns: la prova migliore che rispetta l'obiettivo; se nessuna lo rispetta, quella con qualità massima provata.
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

        var lo = lowerBound, hi = upperBound   // invariante: hi soddisfa (presunto), lo no (presunto)
        var q = min(max(start, lowerBound), upperBound)
        var step = initialStep
        var best: QualityTrial?

        // 1) bracketing a passi dal valore iniziale
        let first = try await trial(q)
        if target.isMet(by: first.measurement) {
            best = first; hi = q
            while trials.count < maxTrials, q > lowerBound + 0.001 {
                q = max(lowerBound, q - step)      // l'ultimo passo si ferma al pavimento
                let t = try await trial(q)
                if target.isMet(by: t.measurement) { best = t; hi = q } else { lo = q; break }
                step *= 1.5
            }
        } else {
            lo = q
            while trials.count < maxTrials, q < upperBound - 0.001 {
                q = min(upperBound, q + step)      // l'ultimo passo si ferma al tetto
                let t = try await trial(q)
                if target.isMet(by: t.measurement) { best = t; hi = q; break } else { lo = q }
                step *= 1.5
            }
        }
        // 2) bisezione tra lo (non soddisfa) e hi (soddisfa)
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

/// Tratti di campionamento per la ricerca: 3 tratti da `length` s a 15 %, 50 %, 85 % della durata.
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
}

/// Esegue la ricerca reale: codifica i campioni con VideoToolbox e misura il PSNR per indice.
public enum QualityProbe {
    public static func search(
        source: URL,
        info: SourceVideoInfo,
        preset: QualityPreset,
        workDirectory: URL
    ) async throws -> QualitySearchResult {
        let ranges = SampleRanges.make(duration: info.durationSeconds)
        let floor = QualityStart.floor(preset: preset, hdr: info.isHDR)
        var search = QualitySearch(
            target: .forPreset(preset, hdr: info.isHDR),
            start: floor)   // si parte dal pavimento: sotto non si scende, sopra si sale solo se serve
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
                seconds += r.duration.seconds
                psnrs.append(try await FrameComparator.measure(reference: source, distorted: out, timeRange: r, distortedIsSample: true))
            }
            // combina i tratti: media pesata sul numero di fotogrammi (in MSE), peggiore tra i percentili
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
