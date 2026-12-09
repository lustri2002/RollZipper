import Foundation
import Photos

/// Why a video is not compressed (SPEC §6.2).
public enum SkipReason: String, Codable, CaseIterable {
    case edited               // modificato in Foto
    case slowMotion
    case timeLapse
    case cinematic
    case shared               // shared library/albums
    case alreadyProcessed     // produced by this app
    case alreadyEfficient     // bitrate already close to the target
    case unknownSize
    case nonStandardMetadata  // rewritten by ffmpeg or similar: metadata the copy would lose
    case notWorthIt           // already tried: the copy did not get small enough (from the registry)

    /// Italian name of the reason: it goes into the notes saved in the registry ("escluso: …"), which stay in Italian.
    public var label: String {
        switch self {
        case .edited: return "Modificato in Foto"
        case .slowMotion: return "Slow motion"
        case .timeLapse: return "Time-lapse"
        case .cinematic: return "Modalità Cinema"
        case .shared: return "Condiviso"
        case .alreadyProcessed: return "Già compresso"
        case .alreadyEfficient: return "Già leggero"
        case .unknownSize: return "Dimensione sconosciuta"
        case .nonStandardMetadata: return "Metadati non standard"
        case .notWorthIt: return "Risparmio insufficiente"
        }
    }

    /// Name of the reason in the app's language.
    public var displayLabel: String {
        switch self {
        case .edited: return String(localized: "Edited in Photos")
        case .slowMotion: return String(localized: "Slow motion")
        case .timeLapse: return String(localized: "Time-lapse")
        case .cinematic: return String(localized: "Cinematic mode")
        case .shared: return String(localized: "Shared")
        case .alreadyProcessed: return String(localized: "Already compressed")
        case .alreadyEfficient: return String(localized: "Already efficient")
        case .unknownSize: return String(localized: "Unknown size")
        case .nonStandardMetadata: return String(localized: "Non-standard metadata")
        case .notWorthIt: return String(localized: "Not enough savings")
        }
    }
}

/// A library video with the data needed to decide and estimate (SPEC FR-1…FR-3).
public struct VideoCandidate: Codable, Identifiable, Equatable {
    public var id: String { localIdentifier }
    public var localIdentifier: String
    public var filename: String
    public var creationDate: Date?
    public var durationSeconds: Double
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var fileSize: Int64
    public var isFavorite: Bool
    public var hasLocation: Bool
    public var skipReason: SkipReason?
    public var estimatedOutputSize: Int64

    public var bitrate: Double { durationSeconds > 0 ? Double(fileSize) * 8 / durationSeconds : 0 }
    public var estimatedSavings: Int64 { skipReason == nil ? max(0, fileSize - estimatedOutputSize) : 0 }
    public var isEligible: Bool { skipReason == nil }
}

/// Analysis summary.
public struct LibrarySummary: Codable, Equatable {
    public var videoCount: Int
    public var videoBytes: Int64
    public var eligibleCount: Int
    public var eligibleBytes: Int64
    public var estimatedSavings: Int64
    public var skipped: [SkipReason: Int]
    public var totalHours: Double

    public init(_ c: [VideoCandidate]) {
        videoCount = c.count
        videoBytes = c.reduce(0) { $0 + $1.fileSize }
        let e = c.filter(\.isEligible)
        eligibleCount = e.count
        eligibleBytes = e.reduce(0) { $0 + $1.fileSize }
        estimatedSavings = e.reduce(0) { $0 + $1.estimatedSavings }
        skipped = Dictionary(grouping: c.compactMap(\.skipReason), by: { $0 }).mapValues(\.count)
        totalHours = c.reduce(0) { $0 + $1.durationSeconds } / 3600
    }
}

