import Foundation
import Photos

/// Perché un video non viene compresso (SPEC §6.2).
public enum SkipReason: String, Codable, CaseIterable {
    case edited               // modificato in Foto
    case slowMotion
    case timeLapse
    case cinematic
    case shared               // libreria/album condivisi
    case alreadyProcessed     // prodotto da questa app
    case alreadyEfficient     // bitrate già vicino all'obiettivo
    case unknownSize
    case nonStandardMetadata  // riscritto da ffmpeg o simili: metadati che la copia perderebbe
    case notWorthIt           // già provato: la copia non veniva abbastanza più piccola (dal registro)

    /// Nome del motivo in italiano: entra nelle note salvate nel registro ("escluso: …"), che restano in italiano.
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

    /// Nome del motivo nella lingua dell'app.
    public var displayLabel: String {
        switch self {
        case .edited: return String(localized: "Modificato in Foto")
        case .slowMotion: return String(localized: "Slow motion")
        case .timeLapse: return String(localized: "Time-lapse")
        case .cinematic: return String(localized: "Modalità Cinema")
        case .shared: return String(localized: "Condiviso")
        case .alreadyProcessed: return String(localized: "Già compresso")
        case .alreadyEfficient: return String(localized: "Già leggero")
        case .unknownSize: return String(localized: "Dimensione sconosciuta")
        case .nonStandardMetadata: return String(localized: "Metadati non standard")
        case .notWorthIt: return String(localized: "Risparmio insufficiente")
        }
    }
}

/// Un video della libreria con i dati per decidere e stimare (SPEC RF-1…RF-3).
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

/// Riepilogo dell'analisi.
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

/// Stima del bitrate dopo la compressione, per classe (dal benchmark, VMAF ≈ 93, SPEC §7.2).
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

    /// Byte stimati in uscita; mai più dell'originale.
    public static func estimate(fileSize: Int64, duration: Double, width: Int, height: Int, fps60: Bool, hdr: Bool) -> Int64 {
        guard duration > 0 else { return fileSize }
        let out = Int64(expectedBitrate(width: width, height: height, fps60: fps60, hdr: hdr) * duration / 8)
        return min(fileSize, out)
    }

    /// Conviene solo se si risparmia almeno il 15 % (RF-10). Vale per il file finale.
    public static func isWorthIt(fileSize: Int64, estimated: Int64) -> Bool {
        Double(estimated) <= Double(fileSize) * 0.85
    }

    /// Selezione in analisi (§6.2): si esclude un video il cui bitrate è entro 1,25× quello obiettivo,
    /// cioè se la stima supera l'80 % dell'originale.
    public static func isWorthSelecting(fileSize: Int64, estimated: Int64) -> Bool {
        Double(estimated) * 1.25 < Double(fileSize)
    }
}

public enum LibraryScanner {

    /// Scansiona tutti i video della libreria senza scaricare nulla.
    /// - Parameter processedIdentifiers: asset creati da questa app (dal registro), da escludere.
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
        // HDR: PhotoKit non lo espone direttamente; per la stima basta il 4K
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

    /// Motivi di esclusione che vengono dal registro, non dall'analisi della libreria.
    public static let rememberedReasons: Set<SkipReason> = [.notWorthIt, .nonStandardMetadata]

    /// Video già provati e scartati (`skips`, dal registro, per il preset scelto): escono da quelli da comprimere
    /// con il loro motivo. Si ricalcola a ogni cambio di preset, senza rifare l'analisi: un video escluso dal
    /// registro che non è più in `skips` torna da comprimere. Gli altri motivi di esclusione restano.
    public static func applyRememberedSkips(_ candidates: [VideoCandidate], skips: [String: SkipReason]) -> [VideoCandidate] {
        candidates.map { c in
            guard c.skipReason.map(rememberedReasons.contains) ?? true else { return c }
            var c = c
            c.skipReason = skips[c.localIdentifier]
            return c
        }
    }

    /// Esclusioni che dipendono dallo stato attuale dell'asset: la pipeline le ricontrolla subito prima
    /// di elaborarlo e prima di eliminare l'originale (l'utente può modificarlo dopo l'analisi).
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

    /// Scelta dei video per la prova (SPEC §5.4): il più lungo, uno 4K, uno 30 fps, uno con GPS, uno a caso.
    public static func pickTestSet(_ candidates: [VideoCandidate], count: Int = 5) -> [VideoCandidate] {
        let e = candidates.filter(\.isEligible)
        var picked: [VideoCandidate] = []
        func add(_ c: VideoCandidate?) {
            if let c, !picked.contains(c), picked.count < count { picked.append(c) }
        }
        // limita la durata per avere una prova rapida
        let short = e.filter { $0.durationSeconds <= 120 }
        add(short.max { $0.fileSize < $1.fileSize })
        add(short.first { min($0.pixelWidth, $0.pixelHeight) >= 2000 })
        add(short.filter(\.hasLocation).max { $0.estimatedSavings < $1.estimatedSavings })
        add(short.first { min($0.pixelWidth, $0.pixelHeight) < 1000 })
        for c in short.sorted(by: { $0.estimatedSavings > $1.estimatedSavings }) { add(c) }
        return picked
    }

    /// Prova ampia (solo sviluppo): `count` video brevi il più possibile diversi tra loro. I video si
    /// dividono in gruppi per risoluzione, anno (dispositivi e app diversi), luogo e durata, e si
    /// prende a turno uno per gruppo; dentro un gruppo l'ordine è fisso ma mescolato, così due avvii
    /// scelgono gli stessi video e il lotto non pesca solo i più recenti o i più grandi.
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
        // FNV-1a: stabile tra un avvio e l'altro (hashValue di Swift cambia a ogni esecuzione)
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
