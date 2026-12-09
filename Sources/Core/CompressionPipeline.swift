import AVFoundation
import Foundation
import Photos

/// Impostazioni di un lavoro di compressione (SPEC §5.3).
public struct PipelineSettings: Codable, Equatable {
    public var preset: QualityPreset = .balanced
    public var deleteMode: DeleteMode = .automatic
    public var concurrency = 2
    public var testAlbumTitle: String?            // se presente: modalità prova con le copie in Foto
    /// Se presente: prova solo locale. Copia e originale finiscono in questa cartella, niente entra in Foto.
    public var localTestFolder: String?
    public var isTest: Bool { testAlbumTitle != nil || localTestFolder != nil }
    public var batch = ""                         // lotto da elaborare (JobStore)
    public var cleanupDone = false                // pulizia del lotto già eseguita
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decodeIfPresent(QualityPreset.self, forKey: .preset) ?? .balanced
        deleteMode = try c.decodeIfPresent(DeleteMode.self, forKey: .deleteMode) ?? .automatic
        concurrency = try c.decodeIfPresent(Int.self, forKey: .concurrency) ?? 2
        // un lotto salvato col vecchio nome dell'app riprende nell'album della prova rinominato
        testAlbumTitle = try c.decodeIfPresent(String.self, forKey: .testAlbumTitle).map { LegacyName.albumTitles[$0] ?? $0 }
        localTestFolder = try c.decodeIfPresent(String.self, forKey: .localTestFolder)
        batch = try c.decodeIfPresent(String.self, forKey: .batch) ?? ""
        cleanupDone = try c.decodeIfPresent(Bool.self, forKey: .cleanupDone) ?? false
    }
}

public enum DeleteMode: String, Codable, CaseIterable {
    case automatic      // eliminazione con un'unica conferma a fine lavoro (RF-15)
    case manualReview   // originali raccolti in un album (RF-14)
}

/// Eventi per la UI.
public enum PipelineEvent {
    case started(Job)
    case step(String, String)           // id, descrizione
    case progress(String, Double)       // id, 0…1 della fase corrente
    case finished(Job)
}

public enum PipelineError: Error, CustomStringConvertible {
    case assetMissing
    case excluded(SkipReason)
    case notWorthIt(Int64, Int64)
    case verification(String)
    /// Solo l'ultimo fotogramma dura diversamente: si ritenta una volta senza riordino dei fotogrammi.
    case lastFrameDuration(String)
    case noDiskSpace(Int64)

    public var description: String {
        switch self {
        case .noDiskSpace(let n):
            return String(format: "spazio su disco insufficiente: servono altri %.1f GB liberi", Double(n) / 1e9)
        case .assetMissing: return "il video non è più nella libreria"
        case .excluded(let r): return "escluso: \(r.label.lowercased())"
        case .notWorthIt(let a, let b): return "\(Self.notWorthItPrefix) (\(b * 100 / max(1, a)) % dell'originale)"
        case .verification(let s), .lastFrameDuration(let s): return "verifica fallita: \(s)"
        }
    }
    /// Inizio della nota di un video saltato per risparmio insufficiente: il registro lo riconosce da qui.
    static let notWorthItPrefix = "risparmio insufficiente"

    var isSkip: Bool {
        switch self { case .excluded, .notWorthIt: return true; default: return false }
    }
}