/// Bitrate estimate after compression, per class (from the benchmark, VMAF ≈ 93, SPEC §7.2).
public enum SavingsEstimator {
    public static func expectedBitrate(width: Int, height: Int, fps60: Bool, hdr: Bool) -> Double {
        let short = min(width, height)
        let mbps: Double
        switch short {
        case 2000...: mbps = hdr ? 22 : 16
        case 1000..<2000: mbps = 5.0
        case 700..<1000: mbps = 2.8
        default: mbps = 1.4
        }
        return mbps * (fps60 ? 1.35 : 1.0) * 1_000_000
    }

    /// Estimated output bytes; never more than the original.
    public static func estimate(fileSize: Int64, duration: Double, width: Int, height: Int, fps60: Bool, hdr: Bool) -> Int64 {
        guard duration > 0 else { return fileSize }
        let out = Int64(expectedBitrate(width: width, height: height, fps60: fps60, hdr: hdr) * duration / 8)
        return min(fileSize, out)
    }

    /// Worth it only if at least 15 % is saved (FR-10). Applies to the final file.
    public static func isWorthIt(fileSize: Int64, estimated: Int64) -> Bool {
        Double(estimated) <= Double(fileSize) * 0.85
    }

    /// Selection during analysis (§6.2): a video is excluded if its bitrate is within 1.25× the target,
    /// i.e. if the estimate exceeds 80 % of the original.
    public static func isWorthSelecting(fileSize: Int64, estimated: Int64) -> Bool {
        Double(estimated) * 1.25 < Double(fileSize)
    }
}

public enum LibraryScanner {

