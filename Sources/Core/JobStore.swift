import Foundation

/// Stato di un video nel registro (SPEC RF-13).
public enum JobState: String, Codable {
    case pending
    case running
    case verified          // copia compressa importata e verificata: l'originale è eliminabile
    case originalDeleted   // originale eliminato (in Eliminati di recente)
    case skipped
    case failed
    case checkedLocally    // prova locale: copia verificata e salvata in una cartella, mai entrata in Foto
}

public struct Job: Codable, Identifiable, Equatable {
    public var id: String { originalId }
    public var originalId: String
    public var filename: String
    public var state: JobState
    public var originalBytes: Int64
    public var newId: String?
    public var newBytes: Int64?
    public var quality: Double?
    public var meanPSNR: Double?
    public var lowPSNR: Double?
    public var wasHDR: Bool?
    /// Copie di prova sostituite da una ricompressione: restano in Foto e non vanno mai trattate come originali.
    public var archivedCopyIds: [String]?
    /// Dati tecnici del sorgente (per il rapporto diagnostico anonimo).
    public var traits: VideoTraits?
    public var note: String?          // motivo di salto o errore
    public var attempts: Int = 0
    public var updatedAt: Date = Date()
    public var isTest: Bool = false
    /// La copia collegata (`newId`) è stata creata durante una prova e sta nell'album di prova.
    public var testCopy: Bool?
    /// Formato della copia: le copie di una versione precedente non si riusano mai, il video si ricomprime.
    /// 1: senza metadati di traccia e tracce temporizzate. 2: senza date di filmato/tracce e legami audio ("fall").
    public var copyVersion: Int?
    public static let currentCopyVersion = 3
    /// Eliminazione dell'originale richiesta a Foto, esito non ancora salvato.
    public var deletionRequested: Bool?
    public static let lostCopyNote = "copia sparita durante la conferma: recupera l'originale da Eliminati di recente"
    /// Lavoro (lotto) a cui appartiene: pulizia e ripresa agiscono solo sul proprio lotto.
    public var batch: String?
    /// Prova locale: dove sono la copia e l'originale.
    public var localCopyPath: String?
    public var localOriginalPath: String?
    /// Preset più leggero con cui la copia non veniva abbastanza più piccola. Con questo o con uno più pesante
    /// il video non si riprova; resta anche se il video si rimette in coda con un preset più leggero.
    public var notWorthItPreset: QualityPreset?
    /// Il file ha metadati che una copia perderebbe (riscritto da ffmpeg o simili): il file non cambia,
    /// il video non si riprova con nessun preset.
    public var nonStandardMetadata: Bool?

    public init(originalId: String, filename: String, originalBytes: Int64, isTest: Bool = false, batch: String? = nil) {
        self.originalId = originalId; self.filename = filename
        self.originalBytes = originalBytes; self.state = .pending; self.isTest = isTest; self.batch = batch
    }

    /// Esito di un video non compresso sotto `preset`: stato, nota e, per gli scarti che si ripeterebbero
    /// (risparmio insufficiente, metadati non standard), il motivo da ricordare.
    public mutating func record(_ e: PipelineError, preset: QualityPreset) {
        state = e.isSkip ? .skipped : .failed; note = e.description
        switch e {
        case .notWorthIt: markNotWorthIt(under: preset)
        case .excluded(.nonStandardMetadata): nonStandardMetadata = true
        default: break
        }
    }

    /// Scartato per risparmio insufficiente con `preset`: si tiene il più leggero dei preset provati.
    public mutating func markNotWorthIt(under preset: QualityPreset) {
        if let old = notWorthItPreset, old.multiplier <= preset.multiplier { return }
        notWorthItPreset = preset
    }

    /// Video da non riprovare con `preset`: scartati per risparmio insufficiente con un preset che comprime quanto
    /// o più (con più qualità la copia verrebbe ancora più grande) e non compressi in Foto in seguito
    /// (una prova locale riuscita lascia l'originale com'è: non conta).
    public static func notWorthItIdentifiers(_ jobs: [Job], preset: QualityPreset) -> Set<String> {
        Set(jobs.filter { j in
            guard let tried = j.notWorthItPreset, [.pending, .skipped, .failed, .checkedLocally].contains(j.state) else { return false }
            return preset.multiplier >= tried.multiplier
        }.map(\.originalId))
    }