/// Elabora i lavori in coda: download → ricerca qualità → codifica → verifica → import → verifica metadati.
/// Non elimina nulla: l'eliminazione è un passo separato (`OriginalsCleaner`).
public actor CompressionPipeline {
    public let store: JobStore
    public let settings: PipelineSettings
    public let workRoot: URL
    private var cancelled = false
    private var testAlbum: PHAssetCollection?
    private let onEvent: @Sendable (PipelineEvent) -> Void
    private let budget: DiskBudget
    private let journal: ImportJournal

    public init(store: JobStore, settings: PipelineSettings, workRoot: URL? = nil,
                onEvent: @escaping @Sendable (PipelineEvent) -> Void) {
        self.store = store
        self.settings = settings
        // i download completi lasciati dalla versione col vecchio nome restano riutilizzabili alla ripresa
        self.workRoot = workRoot ?? LegacyName.supportDirectory(in: FileManager.default.temporaryDirectory, newName: "RollZipper")
        self.onEvent = onEvent
        self.budget = DiskBudget(volume: self.workRoot)
        self.journal = ImportJournal(storeURL: store.url)
    }

    public func cancel() { cancelled = true }

    /// Elabora i lavori in coda del lotto. Ritorna `true` se la coda è stata completata,
    /// `false` se il lavoro è stato messo in pausa (restano video in coda).
    @discardableResult
    public func run() async -> Bool {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Compressione video in corso")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        // album di prova risolto una sola volta: due worker non creano due album omonimi
        if let title = settings.testAlbumTitle {
            // senza album di prova non si parte: i worker non devono crearne uno a testa
            guard let album = try? await OriginalsCleaner.technicalAlbum(title: title) else {
                cancelled = true
                return false
            }
            testAlbum = album
        }
        let queue = await store.pending(batch: settings.batch).map(\.originalId)
        var it = queue.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<max(1, settings.concurrency) {
                guard let id = it.next() else { break }
                group.addTask { await self.process(id) }
            }
            while await group.next() != nil {
                if cancelled { continue }
                if let id = it.next() { group.addTask { await self.process(id) } }
            }
        }
        // concluso solo se ogni video del lotto è in uno stato finale
        let finished = await store.isBatchFinished(settings.batch)
        return !cancelled && finished
    }

    // MARK: - un video

    private func process(_ id: String) async {
        guard !cancelled else { return }
        // passaggio atomico pending → running: se un altro lavoro l'ha già preso, si salta
        guard (try? await store.claim(id)) == true else { return }
        let dir = workRoot.appendingPathComponent(settings.batch, isDirectory: true)
            .appendingPathComponent(id.replacingOccurrences(of: "/", with: "_"), isDirectory: true)
        var reservedBytes: Int64 = 0
        do {
            if let j = await store.job(id) { onEvent(.started(j)) }

            guard let asset = LibraryWriter.fetchAsset(localIdentifier: id) else { throw PipelineError.assetMissing }
            // l'utente può averlo modificato dopo l'analisi: le esclusioni si ricontrollano qui
            if let r = LibraryScanner.hardSkipReason(for: asset) { throw PipelineError.excluded(r) }
            let original = AssetSnapshot.of(asset)
            let filename = original.originalFilename ?? "video.MOV"

            // copia già creata in un tentativo precedente (crash, verifica fallita): si riusa solo se la sua
            // qualità registrata rispetta il preset attuale, poi si riverificano i metadati in Foto
            // copia di una versione precedente dell'app (meno completa): non si riusa, resta tra quelle archiviate
            if let prev = await store.job(id), let prevId = prev.newId, (prev.copyVersion ?? 1) < Job.currentCopyVersion {
                try await store.update(id) {
                    $0.archivedCopyIds = ($0.archivedCopyIds ?? []) + [prevId]
                    $0.newId = nil; $0.newBytes = nil; $0.quality = nil; $0.meanPSNR = nil; $0.lowPSNR = nil
                    $0.testCopy = nil; $0.copyVersion = nil
                }
            }
            // (non nella prova locale: lì non si tocca nulla in Foto, si ricomprime sempre)
            if settings.localTestFolder == nil, let prev = await store.job(id), let prevId = prev.newId,
               LibraryWriter.fetchAsset(localIdentifier: prevId) != nil {
                onEvent(.step(id, String(localized: "Verifica della copia già creata")))
                guard JobStore.meets(prev, settings.preset) else {
                    throw PipelineError.verification("esiste già una copia compressa (\(prevId)) con qualità non registrata o sotto l'obiettivo: controllala ed eliminala in Foto prima di riprovare")
                }
                try await verifyImported(newId: prevId, original: original, filename: filename)
                if let album = testAlbum {
                    guard let copy = LibraryWriter.fetchAsset(localIdentifier: prevId) else {
                        throw PipelineError.verification("la copia è sparita durante la verifica")
                    }
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCollectionChangeRequest(for: album)?.addAssets([copy] as NSArray)
                    }
                    guard LibraryWriter.userAlbums(containing: copy).contains(where: { $0.localIdentifier == album.localIdentifier }) else {
                        throw PipelineError.verification("copia non aggiunta all'album di prova")
                    }
                }
                try await store.update(id) { $0.state = .verified; if self.testAlbum != nil { $0.testCopy = true } }
                if let j = await store.job(id) { onEvent(.finished(j)) }
                return
            }

            // 1) spazio su disco per originale e copia, poi download con nuovi tentativi per gli errori di rete
            let need = DiskBudget.need(forOriginal: await store.job(id)?.originalBytes ?? 0)
            onEvent(.step(id, String(localized: "In attesa di spazio su disco")))
            try await budget.reserve(need, isCancelled: { await self.isCancelled })
            reservedBytes = need
            onEvent(.step(id, String(localized: "Download da iCloud")))
            let src = try await withRetry(attempts: 3) {
                try await OriginalDownloader.download(asset: asset, to: dir) { p in self.onEvent(.progress(id, p)) }
            }
            let info = try await VideoTranscoder.probe(url: src)
            try await store.update(id) { $0.traits = VideoTraits(info) }
            // file riscritto da ffmpeg o simili: data e luogo in chiavi che AVFoundation non sa copiare
            if try await Self.hasNonStandardMetadata(src) { throw PipelineError.excluded(.nonStandardMetadata) }

            // 2) ricerca della qualità sui campioni
            onEvent(.step(id, String(localized: "Ricerca della qualità")))
            let found = try await QualityProbe.search(source: src, info: info, preset: settings.preset,
                                                      workDirectory: dir.appendingPathComponent("samples"))
            // la stima dai campioni è indicativa: si scarta solo se nemmeno in teoria si risparmia;
            // la soglia vincolante (RF-10) si applica al file vero
            guard found.estimatedBytes * 100 <= info.fileSize * 115 else {
                throw PipelineError.notWorthIt(info.fileSize, found.estimatedBytes)
            }

            // 3) codifica completa + 4) verifica; se la verifica di qualità fallisce, una seconda
            //    codifica a qualità più alta (RF-9)
            let out = dir.appendingPathComponent("out").appendingPathComponent((filename as NSString).deletingPathExtension + ".MOV")
            var quality = found.quality
            var check: QualityMeasurement
            var outInfo: SourceVideoInfo
            var qualityRaised = false
            var reordering = true
            while true {
                onEvent(.step(id, String(localized: "Compressione (qualità \(Int((quality * 100).rounded())))")))
                try await VideoTranscoder.transcode(
                    source: src, destination: out, rate: .quality(quality),
                    extraMetadata: [VideoTranscoder.metadataItem(key: Self.sourceKey, value: id)],
                    allowFrameReordering: reordering
                ) { p in self.onEvent(.progress(id, p)) }
                onEvent(.step(id, "Verifica"))
                outInfo = try await VideoTranscoder.probe(url: out)
                do {
                    try await verifyStructure(source: src, output: out, srcInfo: info, outInfo: outInfo)
                } catch PipelineError.lastFrameDuration(_) where reordering {
                    // con i B-frame il codificatore a volte ricalcola la durata dell'ultimo fotogramma:
                    // senza riordino l'ultimo mostrato è anche l'ultimo decodificato e la durata resta quella vera
                    reordering = false
                    continue
                }
                do {
                    check = try await verifyQuality(source: src, output: out, srcInfo: info)
                    break
                } catch PipelineError.verification(_) where !qualityRaised && quality < 1.0 {
                    qualityRaised = true
                    quality = quality >= 0.9 ? 1.0 : min(1.0, quality + 0.06)   // seconda codifica: oltre il tetto della ricerca
                }
            }
            guard SavingsEstimator.isWorthIt(fileSize: info.fileSize, estimated: outInfo.fileSize) else {
                throw PipelineError.notWorthIt(info.fileSize, outInfo.fileSize)
            }

            // prova locale: copia e originale restano in una cartella, per confrontarli; Foto non si tocca
            if let folder = settings.localTestFolder {
                onEvent(.step(id, String(localized: "Salvataggio nella cartella della prova")))
                let (copyURL, originalURL) = try Self.keepLocally(copy: out, original: src, filename: filename,
                                                                  in: URL(fileURLWithPath: folder, isDirectory: true))
                try await store.update(id) {
                    $0.state = .checkedLocally; $0.newBytes = outInfo.fileSize; $0.wasHDR = info.isHDR
                    $0.quality = quality; $0.meanPSNR = check.meanPSNR; $0.lowPSNR = check.lowPSNR
                    $0.copyVersion = Job.currentCopyVersion
                    $0.localCopyPath = copyURL.path; $0.localOriginalPath = originalURL.path
                }
                throw LocalDone()
            }

            // 5) import: l'id della copia si registra subito, prima della verifica dei metadati,
            //    così una copia non verificata non resta mai fuori dal registro
            onEvent(.step(id, String(localized: "Importazione in Foto")))
            var opts = CreationOptions()
            opts.extraAlbum = testAlbum
            opts.extraAlbumTitle = testAlbum == nil ? settings.testAlbumTitle : nil
            let isTestRun = testAlbum != nil   // nell'album di prova: alla ripresa definitiva va archiviata
            let entry = { (newId: String) in
                ImportJournal.Entry(originalId: id, newId: newId, newBytes: outInfo.fileSize, wasHDR: info.isHDR,
                                    quality: quality, meanPSNR: check.meanPSNR, lowPSNR: check.lowPSNR,
                                    testCopy: isTestRun)
            }
            let journal = self.journal
            opts.onPlaceholder = { newId in try? journal.record(entry(newId)) }
            let newId = try await LibraryWriter.createCompressedCopy(of: asset, fileURL: out, originalFilename: filename, options: opts)
            try await store.update(id) {
                $0.newId = newId; $0.newBytes = outInfo.fileSize; $0.wasHDR = info.isHDR; $0.copyVersion = Job.currentCopyVersion
                $0.quality = quality; $0.meanPSNR = check.meanPSNR; $0.lowPSNR = check.lowPSNR
            }
            journal.remove(id)
            try await verifyImported(newId: newId, original: original, filename: filename)
            if let album = testAlbum {
                guard let copy = LibraryWriter.fetchAsset(localIdentifier: newId),
                      LibraryWriter.userAlbums(containing: copy).contains(where: { $0.localIdentifier == album.localIdentifier })
                else { throw PipelineError.verification("copia non aggiunta all'album di prova") }
            }
            // copia di prova solo se è davvero nell'album di prova
            try await store.update(id) { $0.state = .verified; $0.testCopy = self.testAlbum != nil }
        } catch is LocalDone {
            // prova locale conclusa: stato già salvato
        } catch let e as PipelineError {
            let preset = settings.preset
            try? await store.update(id) {
                $0.state = e.isSkip ? .skipped : .failed; $0.note = e.description
                if case .notWorthIt = e { $0.markNotWorthIt(under: preset) }
            }
        } catch {
            try? await store.update(id) { $0.state = .failed; $0.note = "\(error)" }
        }
        try? FileManager.default.removeItem(at: dir)
        if reservedBytes > 0 { await budget.release(reservedBytes) }
        if let j = await store.job(id) { onEvent(.finished(j)) }
    }

    private var isCancelled: Bool { cancelled }

    private struct LocalDone: Error {}

    /// Nome della cartella della prova locale in Filmati, nelle due lingue dell'app.
    public static let localTestFolderName = BilingualName(it: "RollZipper — Prova", en: "RollZipper — Test")
    public static var moviesFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true) }

    /// Cartella della prova locale: una sola, svuotata all'inizio di ogni prova (resta solo l'ultima).
    /// È quella che c'è già, in una delle due lingue; altrimenti quella nella lingua dell'app.
    public static var localTestFolder: URL { localTestFolder(in: moviesFolder) }

    /// Cartella di una nuova prova: quella nella lingua dell'app (vedi `newLocalTestFolder`).
    public static var currentLanguageTestFolder: URL {
        moviesFolder.appendingPathComponent(localTestFolderName.current(), isDirectory: true)
    }

    static func localTestFolder(in movies: URL, english: Bool = AppLanguage.isEnglish) -> URL {
        let current = movies.appendingPathComponent(localTestFolderName.current(english: english), isDirectory: true)
        let other = movies.appendingPathComponent(localTestFolderName.other(english: english), isDirectory: true)
        let fm = FileManager.default
        return !fm.fileExists(atPath: current.path) && fm.fileExists(atPath: other.path) ? other : current
    }

    /// Contrassegno scritto dall'app nella cartella della prova: solo una cartella che lo ha (o, per le prove
    /// della 0.2.0-beta.1, il nome italiano) si svuota o si elimina. Una cartella dell'utente con lo stesso
    /// nome non si tocca mai.
    static let testFolderMarker = ".rollzipper-prova"

    public enum LocalTestFolderError: Error, LocalizedError {
        case notCreatedByApp(String)
        public var errorDescription: String? {
            switch self {
            case .notCreatedByApp(let name):
                return String(localized: "In Filmati c'è già una cartella \"\(name)\" che non è stata creata da RollZipper: spostala o rinominala, poi riprova.")
            }
        }
    }

    /// La cartella è della prova dell'app: ha il contrassegno, oppure ha il nome italiano (le prove della
    /// 0.2.0-beta.1 non scrivevano il contrassegno e la cartella si svuotava già allora).
    static func isAppTestFolder(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(testFolderMarker).path)
            || folder.lastPathComponent == localTestFolderName.it
    }

    /// Controlla, senza toccare nulla, che una nuova prova possa usare la cartella nella lingua dell'app.
    public static func checkNewLocalTestFolder(in movies: URL = moviesFolder, english: Bool = AppLanguage.isEnglish) throws {
        let folder = movies.appendingPathComponent(localTestFolderName.current(english: english), isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path), !isAppTestFolder(folder) {
            throw LocalTestFolderError.notCreatedByApp(folder.lastPathComponent)
        }
    }

    /// Cartella di una nuova prova, nella lingua dell'app, vuota e contrassegnata. Quella col nome nell'altra
    /// lingua (la prova precedente, fatta con l'app nell'altra lingua) si elimina solo se è dell'app.
    public static func newLocalTestFolder(in movies: URL = moviesFolder, english: Bool = AppLanguage.isEnglish) throws -> URL {
        try checkNewLocalTestFolder(in: movies, english: english)
        let folder = movies.appendingPathComponent(localTestFolderName.current(english: english), isDirectory: true)
        try emptyLocalTestFolder(folder)
        try Data().write(to: folder.appendingPathComponent(testFolderMarker))
        let other = movies.appendingPathComponent(localTestFolderName.other(english: english), isDirectory: true)
        if FileManager.default.fileExists(atPath: other.path), isAppTestFolder(other) { try FileManager.default.removeItem(at: other) }
        return folder
    }

    /// Svuota la cartella della prova locale: contiene solo file creati dall'app (copie e originali scaricati).
    public static func emptyLocalTestFolder(_ folder: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Sposta copia e originale nella cartella della prova: "nome.ext" (originale) e "nome — compresso.MOV".
    /// Un nome già presente (due video con lo stesso nome) riceve un numero.
    /// Nella lingua dell'app: "nome — compressed.MOV" in inglese.
    static func keepLocally(copy: URL, original: URL, filename: String, in folder: URL,
                            english: Bool = AppLanguage.isEnglish) throws -> (copy: URL, original: URL) {
        let suffix = english ? "compressed" : "compresso"
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (filename as NSString).deletingPathExtension
        let ext = original.pathExtension.isEmpty ? (filename as NSString).pathExtension : original.pathExtension
        var n = 1
        func names() -> (URL, URL) {
            let b = n == 1 ? base : "\(base) (\(n))"
            return (folder.appendingPathComponent("\(b) — \(suffix).MOV"), folder.appendingPathComponent(b).appendingPathExtension(ext))
        }
        var (c, o) = names()
        while fm.fileExists(atPath: c.path) || fm.fileExists(atPath: o.path) { n += 1; (c, o) = names() }
        try fm.moveItem(at: copy, to: c)
        try fm.moveItem(at: original, to: o)
        return (c, o)
    }

    static let sourceKey = "com.rollzipper.source"

    private func withRetry<T>(attempts: Int, _ op: () async throws -> T) async throws -> T {
        var last: Error?
        for i in 0..<attempts {
            do { return try await op() } catch {
                last = error
                if cancelled || i == attempts - 1 { break }
                try await Task.sleep(nanoseconds: UInt64(5_000_000_000 * (i + 1)))
            }
        }
        throw last!
    }

    /// Struttura del file: durata di ogni traccia, tracce audio, rotazione, colore, fotogrammi, metadati del file.
    private func verifyStructure(source: URL, output: URL, srcInfo: SourceVideoInfo, outInfo: SourceVideoInfo) async throws {
        if abs(srcInfo.durationSeconds - outInfo.durationSeconds) > 0.05 {
            throw PipelineError.verification(String(format: "durata %.3f vs %.3f s", srcInfo.durationSeconds, outInfo.durationSeconds))
        }
        if srcInfo.audioTrackCount != outInfo.audioTrackCount {
            throw PipelineError.verification("tracce audio \(srcInfo.audioTrackCount) vs \(outInfo.audioTrackCount)")
        }
        if srcInfo.rotationDegrees != outInfo.rotationDegrees { throw PipelineError.verification("rotazione diversa") }
        if Self.geometryDiffers(srcInfo, outInfo) {
            throw PipelineError.verification("geometria diversa (dimensioni, rapporto dei pixel o zona visibile)")
        }
        if Self.colorDiffers(srcInfo, outInfo) {
            throw PipelineError.verification("proprietà del colore diverse (HDR, profondità, range o primari)")
        }
        // ogni traccia (video e audio) deve coprire lo stesso intervallo: un audio accorciato non passa
        let sa = try await Self.trackRanges(source), oa = try await Self.trackRanges(output)
        guard sa.count == oa.count else { throw PipelineError.verification("numero di tracce \(sa.count) vs \(oa.count)") }
        for (a, b) in zip(sa, oa) {
            guard a.type == b.type else { throw PipelineError.verification("ordine delle tracce diverso") }
            if abs(a.start - b.start) > 0.05 || abs(a.end - b.end) > 0.05 || abs(a.duration - b.duration) > 0.05 {
                throw PipelineError.verification(String(format: "traccia %@: %.2f–%.2f s vs %.2f–%.2f s", a.type, a.start, a.end, b.start, b.end))
            }
            if a.enabled != b.enabled || a.language != b.language || a.extendedLanguage != b.extendedLanguage {
                throw PipelineError.verification("traccia \(a.type): abilitazione o lingua diverse")
            }
        }
        // fotogrammi visibili: stesso numero e stessi istanti (anche a frame rate variabile).
        // I campioni di pre-roll (timestamp prima dell'inizio della traccia) non si mostrano e non contano.
        let a = try await Self.displayedFrames(source), b = try await Self.displayedFrames(output)
        var lastFrame: String?   // si segnala per ultimo: il nuovo tentativo serve solo se tutto il resto è a posto
        switch Self.frameTimingDifference(a, b) {
        case nil: break
        case .count(let x, let y)?: throw PipelineError.verification("fotogrammi \(x) vs \(y)")
        case .time(let i, let copy, let orig)?:
            throw PipelineError.verification(String(format: "fotogramma %d a %.4f s invece di %.4f s", i, copy, orig))
        case .duration(let i, let copy, let orig, let isLast)?:
            let text = String(format: "fotogramma %d dura %.4f s invece di %.4f s", i, copy, orig)
            guard isLast else { throw PipelineError.verification(text) }
            lastFrame = text
        }
        // metadati del file (data con fuso, GPS ISO 6709, marca/modello, software…): tutti presenti e uguali
        let missing = try await Self.missingFileMetadata(source: source, output: output)
        // metadati con chiavi numeriche non risolte (file riscritto da ffmpeg o simili): AVFoundation non sa
        // copiarli e la copia perderebbe data e luogo. Il video resta com'è.
        if !missing.isEmpty, missing.allSatisfy({ $0.hasPrefix("itsk/") || $0.hasPrefix("uiso/") }) {
            throw PipelineError.verification("metadati in formato non standard (file riscritto da un altro programma): video lasciato intatto")
        }
        if !missing.isEmpty { throw PipelineError.verification("metadati del file mancanti: " + missing.joined(separator: ", ")) }
        if let d = try Self.containerDatesDifference(source: source, output: output) { throw PipelineError.verification(d) }
        let trackMissing = try await Self.missingTrackMetadata(source: source, output: output)
        if !trackMissing.isEmpty { throw PipelineError.verification("metadati delle tracce mancanti: " + trackMissing.prefix(5).joined(separator: ", ")) }
        if let lastFrame { throw PipelineError.lastFrameDuration(lastFrame) }
    }

    /// Qualità sui tratti campione del file finale: media **e** 5° percentile (RF-9).
    private func verifyQuality(source: URL, output: URL, srcInfo: SourceVideoInfo) async throws -> QualityMeasurement {
        var ms: [QualityMeasurement] = []
        for r in SampleRanges.make(duration: srcInfo.durationSeconds, length: 3) {
            ms.append(try await FrameComparator.measure(reference: source, distorted: output, timeRange: r))
        }
        let frames = ms.reduce(0) { $0 + $1.frames }
        guard frames > 0, ms.allSatisfy({ $0.frames > 0 }) else { throw PipelineError.verification("nessun fotogramma misurato") }
        let mse = ms.reduce(0.0) { $0 + pow(10, -$1.meanPSNR / 10) * Double($1.frames) } / Double(frames)
        let m = QualityMeasurement(frames: frames, meanPSNR: min(QualityMeasurement.identicalPSNR, -10 * log10(max(mse, 1e-10))),
                                   lowPSNR: ms.map(\.lowPSNR).min() ?? 0, minPSNR: ms.map(\.minPSNR).min() ?? 0)
        // tolleranza di 0,5 dB rispetto ai campioni della ricerca (tratti diversi)
        let target = QualityTarget.forPreset(settings.preset, hdr: srcInfo.isHDR)
        if m.meanPSNR < target.minMeanPSNR - 0.5 || m.lowPSNR < target.minLowPSNR - 0.5 {
            throw PipelineError.verification(String(format: "qualità %.1f dB (p5 %.1f) sotto l'obiettivo %.1f (p5 %.1f)",
                                                    m.meanPSNR, m.lowPSNR, target.minMeanPSNR, target.minLowPSNR))
        }
        return m
    }

    private struct TrackRange {
        let type: String; let start: Double; let duration: Double
        let enabled: Bool; let language: String?; let extendedLanguage: String?
        var end: Double { start + duration }
    }

    private static func trackRanges(_ url: URL) async throws -> [TrackRange] {
        let asset = AVURLAsset(url: url)
        var out: [TrackRange] = []
        let tracks = try await asset.loadTracks(withMediaType: .video) + asset.loadTracks(withMediaType: .audio)
        for t in tracks {
            let (r, enabled, lang, ext) = try await t.load(.timeRange, .isEnabled, .languageCode, .extendedLanguageTag)
            out.append(TrackRange(type: t.mediaType.rawValue, start: r.start.seconds, duration: r.duration.seconds,
                                  enabled: enabled, language: lang, extendedLanguage: ext?.lowercased()))
        }
        return out   // ordine delle tracce nel file: video poi audio, come scritte
    }

    /// Metadati del contenitore presenti nell'originale e assenti o diversi nella copia.
    /// Ogni occorrenza conta (stesso identificatore in più lingue): si confrontano multinsiemi
    /// di identificatore + lingua + valore.
    /// Colore: HDR, profondità e range sempre uguali; primari, trasferimento e matrice uguali se l'originale li
    /// dichiara. Un originale senza etichette di colore (alcuni video salvati dal web) riceve dal codificatore
    /// quelle che i player gli attribuiscono comunque (BT.601 per i video piccoli, BT.709 per gli HD): i pixel
    /// passano senza conversioni, cambia solo che l'etichetta ora è scritta.
    /// Stessi pixel codificati, stesso rapporto dei pixel (anche se scritto con numeri diversi) e stessa zona visibile.
    static func geometryDiffers(_ a: SourceVideoInfo, _ b: SourceVideoInfo) -> Bool {
        if a.width != b.width || a.height != b.height { return true }
        let pa = a.pixelAspect ?? [1, 1], pb = b.pixelAspect ?? [1, 1]
        if pa[0] * pb[1] != pa[1] * pb[0] { return true }
        return VideoTranscoder.effectiveCleanAperture(a) != VideoTranscoder.effectiveCleanAperture(b)
    }

    static func colorDiffers(_ a: SourceVideoInfo, _ b: SourceVideoInfo) -> Bool {
        if a.isHDR != b.isHDR || a.tenBit != b.tenBit || a.fullRange != b.fullRange { return true }
        let untagged = a.colorPrimaries == nil && a.transferFunction == nil && a.yCbCrMatrix == nil
        if untagged { return false }
        return a.colorPrimaries != b.colorPrimaries || a.transferFunction != b.transferFunction || a.yCbCrMatrix != b.yCbCrMatrix
    }

    /// Metadati che la copia perderebbe (`itsk/…` di ffmpeg e simili, chiavi ISO `uiso/…` tranne il software).
    static func hasNonStandardMetadata(_ url: URL) async throws -> Bool {
        try await VideoTranscoder.hasUnportableMetadata(AVURLAsset(url: url).load(.metadata))
    }

    static func missingFileMetadata(source: URL, output: URL) async throws -> [String] {
        // l'originale come la copia deve scriverlo (il software in formato ISO diventa ©swr)
        let a = try await metadataEntries(VideoTranscoder.portableMetadata(AVURLAsset(url: source).load(.metadata)))
        let b = try await metadataEntries(AVURLAsset(url: output).load(.metadata))
        return a.keys.sorted().filter { (b[$0] ?? 0) < a[$0]! }.map { String($0.prefix(120)) }
    }

    /// Date di creazione e modifica di filmato, tracce e media: uguali all'originale (tracce accoppiate per tipo).
    static func containerDatesDifference(source: URL, output: URL) throws -> String? {
        let a = try ContainerDates.read(source), b = try ContainerDates.read(output)
        if a.movie != b.movie { return "date del filmato diverse dall'originale" }
        for h in Set(b.tracks.map(\.handler)).sorted() {
            let sa = a.tracks(of: h), sb = b.tracks(of: h)
            guard sb.count <= sa.count else { return "traccia \(h) in più nella copia" }
            if let i = sb.indices.first(where: { sb[$0].header != sa[$0].header || sb[$0].media != sa[$0].media }) {
                return "date della traccia \(h) \(i + 1) diverse dall'originale"
            }
        }
        return nil
    }

    /// Multinsieme identificatore + lingua + valore tipizzato.
    static func metadataEntries(_ items: [AVMetadataItem]) async throws -> [String: Int] {
        var d: [String: Int] = [:]
        for item in items {
            guard let key = item.identifier?.rawValue, !key.contains(sourceKey), !key.contains(LegacyName.sourceKey) else { continue }
            let value = try await item.load(.value)
            let lang = (item.extendedLanguageTag ?? item.locale?.identifier ?? "")
                .replacingOccurrences(of: "_", with: "-").lowercased()
            let typed: String
            if item.identifier == .quickTimeUserDataSoftware {
                // il tipo del testo convertito si legge dalla copia come non dichiarato: conta il testo
                typed = "testo:\(try await item.load(.stringValue) ?? "nil")"
            } else if let data = value as? Data ?? (value as? NSData).map({ Data(referencing: $0) }) {
                typed = "\(item.dataType ?? "data"):\(data.base64EncodedString())"   // byte per byte
            } else {
                typed = "\(item.dataType ?? "\(value.map { "\(type(of: $0))" } ?? "nil")"):\(value.map { "\($0)" } ?? "nil")"
            }
            d["\(key) [\(lang)] = \(typed)", default: 0] += 1
        }
        return d
    }

    /// Metadati delle tracce (obiettivo, focale…) e tracce di metadati temporizzati (orientamento, volti,
    /// Live Photo): nella copia devono esserci tutti, con gli stessi campioni, istanti e legami.
    static func missingTrackMetadata(source: URL, output: URL) async throws -> [String] {
        let sa = AVURLAsset(url: source), oa = AVURLAsset(url: output)
        var problems: [String] = []
        // metadati di traccia, per video e audio nell'ordine del file
        for type in [AVMediaType.video, .audio] {
            let st = try await sa.loadTracks(withMediaType: type), ot = try await oa.loadTracks(withMediaType: type)
            for (i, (s, o)) in zip(st, ot).enumerated() {
                let a = try await metadataEntries(s.load(.metadata)), b = try await metadataEntries(o.load(.metadata))
                for k in a.keys.sorted() where (b[k] ?? 0) < a[k]! { problems.append("traccia \(type.rawValue) \(i + 1): " + String(k.prefix(100))) }
                if try await links(s, in: sa) != links(o, in: oa) { problems.append("traccia \(type.rawValue) \(i + 1): legami con le altre tracce diversi") }
            }
        }
        // tracce di metadati temporizzati
        let sm = try await sa.loadTracks(withMediaType: .metadata), om = try await oa.loadTracks(withMediaType: .metadata)
        guard sm.count == om.count else { return problems + ["tracce di metadati \(sm.count) vs \(om.count)"] }
        for (i, (s, o)) in zip(sm, om).enumerated() {
            let name = "traccia di metadati \(i + 1)"
            let si = try await identifiers(s), oi = try await identifiers(o)
            if si != oi { problems.append("\(name): contenuto diverso"); continue }
            if try await s.load(.isEnabled) != o.load(.isEnabled) { problems.append("\(name): abilitazione diversa") }
            let sm = try await metadataEntries(s.load(.metadata)), om = try await metadataEntries(o.load(.metadata))
            if sm.contains(where: { (om[$0.key] ?? 0) < $0.value }) { problems.append("\(name): metadati della traccia") }
            if try await links(s, in: sa) != links(o, in: oa) { problems.append("\(name): legami con le altre tracce diversi") }
            let ss = try await samples(s, in: sa), os = try await samples(o, in: oa)
            if ss.count != os.count { problems.append("\(name): campioni \(ss.count) vs \(os.count)"); continue }
            if let j = ss.indices.first(where: { abs(ss[$0].time - os[$0].time) > 0.001 || abs(ss[$0].duration - os[$0].duration) > 0.001 }) {
                problems.append(String(format: "%@: campione %d a %.4f s invece di %.4f s", name, j, os[j].time, ss[j].time))
            } else if let j = ss.indices.first(where: { ss[$0].data != os[$0].data }) {
                problems.append("\(name): campione \(j) diverso")
            }
        }
        return problems
    }

    private static func identifiers(_ t: AVAssetTrack) async throws -> [String] {
        try await t.load(.formatDescriptions).flatMap { (CMMetadataFormatDescriptionGetIdentifiers($0) as? [String]) ?? [] }
    }

    /// Legami verso altre tracce, descritti con il tipo del legame e il tipo (e la posizione) della traccia di arrivo.
    private static func links(_ t: AVAssetTrack, in asset: AVAsset) async throws -> [String] {
        let all = try await asset.load(.tracks)
        var out: [String] = []
        for type in try await t.load(.availableTrackAssociationTypes) {
            for ref in try await t.loadAssociatedTracks(ofType: type) {
                let same = all.filter { $0.mediaType == ref.mediaType }
                out.append("\(type.rawValue)>\(ref.mediaType.rawValue)#\(same.firstIndex { $0.trackID == ref.trackID } ?? -1)")
            }
        }
        return out.sorted()
    }

    private struct TimedSample { let time: Double; let duration: Double; let data: Data }

    /// Campioni **come si mostrano**: tempi del media portati sulla timeline con l'unico segmento della edit list,
    /// la parte fuori dal segmento tagliata (non si mostra mai). Due file con edit list diverse ma la stessa
    /// presentazione risultano uguali. Una edit list con più segmenti o velocità diversa non si confronta: errore.
    private static func samples(_ t: AVAssetTrack, in asset: AVAsset) async throws -> [TimedSample] {
        let segments = try await t.load(.segments).filter { !$0.isEmpty }
        guard segments.count == 1, segments[0].timeMapping.source.duration == segments[0].timeMapping.target.duration else {
            throw PipelineError.verification("traccia di metadati con edit list complessa: video lasciato intatto")
        }
        let map = segments[0].timeMapping
        let s0 = map.source.start, s1 = map.source.end
        let r = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
        r.add(o); r.startReading()
        var out: [TimedSample] = []
        while let sb = o.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sb) > 0 else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb), dur = CMSampleBufferGetDuration(sb)
            guard pts.isNumeric else { continue }
            let end = dur.isNumeric ? CMTimeAdd(pts, dur) : pts
            // fuori dal segmento: non si mostra (un campione di durata zero conta se cade dentro)
            guard CMTimeCompare(pts, s1) < 0, CMTimeCompare(end, s0) > 0 || (CMTimeCompare(end, pts) == 0 && CMTimeCompare(pts, s0) >= 0) else { continue }
            let shownStart = CMTimeMaximum(pts, s0), shownEnd = CMTimeMinimum(end, s1)
            var data = Data()
            if let bb = CMSampleBufferGetDataBuffer(sb) {
                let n = CMBlockBufferGetDataLength(bb)
                data = Data(count: n)
                _ = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }
            }
            out.append(TimedSample(time: CMTimeAdd(map.target.start, CMTimeSubtract(shownStart, s0)).seconds,
                                   duration: CMTimeMaximum(.zero, CMTimeSubtract(shownEnd, shownStart)).seconds, data: data))
        }
        if r.status == .failed { throw r.error ?? PipelineError.verification("lettura dei metadati temporizzati") }
        return out
    }

    /// Un fotogramma mostrato: istante e durata di presentazione.
    struct ShownFrame: Equatable { let time: Double; let duration: Double }

    /// Prima differenza tra i fotogrammi mostrati di originale e copia (tolleranza 1 ms).
    enum FrameTimingDifference: Equatable {
        case count(original: Int, copy: Int)
        case time(index: Int, copy: Double, original: Double)
        /// un buco (o una sovrapposizione) tra fotogrammi cambierebbe la riproduzione
        case duration(index: Int, copy: Double, original: Double, isLast: Bool)
    }

    /// Stesso numero e stessi istanti (anche a frame rate variabile), poi stesse durate.
    static func frameTimingDifference(_ a: [ShownFrame], _ b: [ShownFrame]) -> FrameTimingDifference? {
        if a.isEmpty || a.count != b.count { return .count(original: a.count, copy: b.count) }
        if let i = a.indices.first(where: { abs(a[$0].time - b[$0].time) > 0.001 }) {
            return .time(index: i, copy: b[i].time, original: a[i].time)
        }
        if let i = a.indices.first(where: { abs(a[$0].duration - b[$0].duration) > 0.001 }) {
            return .duration(index: i, copy: b[i].duration, original: a[i].duration, isLast: i == a.count - 1)
        }
        return nil
    }

    /// Fotogrammi **mostrati** (istante e durata), così come li presenta un player.
    /// - Traccia con un solo segmento di edit list (il caso dei video iPhone): lettura senza decodifica, applicando
    ///   il segmento ai tempi del media; si escludono il pre-roll e i campioni marcati DoNotDisplay.
    /// - Edit list con più segmenti o velocità diversa da 1: lettura con decodifica, che applica la edit list
    ///   esattamente come la riproduzione (più lenta, ma rara).
    static func displayedFrames(_ url: URL) async throws -> [ShownFrame] {
        let asset = AVURLAsset(url: url)
        guard let t = try await asset.loadTracks(withMediaType: .video).first else { return [] }
        let segments = try await t.load(.segments).filter { !$0.isEmpty }
        let simple = segments.count == 1 && segments[0].timeMapping.source.duration == segments[0].timeMapping.target.duration
        let r = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: simple ? nil
            : [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        o.alwaysCopiesSampleData = false
        r.add(o); r.startReading()
        var frames: [ShownFrame] = []
        let map = segments.first?.timeMapping
        while let sb = o.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sb)
            guard count > 0 else { continue }   // buffer marcatori, senza fotogrammi
            if !simple {
                // decodificato: tempi già nella timeline di presentazione
                let pts = CMSampleBufferGetPresentationTimeStamp(sb), dur = CMSampleBufferGetDuration(sb)
                if pts.isNumeric { frames.append(ShownFrame(time: pts.seconds, duration: dur.isNumeric ? dur.seconds : 0)) }
                continue
            }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]]
            var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
            var n: CMItemCount = 0
            if CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &timing, entriesNeededOut: &n) != noErr || n == 0 {
                timing = [CMSampleTimingInfo(duration: CMSampleBufferGetDuration(sb),
                                             presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sb), decodeTimeStamp: .invalid)]
                n = 1
            }
            for (i, ti) in timing.prefix(Int(n)).enumerated() {
                if let a = attachments, i < a.count, (a[i][kCMSampleAttachmentKey_DoNotDisplay] as? Bool) == true { continue }
                guard let map, ti.presentationTimeStamp.isNumeric else { continue }
                let s0 = map.source.start, s1 = map.source.end
                let pts = ti.presentationTimeStamp
                let end = ti.duration.isNumeric ? CMTimeAdd(pts, ti.duration) : pts
                // confronto in CMTime, esatto: conta se l'intervallo [pts, end) interseca [s0, s1)
                guard CMTimeCompare(end, s0) > 0, CMTimeCompare(pts, s1) < 0 else { continue }
                let shownStart = CMTimeMaximum(pts, s0), shownEnd = CMTimeMinimum(end, s1)
                let tStart = CMTimeAdd(map.target.start, CMTimeSubtract(shownStart, s0))
                frames.append(ShownFrame(time: tStart.seconds, duration: CMTimeSubtract(shownEnd, shownStart).seconds))
            }
        }
        if r.status == .failed { throw r.error ?? PipelineError.verification("lettura fotogrammi") }
        return frames.sorted { $0.time < $1.time }
    }

    /// Solo gli istanti (per i test e i messaggi).
    static func displayedFrameTimes(_ url: URL) async throws -> [Double] { try await displayedFrames(url).map(\.time) }

    /// Rilegge da Foto il nuovo asset e confronta i metadati con l'originale (RF-11).
    /// Un campo presente nell'originale e assente nella copia è un errore.
    private func verifyImported(newId: String, original: AssetSnapshot, filename: String) async throws {
        try await Task.sleep(nanoseconds: 1_500_000_000)
        guard let a = LibraryWriter.fetchAsset(localIdentifier: newId) else { throw PipelineError.verification("nuovo asset non trovato") }
        let s = AssetSnapshot.of(a)
        var problems: [String] = []
        switch (original.creationDate, s.creationDate) {
        case let (d0?, d1?): if abs(d0.timeIntervalSince(d1)) > 1 { problems.append("data") }
        case (_?, nil): problems.append("data mancante")
        default: break
        }
        if let la = original.latitude, let lo = original.longitude {
            if let nla = s.latitude, let nlo = s.longitude {
                if max(abs(nla - la), abs(nlo - lo)) > 1e-4 { problems.append("posizione") }
            } else { problems.append("posizione mancante") }
        }
        if s.originalFilename != filename { problems.append("nome file") }
        if s.isFavorite != original.isFavorite { problems.append("preferito") }
        if s.isHidden != original.isHidden { problems.append("nascosto") }
        let technical = OriginalsCleaner.technicalAlbumIds()
        if Set(original.albumIds).subtracting(technical) != Set(s.albumIds).subtracting(technical) { problems.append("album") }
        if !problems.isEmpty { throw PipelineError.verification("metadati: " + problems.joined(separator: ", ")) }
    }
}

