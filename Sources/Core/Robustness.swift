import Foundation

// MARK: - Budget disco (I11)

/// Spazio su disco condiviso tra i lavori in parallelo: ogni video prenota, prima del download, lo spazio
/// per l'originale scaricato e per la copia (al massimo quanto l'originale), più un margine fisso per il
/// sistema. Se lo spazio non basta si aspetta che un altro lavoro liberi il suo; se nessuno ha prenotato,
/// il video fallisce con un messaggio chiaro invece di riempire il disco.
public actor DiskBudget {
    public let volume: URL
    public let margin: Int64
    private var reserved: Int64 = 0
    private let available: @Sendable (URL) -> Int64?

    public init(volume: URL, margin: Int64 = 2_000_000_000,
                available: @escaping @Sendable (URL) -> Int64? = DiskBudget.freeSpace) {
        self.volume = volume
        self.margin = margin
        self.available = available
    }

    /// Spazio da prenotare per un originale di `bytes`: originale + copia.
    public static func need(forOriginal bytes: Int64) -> Int64 { max(bytes, 1) * 2 }

    @Sendable public static func freeSpace(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        let v = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }

    /// Prenota `bytes`. Attende finché un altro lavoro libera spazio; lancia `PipelineError.noDiskSpace`
    /// se lo spazio manca e nessun altro lavoro ne ha prenotato (aspettare non servirebbe).
    public func reserve(_ bytes: Int64, pollNanoseconds: UInt64 = 2_000_000_000,
                        isCancelled: @Sendable () async -> Bool = { false }) async throws {
        while true {
            // spazio sconosciuto: si procede senza budget invece di bloccare tutto
            guard let free = available(volume) else { reserved += bytes; return }
            if free - reserved - margin >= bytes { reserved += bytes; return }
            if reserved == 0 { throw PipelineError.noDiskSpace(bytes + margin - free) }
            if await isCancelled() { throw CancellationError() }
            try await Task.sleep(nanoseconds: pollNanoseconds)
        }
    }

    public func release(_ bytes: Int64) { reserved = max(0, reserved - bytes) }

    public var reservedBytes: Int64 { reserved }
}

// MARK: - Importazioni in corso (I2)

/// Diario delle importazioni: l'id della copia si annota **dentro** la richiesta a Foto, prima del commit,
/// con una scrittura sincrona su file. Se l'app si chiude (o il registro non si salva) tra il commit in Foto
/// e l'aggiornamento del registro, alla scansione successiva la copia viene ricollegata al suo lavoro e
/// non resta un duplicato sconosciuto nella libreria.
public struct ImportJournal: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var originalId: String
        public var newId: String
        public var newBytes: Int64
        public var wasHDR: Bool
        public var quality: Double
        public var meanPSNR: Double
        public var lowPSNR: Double
        public var testCopy: Bool
        public var copyVersion: Int?
        public var date: Date

        public init(originalId: String, newId: String, newBytes: Int64, wasHDR: Bool, quality: Double,
                    meanPSNR: Double, lowPSNR: Double, testCopy: Bool,
                    copyVersion: Int? = Job.currentCopyVersion, date: Date = Date()) {
            self.originalId = originalId; self.newId = newId; self.newBytes = newBytes; self.wasHDR = wasHDR
            self.quality = quality; self.meanPSNR = meanPSNR; self.lowPSNR = lowPSNR
            self.testCopy = testCopy; self.copyVersion = copyVersion; self.date = date
        }
    }

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Accanto al registro dei lavori.
    public init(storeURL: URL) {
        directory = storeURL.deletingLastPathComponent().appendingPathComponent("importazioni-in-corso", isDirectory: true)
    }

    private func file(_ originalId: String) -> URL {
        let safe = originalId.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent(safe + ".json")
    }

    /// Sincrona: si chiama dentro il blocco di `performChanges`.
    public func record(_ e: Entry) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try enc.encode(e).write(to: file(e.originalId), options: .atomic)
    }

    public func remove(_ originalId: String) {
        try? FileManager.default.removeItem(at: file(originalId))
    }

    public func entries() -> [Entry] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(Entry.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date < $1.date }
    }
}

extension JobStore {
    /// Ricollega le copie annotate nel diario e assenti dal registro. `exists` dice se un asset è in Foto.
    /// Una voce la cui copia non esiste (commit non avvenuto) si scarta. Restituisce le copie ricollegate.
    @discardableResult
    public func recoverImports(_ journal: ImportJournal, exists: @Sendable (String) -> Bool) -> Int {
        var recovered = 0
        for e in journal.entries() {
            guard let j = job(e.originalId) else { journal.remove(e.originalId); continue }
            if j.newId == e.newId || (j.archivedCopyIds ?? []).contains(e.newId) { journal.remove(e.originalId); continue }
            guard exists(e.newId) else { journal.remove(e.originalId); continue }
            do {
                try update(e.originalId) {
                    // una copia già collegata (diversa) non si perde: va tra quelle archiviate
                    if let old = $0.newId, old != e.newId { $0.archivedCopyIds = ($0.archivedCopyIds ?? []) + [old] }
                    $0.newId = e.newId; $0.newBytes = e.newBytes; $0.wasHDR = e.wasHDR
                    $0.quality = e.quality; $0.meanPSNR = e.meanPSNR; $0.lowPSNR = e.lowPSNR
                    $0.testCopy = e.testCopy
                    $0.copyVersion = e.copyVersion
                    // non verificata: torna in coda, la ripresa la riverifica invece di ricodificare
                    if $0.state != .verified && $0.state != .originalDeleted {
                        $0.state = .pending; $0.note = "copia ritrovata dopo un'interruzione: da riverificare"
                    }
                }
                journal.remove(e.originalId)
                recovered += 1
            } catch { /* registro non scrivibile: la voce resta per la prossima volta */ }
        }
        return recovered
    }
}