    /// Video da non riprovare con `preset`, con il motivo: metadati non standard (con qualunque preset)
    /// e risparmio insufficiente (vedi `notWorthItIdentifiers`). Solo i video non compressi in Foto.
    public static func rememberedSkips(_ jobs: [Job], preset: QualityPreset) -> [String: SkipReason] {
        var d: [String: SkipReason] = [:]
        for id in notWorthItIdentifiers(jobs, preset: preset) { d[id] = .notWorthIt }
        for j in jobs where j.nonStandardMetadata == true && [.pending, .skipped, .failed, .checkedLocally].contains(j.state) {
            d[j.originalId] = .nonStandardMetadata
        }
        return d
    }

    public var savedBytes: Int64 {
        guard [.verified, .originalDeleted, .checkedLocally].contains(state), let n = newBytes else { return 0 }
        return max(0, originalBytes - n)
    }
}

/// Registro persistente dei lavori: un file JSON scritto in modo atomico dopo ogni modifica.
/// È la fonte di verità per riprendere il lavoro (RF-19) e per l'eliminazione (RF-15).
/// Ogni modifica è applicata in memoria **solo dopo** che il salvataggio è riuscito.
public actor JobStore {
    public let url: URL
    private var jobs: [String: Job] = [:]
    /// Se il registro esistente non era leggibile: viene messo da parte (mai sovrascritto) e segnalato.
    public private(set) var loadError: String?
    /// Impostazioni di ogni lotto (preset, modalità di eliminazione, prova): la ripresa usa queste.
    private var batches: [String: PipelineSettings] = [:]
    /// Vero se il registro esistente non è stato letto né messo da parte: nessuna scrittura, per non perderlo.
    private var writesBlocked = false

    public init(url: URL) {
        self.url = url
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url), let list = try? Self.decoder.decode([Job].self, from: data) {
                jobs = Dictionary(list.map { ($0.originalId, $0) }, uniquingKeysWith: { a, b in a.updatedAt > b.updatedAt ? a : b })
            } else {
                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                let aside = url.deletingLastPathComponent().appendingPathComponent("jobs.corrotto-\(stamp).json")
                if (try? fm.moveItem(at: url, to: aside)) != nil {
                    loadError = String(localized: "Il registro dei lavori non era leggibile ed è stato conservato in \(aside.lastPathComponent).")
                } else {
                    writesBlocked = true
                    loadError = String(localized: "Il registro dei lavori (\(url.path)) non è leggibile e non è stato possibile metterlo da parte: l'app non scriverà nulla finché non viene sistemato.")
                }
            }
        }
        let bURL = Self.batchesURL(url)
        if fm.fileExists(atPath: bURL.path) {
            if let data = try? Data(contentsOf: bURL), let b = try? Self.decoder.decode([String: PipelineSettings].self, from: data) {
                batches = b
            } else {
                writesBlocked = true
                loadError = (loadError.map { $0 + " " } ?? "") + String(localized: "Le impostazioni dei lavori (\(bURL.lastPathComponent)) non sono leggibili: l'app non scriverà nulla finché non vengono sistemate.")
            }
        }
        // registro scritto prima di `notWorthItPreset`: lo scarto si ricava dalla nota e dal preset del lotto
        let savedBatches = batches
        for (k, j) in jobs where j.state == .skipped && j.notWorthItPreset == nil
            && j.note?.hasPrefix(PipelineError.notWorthItPrefix) == true {
            jobs[k]?.notWorthItPreset = j.batch.flatMap { savedBatches[$0]?.preset } ?? .balanced
        }
        let metadataNote = PipelineError.excluded(.nonStandardMetadata).description
        for (k, j) in jobs where j.state == .skipped && j.nonStandardMetadata == nil && j.note == metadataNote {
            jobs[k]?.nonStandardMetadata = true
        }
        // un lavoro rimasto "running" (crash/chiusura) torna in coda
        for (k, j) in jobs where j.state == .running { jobs[k]?.state = .pending }
    }

    public static func defaultURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // i dati creati quando l'app si chiamava OSxPhotoCompressor passano nella cartella nuova
        return LegacyName.supportDirectory(in: support, newName: "RollZipper").appendingPathComponent("jobs.json")
    }

    public func all() -> [Job] { Self.sorted(jobs) }
    public func job(_ id: String) -> Job? { jobs[id] }

    /// Identificatori degli asset creati dall'app (da non ricomprimere).
    public func producedIdentifiers() -> Set<String> {
        Set(jobs.values.compactMap(\.newId) + jobs.values.flatMap { $0.archivedCopyIds ?? [] })
    }

    /// Mette i video nel lotto `batch` e ne registra le impostazioni.
    /// - nuovi, falliti o saltati → in coda (una copia già creata resta collegata in `newId`);
    /// - saltati per metadati non standard → lasciati stare (si scarterebbero di nuovo);
    /// - in coda in un altro lotto → spostati in questo, con il tipo (prova/definitivo) di questo;
    /// - verificati **durante una prova** → adottati da un lavoro definitivo, senza ricodificare;
    /// - verificati in un lavoro definitivo (es. in revisione manuale), in corso o già eliminati → lasciati stare.
    public func enqueue(_ items: [(id: String, filename: String, bytes: Int64)], batch: String, settings: PipelineSettings) throws {
        let isTest = settings.isTest
        var next = jobs
        for it in items {
            if var j = next[it.id] {
                switch j.state {
                case .running, .originalDeleted: continue
                case .verified:
                    guard j.isTest, !isTest else { continue }
                    if Self.meets(j, settings.preset) {
                        j.batch = batch; j.isTest = false; j.testCopy = true
                    } else {
                        // copia di prova sotto il nuovo preset: si ricomprime; la copia di prova resta nel suo album
                        if let old = j.newId { j.archivedCopyIds = (j.archivedCopyIds ?? []) + [old] }
                        j.state = .pending; j.batch = batch; j.isTest = false; j.newId = nil; j.testCopy = nil; j.copyVersion = nil
                        j.newBytes = nil; j.quality = nil; j.meanPSNR = nil; j.lowPSNR = nil
                        j.note = (j.copyVersion ?? 1) < Job.currentCopyVersion
                            ? "copia di prova creata da una versione precedente: ricompressa (la copia di prova resta nell'album di prova)"
                            : "copia di prova sotto il nuovo preset: ricompressa (la copia di prova resta nell'album di prova)"
                    }
                case .pending, .failed, .skipped, .checkedLocally:
                    // metadati non standard: il file non cambia, si scarterebbe di nuovo dopo il download
                    // (anche alla ripresa del lotto). Resta escluso dov'è; una copia collegata va invece gestita sotto.
                    if j.nonStandardMetadata == true, j.newId == nil { continue }
                    // copia di una prova interrotta dopo l'import, sotto il preset del lavoro definitivo:
                    // resta nell'album di prova, archiviata (mai trattata come originale), e si ricomprime
                    // (verso un lavoro definitivo sempre: la copia è nell'album di prova, mai da riusare)
                    if j.testCopy ?? j.isTest, let old = j.newId, !isTest || !Self.meets(j, settings.preset) {
                        j.archivedCopyIds = (j.archivedCopyIds ?? []) + [old]
                        j.newId = nil; j.newBytes = nil; j.quality = nil; j.meanPSNR = nil; j.lowPSNR = nil; j.testCopy = nil
                        j.copyVersion = nil
                    }
                    if j.state != .pending { j.note = nil }
                    j.localCopyPath = nil; j.localOriginalPath = nil
                    j.state = .pending; j.batch = batch; j.isTest = isTest
                }
                j.updatedAt = Date()
                next[it.id] = j
            } else {
                next[it.id] = Job(originalId: it.id, filename: it.filename, originalBytes: it.bytes, isTest: isTest, batch: batch)
            }
        }
        var s = settings; s.batch = batch
        var nb = batches; nb[batch] = s
        try saveBatches(nb)
        try save(next)
        jobs = next; batches = nb
    }

    public func settings(batch: String) -> PipelineSettings? { batches[batch] }

    /// Video da non riprovare con `preset`, con il motivo (vedi `Job.rememberedSkips`).
    public func rememberedSkips(preset: QualityPreset) -> [String: SkipReason] {
        Job.rememberedSkips(Array(jobs.values), preset: preset)
    }

    /// Video da non riprovare con `preset` (vedi `Job.notWorthItIdentifiers`).
    public func notWorthItIdentifiers(preset: QualityPreset) -> Set<String> {
        Job.notWorthItIdentifiers(Array(jobs.values), preset: preset)
    }

    /// La copia verificata rispetta il preset (pavimento di qualità e soglie PSNR)?
    static func meets(_ j: Job, _ preset: QualityPreset) -> Bool {
        guard (j.copyVersion ?? 1) >= Job.currentCopyVersion else { return false }
        guard let q = j.quality, let mean = j.meanPSNR, let low = j.lowPSNR else { return false }
        let hdr = j.wasHDR ?? false
        return q >= QualityStart.floor(preset: preset, hdr: hdr) - 0.001
            && QualityTarget.forPreset(preset, hdr: hdr).isMet(by: QualityMeasurement(frames: 1, meanPSNR: mean + 0.5, lowPSNR: low + 0.5, minPSNR: low))
    }

    /// Più modifiche salvate insieme (es. esito di un'eliminazione): o tutte o nessuna.
    public func updateMany(_ ids: [String], _ change: (inout Job) -> Void) throws {
        var next = jobs
        for id in ids {
            guard var j = next[id] else { continue }
            change(&j); j.updatedAt = Date(); next[id] = j
        }
        try save(next)
        jobs = next
    }

    public func update(_ id: String, _ change: (inout Job) -> Void) throws {
        guard var j = jobs[id] else { return }
        change(&j)
        j.updatedAt = Date()
        var next = jobs
        next[id] = j
        try save(next)
        jobs = next
    }

    /// Passaggio atomico pending → running: un video non viene mai elaborato due volte in parallelo.
    public func claim(_ id: String) throws -> Bool {
        guard let j = jobs[id], j.state == .pending else { return false }
        try update(id) { $0.state = .running; $0.attempts += 1; $0.note = nil }
        return true
    }

    public func pending(batch: String? = nil) -> [Job] { all().filter { $0.state == .pending && (batch == nil || $0.batch == batch) } }
    public func verified(batch: String? = nil) -> [Job] { all().filter { $0.state == .verified && (batch == nil || $0.batch == batch) } }
    public func jobs(batch: String) -> [Job] { all().filter { $0.batch == batch } }

    /// Lotto da riprendere all'avvio, con le sue impostazioni salvate: video ancora in coda, oppure
    /// lavoro definitivo concluso ma con la pulizia mai eseguita (es. pausa all'ultimo istante).
    public func resumableBatch() -> PipelineSettings? {
        if let b = pending().last(where: { $0.batch != nil })?.batch, let s = batches[b] { return s }
        let waiting = batches.values.filter { s in
            !s.isTest && !s.cleanupDone && isBatchFinished(s.batch)
                && jobs.values.contains { $0.batch == s.batch && $0.state == .verified }
        }
        return waiting.first
    }

    /// La pulizia (eliminazione o raccolta) del lotto è stata eseguita.
    public func markCleanupDone(batch: String) {
        guard var s = batches[batch] else { return }
        s.cleanupDone = true
        var nb = batches; nb[batch] = s
        if (try? saveBatches(nb)) != nil { batches = nb }
    }

    /// Il lotto è concluso solo se ogni video è in uno stato finale (né in coda né in corso).
    public func isBatchFinished(_ batch: String) -> Bool {
        !jobs.values.contains { $0.batch == batch && ($0.state == .pending || $0.state == .running) }
    }

    private static func batchesURL(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("batches.json")
    }

    private func saveBatches(_ b: [String: PipelineSettings]) throws {
        if writesBlocked { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(b).write(to: Self.batchesURL(url), options: .atomic)
    }

    private func save(_ dict: [String: Job]) throws {
        if writesBlocked { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(Self.sorted(dict)).write(to: url, options: .atomic)
    }

    private static func sorted(_ d: [String: Job]) -> [Job] {
        d.values.sorted { ($0.updatedAt, $0.originalId) < ($1.updatedAt, $1.originalId) }
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
}