/// Eliminazione degli originali verificati (RF-15) o raccolta in album (RF-14), sempre limitata a un lotto.
public enum OriginalsCleaner {
    public static let reviewAlbumTitle = "RollZipper — Originali sostituiti"
    public static let testAlbumTitle = "RollZipper — Prova"

    static let technicalKey = "technicalAlbumIds"   // titolo → id dell'album creato dall'app

    /// I titoli qui sopra sono le chiavi (in italiano) con cui l'app ricorda i suoi album; in Foto l'album
    /// ha il nome nella lingua dell'app e viene rinominato se la lingua cambia (`LegacyName.renameAlbums`).
    static let albumNames: [String: BilingualName] = [
        reviewAlbumTitle: BilingualName(it: reviewAlbumTitle, en: "RollZipper — Replaced Originals"),
        testAlbumTitle: BilingualName(it: testAlbumTitle, en: "RollZipper — Test"),
    ]

    /// Nome in Foto dell'album dell'app con chiave `key`, nella lingua dell'app.
    public static func displayTitle(_ key: String, english: Bool = AppLanguage.isEnglish) -> String {
        albumNames[key]?.current(english: english) ?? key
    }
    /// Titolo dell'album di revisione **com'è in Foto** (ritrovato per id: può averlo rinominato l'utente,
    /// o la rinomina nella lingua dell'app può non essere ancora riuscita); se l'album non c'è, il nome che avrà.
    public static var reviewAlbumDisplayTitle: String {
        existingReviewAlbum()?.localizedTitle ?? displayTitle(reviewAlbumTitle)
    }