    /// Scans every video in the library without downloading anything.
    /// - Parameter processedIdentifiers: assets created by this app (from the registry), to exclude.
    public static func scan(processedIdentifiers: Set<String> = [],
                            progress: ((Int, Int) -> Void)? = nil) -> [VideoCandidate] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        opts.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        opts.includeHiddenAssets = true
        let assets = PHAsset.fetchAssets(with: .video, options: opts)
        var out: [VideoCandidate] = []
        out.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, i, _ in
            out.append(candidate(for: asset, processed: processedIdentifiers))
            if i % 200 == 0 { progress?(i, assets.count) }
        }
        progress?(assets.count, assets.count)
        return out
    }

    public static func candidate(for asset: PHAsset, processed: Set<String>) -> VideoCandidate {
        let resources = PHAssetResource.assetResources(for: asset)
        let original = resources.first { $0.type == .video }
        let size = original?.fileSizeIfKnown ?? 0
        // HDR: PhotoKit does not expose it directly; 4K is enough for the estimate
        let fps60 = false
        let est = SavingsEstimator.estimate(fileSize: size, duration: asset.duration, width: asset.pixelWidth,
                                            height: asset.pixelHeight, fps60: fps60, hdr: false)

        var reason: SkipReason?
        if processed.contains(asset.localIdentifier) { reason = .alreadyProcessed }
        else if let r = hardSkipReason(for: asset, resources: resources) { reason = r }
        else if size == 0 { reason = .unknownSize }
        else if !SavingsEstimator.isWorthSelecting(fileSize: size, estimated: est) { reason = .alreadyEfficient }

        return VideoCandidate(
            localIdentifier: asset.localIdentifier,
            filename: original?.originalFilename ?? "?",
            creationDate: asset.creationDate,
            durationSeconds: asset.duration,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            fileSize: size,
            isFavorite: asset.isFavorite,
            hasLocation: asset.location != nil,
            skipReason: reason,
            estimatedOutputSize: reason == nil ? est : size)
    }

    /// Exclusion reasons that come from the registry, not from the library analysis.
    public static let rememberedReasons: Set<SkipReason> = [.notWorthIt, .nonStandardMetadata]

    /// Videos already tried and rejected (`skips`, from the registry, for the chosen preset): they leave the
    /// to-compress list with their reason. Recomputed at every preset change, without re-analyzing: a video
    /// excluded by the registry that is no longer in `skips` goes back to be compressed. Other exclusion reasons stay.
    public static func applyRememberedSkips(_ candidates: [VideoCandidate], skips: [String: SkipReason]) -> [VideoCandidate] {
        candidates.map { c in
            guard c.skipReason.map(rememberedReasons.contains) ?? true else { return c }
            var c = c
            c.skipReason = skips[c.localIdentifier]
            return c
        }
    }

    /// Exclusions that depend on the asset's current state: the pipeline re-checks them right before
    /// processing it and before deleting the original (the user may edit it after the analysis).
    public static func hardSkipReason(for asset: PHAsset, resources: [PHAssetResource]? = nil) -> SkipReason? {
        let res = resources ?? PHAssetResource.assetResources(for: asset)
        let st = asset.mediaSubtypes
        if asset.sourceType == .typeCloudShared { return .shared }
        if res.contains(where: { $0.type == .fullSizeVideo || $0.type == .adjustmentData }) { return .edited }
        if st.contains(.videoHighFrameRate) { return .slowMotion }
        if st.contains(.videoTimelapse) { return .timeLapse }
        if st.contains(.videoCinematic) { return .cinematic }
        return nil
    }

    /// Choice of videos for the test run (SPEC §5.4): the longest, one 4K, one 30 fps, one with GPS, one at random.
    public static func pickTestSet(_ candidates: [VideoCandidate], count: Int = 5) -> [VideoCandidate] {
        let e = candidates.filter(\.isEligible)
        var picked: [VideoCandidate] = []
        func add(_ c: VideoCandidate?) {
            if let c, !picked.contains(c), picked.count < count { picked.append(c) }
        }
        // limits the duration for a quick test run
        let short = e.filter { $0.durationSeconds <= 120 }
        add(short.max { $0.fileSize < $1.fileSize })
        add(short.first { min($0.pixelWidth, $0.pixelHeight) >= 2000 })
        add(short.filter(\.hasLocation).max { $0.estimatedSavings < $1.estimatedSavings })
        add(short.first { min($0.pixelWidth, $0.pixelHeight) < 1000 })
        for c in short.sorted(by: { $0.estimatedSavings > $1.estimatedSavings }) { add(c) }
        return picked
    }

    /// Wide test (development only): `count` short videos as different from each other as possible. Videos are
    /// split into groups by resolution, year (different devices and apps), place and duration, and one per
    /// group is taken in turn; within a group the order is fixed but shuffled, so two launches
    /// pick the same videos and the batch does not draw only the most recent or the largest.
    public static func pickVariedSet(_ candidates: [VideoCandidate], count: Int, maxDuration: Double = 90) -> [VideoCandidate] {
        let e = candidates.filter { $0.isEligible && $0.durationSeconds > 0 && $0.durationSeconds <= maxDuration }
        func resolution(_ c: VideoCandidate) -> Int {
            switch min(c.pixelWidth, c.pixelHeight) { case 2000...: 3; case 1000..<2000: 2; case 700..<1000: 1; default: 0 }
        }
        func year(_ c: VideoCandidate) -> Int {
            c.creationDate.map { Calendar(identifier: .gregorian).component(.year, from: $0) } ?? 0
        }
        func key(_ c: VideoCandidate) -> String {
            "\(resolution(c))-\(year(c))-\(c.hasLocation)-\(c.durationSeconds <= 15)"
        }
        // FNV-1a: stable across launches (Swift's hashValue changes at every run)
        func mix(_ s: String) -> UInt64 {
            s.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        }
        var groups = Dictionary(grouping: e, by: key).mapValues { $0.sorted { mix($0.localIdentifier) < mix($1.localIdentifier) } }
        let order = groups.keys.sorted { mix($0) < mix($1) }
        var picked: [VideoCandidate] = []
        while picked.count < count, groups.values.contains(where: { !$0.isEmpty }) {
            for k in order where picked.count < count {
                if let c = groups[k]?.first { picked.append(c); groups[k]?.removeFirst() }
            }
        }
        return picked
    }
}