    /// Album **creati dall'app** (identificati per id, non per titolo: un album personale omonimo conta
    /// come album dell'utente). Non entrano nel confronto tra originale e copia.
    public static func technicalAlbumIds() -> Set<String> {
        Set((UserDefaults.standard.dictionary(forKey: technicalKey) as? [String: String] ?? [:]).values)
    }

    /// Album tecnico dell'app: si riusa solo quello creato dall'app stessa, mai un album dell'utente omonimo.
    public static func technicalAlbum(title: String) async throws -> PHAssetCollection {
        var map = UserDefaults.standard.dictionary(forKey: technicalKey) as? [String: String] ?? [:]
        if let id = map[title], let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return c
        }
        var placeholderId: String?
        try await PHPhotoLibrary.shared().performChanges {
            placeholderId = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: displayTitle(title))
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id = placeholderId,
              let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
        else { throw LibraryWriterError.noPlaceholder }
        map[title] = id
        UserDefaults.standard.set(map, forKey: technicalKey)
        return c
    }

    /// `unknown`: mancano sia l'originale sia la copia, probabilmente è aperta un'altra libreria di Foto:
    /// non si tocca nulla.
    enum Check { case ok, gone, unknown, problem(String) }

    /// Confronta lo stato **attuale** di originale e copia (sincrono: si usa anche dentro `performChanges`):
    /// copia presente e non modificata, stessa durata, stessi album (esclusi quelli tecnici dell'app),
    /// data, posizione, preferito e nascosto; originale ancora sostituibile.
    static func check(_ j: Job, technical: Set<String>) -> Check {
        let copyAsset = j.newId.flatMap { LibraryWriter.fetchAsset(localIdentifier: $0) }
        guard let orig = LibraryWriter.fetchAsset(localIdentifier: j.originalId) else { return copyAsset == nil ? .unknown : .gone }
        guard let copy = copyAsset else {
            return .problem("la copia compressa non è più nella libreria")
        }
        let o = AssetSnapshot.of(orig), c = AssetSnapshot.of(copy)
        if let r = LibraryScanner.hardSkipReason(for: orig) { return .problem("originale cambiato dopo la verifica (\(r.label.lowercased()))") }
        if c.hasAdjustments { return .problem("la copia è stata modificata in Foto dopo la verifica") }
        if abs(o.durationSeconds - c.durationSeconds) > 0.1 { return .problem("durata della copia diversa dall'originale") }
        if Set(o.albumIds).subtracting(technical) != Set(c.albumIds).subtracting(technical) { return .problem("album diversi tra originale e copia") }
        if !sameDate(o.creationDate, c.creationDate) { return .problem("data diversa tra originale e copia") }
        if !sameLocation(o, c) { return .problem("posizione diversa tra originale e copia") }
        if o.isFavorite != c.isFavorite || o.isHidden != c.isHidden { return .problem("preferito o nascosto diversi tra originale e copia") }
        return .ok
    }

    /// Applica `check` a ogni lavoro e registra l'esito di chi non passa.
    /// Il lotto si chiude solo se ogni lavoro verificato è stato gestito (`handled`: raccolti nell'album di
    /// revisione; con l'eliminazione i gestiti non sono più `.verified`). Uno saltato, per esempio perché
    /// indeterminato (`unknown`), tiene aperto il lotto: «Riprendi» lo ripropone.
    private static func finishIfDetermined(store: JobStore, batch: String, handled: Set<String> = []) async {
        let left = await store.verified(batch: batch).filter { !handled.contains($0.originalId) }
        if left.isEmpty { await store.markCleanupDone(batch: batch) }
    }

    private static func stillReplaceable(_ jobs: [Job], store: JobStore) async -> [Job] {
        let technical = technicalAlbumIds()
        var ok: [Job] = []
        for j in jobs {
            switch check(j, technical: technical) {
            case .ok: ok.append(j)
            case .unknown: continue
            case .gone:
                try? await store.update(j.originalId) { $0.state = .originalDeleted; $0.note = "originale rimosso fuori dall'app" }
            case .problem(let note):
                try? await store.update(j.originalId) { $0.state = .failed; $0.note = note + ": originale conservato" }
            }
        }
        return ok
    }

    static func sameDate(_ a: Date?, _ b: Date?) -> Bool {
        switch (a, b) {
        case let (x?, y?): return abs(x.timeIntervalSince(y)) <= 1
        case (nil, nil): return true
        default: return false
        }
    }

    static func sameLocation(_ a: AssetSnapshot, _ b: AssetSnapshot) -> Bool {
        switch (a.latitude, a.longitude, b.latitude, b.longitude) {
        case let (la?, lo?, lb?, lob?): return max(abs(la - lb), abs(lo - lob)) <= 1e-4
        case (nil, nil, nil, nil): return true
        default: return false
        }
    }

    /// Alla riapertura: un verificato il cui originale non c'è più (eliminazione completata in Foto
    /// ma registro non aggiornato, o rimozione fatta dall'utente) viene registrato come eliminato.
    public static func reconcile(store: JobStore) async {
        // copie importate in Foto ma non arrivate nel registro (chiusura tra commit e salvataggio)
        await store.recoverImports(ImportJournal(storeURL: store.url)) { LibraryWriter.fetchAsset(localIdentifier: $0) != nil }
        // eliminazione interrotta da una chiusura dell'app prima del salvataggio dell'esito
        for j in await store.verified() where j.deletionRequested == true {
            let origGone = LibraryWriter.fetchAsset(localIdentifier: j.originalId) == nil
            let copyGone = j.newId.flatMap({ LibraryWriter.fetchAsset(localIdentifier: $0) }) == nil
            try? await store.update(j.originalId) {
                $0.deletionRequested = nil
                if origGone && copyGone { $0.state = .failed; $0.note = Job.lostCopyNote }
                else if origGone { $0.state = .originalDeleted }
            }
        }
        // se manca anche la copia, probabilmente è aperta un'altra libreria di Foto: non si tocca nulla
        for j in await store.verified() where LibraryWriter.fetchAsset(localIdentifier: j.originalId) == nil
            && j.newId.flatMap({ LibraryWriter.fetchAsset(localIdentifier: $0) }) != nil {
            try? await store.update(j.originalId) { $0.state = .originalDeleted; $0.note = $0.note ?? "originale non più presente in Foto" }
        }
    }

    /// Elimina in **un'unica richiesta** gli originali verificati del lotto: macOS mostra una sola conferma.
    /// Gli originali finiscono in "Eliminati di recente".
    @discardableResult
    public static func deleteVerifiedOriginals(store: JobStore, batch: String) async throws -> Int {
        let jobs = await stillReplaceable(await store.verified(batch: batch), store: store)
        guard !jobs.isEmpty else { await finishIfDetermined(store: store, batch: batch); return 0 }
        let technical = technicalAlbumIds()
        // il controllo completo si ripete **dentro** la richiesta, sullo stato al momento del commit:
        // chi non passa più (es. GPS aggiornato da iCloud nel frattempo) non viene eliminato
        final class Outcome: @unchecked Sendable { var sent: [String] = []; var rejected: [(String, String)] = [] }
        let outcome = Outcome()
        // segno salvato **prima** della richiesta: se l'app si chiude tra l'eliminazione in Foto e il
        // salvataggio dell'esito, al riavvio `reconcile` sa che l'eliminazione era in corso
        try await store.updateMany(jobs.map(\.originalId)) { $0.deletionRequested = true }
        do {
            try await PHPhotoLibrary.shared().performChanges {
            var ids: [String] = []
            for j in jobs {
                switch check(j, technical: technical) {
                case .ok: ids.append(j.originalId)
                case .gone, .unknown: break
                case .problem(let n): outcome.rejected.append((j.originalId, n))
                }
            }
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: LibraryWriter.includingHidden)
            assets.enumerateObjects { a, _, _ in outcome.sent.append(a.localIdentifier) }
            if assets.count > 0 { PHAssetChangeRequest.deleteAssets(assets) }
            }
        } catch {
            // conferma negata o errore: nulla è stato eliminato
            try? await store.updateMany(jobs.map(\.originalId)) { $0.deletionRequested = nil }
            throw error
        }
        let rejected = Dictionary(outcome.rejected, uniquingKeysWith: { a, _ in a })
        let sent = Set(outcome.sent)
        // PhotoKit applica l'eliminazione dopo la conferma dell'utente, senza ricontrollare: se nel frattempo
        // una copia è sparita, l'originale è in "Eliminati di recente" e va segnalato per il recupero.
        // Esito e rimozione del segno di eliminazione in corso: un'unica scrittura.
        let lostCopy = Set(jobs.filter { sent.contains($0.originalId)
            && $0.newId.flatMap({ LibraryWriter.fetchAsset(localIdentifier: $0) }) == nil }.map(\.originalId))
        try await store.updateMany(jobs.map(\.originalId)) {
            $0.deletionRequested = nil
            if lostCopy.contains($0.originalId) {
                $0.state = .failed; $0.note = Job.lostCopyNote
            } else if sent.contains($0.originalId) {
                $0.state = .originalDeleted
            } else if let n = rejected[$0.originalId] {
                $0.state = .failed; $0.note = n + ": originale conservato"
            }
        }
        await finishIfDetermined(store: store, batch: batch)
        return outcome.sent.count
    }

    /// Modalità revisione manuale: raccoglie gli originali verificati del lotto in un album.
    public static func collectForReview(store: JobStore, batch: String) async throws -> Int {
        let jobs = await stillReplaceable(await store.verified(batch: batch), store: store)
        guard !jobs.isEmpty || existingReviewAlbum() != nil else { await finishIfDetermined(store: store, batch: batch); return 0 }
        let collected = try await updateReviewAlbum(store: store, adding: jobs)
        await finishIfDetermined(store: store, batch: batch, handled: collected)
        return collected.count
    }

    /// Ripulisce l'album di revisione (alla scansione, anche senza un nuovo lotto).
    /// - Returns: false se la pulizia non è riuscita (l'album può contenere originali non più sostituibili).
    @discardableResult
    public static func sanitizeReviewAlbum(store: JobStore) async -> Bool {
        guard existingReviewAlbum() != nil else { return true }
        do { _ = try await updateReviewAlbum(store: store, adding: []); return true } catch { return false }
    }

    /// Quanti originali sono nell'album da rivedere (0 se l'album non c'è).
    public static func reviewAlbumCount() -> Int {
        guard let album = existingReviewAlbum() else { return 0 }
        return PHAsset.fetchAssets(in: album, options: LibraryWriter.includingHidden).count
    }

    private static func existingReviewAlbum() -> PHAssetCollection? {
        (UserDefaults.standard.dictionary(forKey: technicalKey) as? [String: String])?[reviewAlbumTitle]
            .flatMap { PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject }
    }

    /// L'album è condiviso tra i lotti e deve contenere **solo** originali con una copia verificata ancora
    /// valida, così è sicuro eliminarlo tutto. In un'unica richiesta a Foto, sullo stato al momento del commit:
    /// esce tutto ciò che non passa più il controllo (o che il registro non conosce), entrano i nuovi che lo passano.
    /// Restituisce gli id aggiunti.
    private static func updateReviewAlbum(store: JobStore, adding jobs: [Job]) async throws -> Set<String> {
        let album: PHAssetCollection
        if let existing = existingReviewAlbum() { album = existing } else { album = try await technicalAlbum(title: reviewAlbumTitle) }
        let byId = Dictionary(await store.all().map { ($0.originalId, $0) }, uniquingKeysWith: { a, _ in a })
        let technical = technicalAlbumIds()
        final class Outcome: @unchecked Sendable { var added = Set<String>(); var notes: [(String, String)] = [] }
        let outcome = Outcome()
        try await PHPhotoLibrary.shared().performChanges {
            var stale: [PHAsset] = []
            PHAsset.fetchAssets(in: album, options: LibraryWriter.includingHidden).enumerateObjects { a, _, _ in
                guard let j = byId[a.localIdentifier], j.state == .verified else { stale.append(a); return }
                switch check(j, technical: technical) {
                case .ok: break
                case .problem(let n): stale.append(a); outcome.notes.append((j.originalId, n + ": originale tolto dall'album di revisione"))
                case .gone, .unknown: stale.append(a)
                }
            }
            var ids: [String] = []
            for j in jobs {
                switch check(j, technical: technical) {
                case .ok: ids.append(j.originalId)
                case .problem(let n): outcome.notes.append((j.originalId, n + ": originale conservato"))
                case .gone, .unknown: break
                }
            }
            let add = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: LibraryWriter.includingHidden)
            add.enumerateObjects { a, _, _ in outcome.added.insert(a.localIdentifier) }
            let req = PHAssetCollectionChangeRequest(for: album)
            if !stale.isEmpty { req?.removeAssets(stale as NSArray) }
            if add.count > 0 { req?.addAssets(add) }
        }
        for (id, n) in outcome.notes {
            try? await store.update(id) { $0.state = .failed; $0.note = n }
        }
        return outcome.added
    }
}
