import AppKit
import Foundation
import Photos
import SwiftUI

/// Voce selezionata nella barra laterale: decide solo cosa si guarda, non cosa è possibile (lo decide `phase`).
enum SidebarSection: Hashable, CaseIterable {
    case overview, toCompress, excluded, test, running, completed, review
}

/// Stato dell'app e orchestrazione dei passi del flusso (SPEC §5).
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case needsPermission
        case denied
        case scanning(Double)
        case ready
        case running(isTest: Bool)
        case paused(isTest: Bool)
        case finished(isTest: Bool)
    }

    struct LiveItem: Identifiable, Equatable {
        let id: String
        var filename: String
        var step: String
        var progress: Double
    }

    @Published var phase: Phase = .needsPermission
    @Published var candidates: [VideoCandidate] = [] { didSet { indexCandidates() } }
    @Published var summary: LibrarySummary?
    @Published var settings = PipelineSettings() {
        didSet { if oldValue.preset != settings.preset { applyRememberedSkips() } }
    }
    @Published var live: [String: LiveItem] = [:]
    @Published var jobs: [Job] = [] {
        didSet { updateOriginalsToRecover(); updateLastTest(); updateBatchCache(); updateCompleted(); applyRememberedSkips() }
    }
    @Published var section: SidebarSection = .overview
    /// Video dell'ultima prova locale i cui file sono ancora nella cartella (saltati e falliti compresi).
    @Published private(set) var lastTestJobs: [Job] = []
    /// Originali nell'album da rivedere, contati alla fine di ogni analisi.
    @Published private(set) var reviewAlbumCount = 0
    /// L'ultimo controllo dell'album da rivedere non è riuscito: finché un'analisi non riesce,
    /// la sezione non invita a eliminarne i video.
    @Published private(set) var reviewAlbumCheckFailed = false
    /// Indici sui video della libreria, ricalcolati solo quando cambia l'analisi (non a ogni disegno).
    private(set) var candidatesById: [String: VideoCandidate] = [:]
    private(set) var eligibleBySize: [VideoCandidate] = []
    private(set) var eligibleByDate: [VideoCandidate] = []
    private(set) var excludedByReason: [(reason: SkipReason, videos: [VideoCandidate])] = []
    @Published var message: String?
    @Published var lastDeletedCount: Int?
    /// Lotto del lavoro corrente: avanzamento, pulizia e ripresa agiscono solo su questo.
    @Published var currentBatch: String? { didSet { updateBatchCache() } }
    /// Lavoro interrotto trovato all'avvio (pausa, chiusura o crash), con le sue impostazioni salvate.
    @Published var resumable: PipelineSettings?
    /// Pausa chiesta prima che la pipeline esistesse: applicata appena parte.
    private var pauseRequested = false
    private var scanning = false

    let store = JobStore(url: JobStore.defaultURL())
    private var pipeline: CompressionPipeline?
    static let testAlbum = OriginalsCleaner.testAlbumTitle
    static var testAlbumDisplayTitle: String { OriginalsCleaner.displayTitle(testAlbum) }
    /// Beta: la prova non importa nulla in Foto (e quindi in iCloud). Copie e originali restano nella
    /// cartella della prova, svuotata a ogni nuova prova, per confrontarli.
    static let localTests = true
    static var localTestFolder: URL { CompressionPipeline.localTestFolder }
    /// Cartella dei risultati mostrati nella sezione Prova: quella dove sono davvero le copie dell'ultima prova.
    var lastTestFolder: URL {
        lastTestJobs.lazy.compactMap(\.localCopyPath).first.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
            ?? Self.localTestFolder
    }

    /// Nuova versione disponibile su GitHub (controllo all'avvio, disattivabile).
    @Published var update: (version: String, url: URL)?

    init() {
        Task { @MainActor [weak self] in self?.update = await UpdateChecker.latest() }
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: phase = .scanning(0)
        case .notDetermined: phase = .needsPermission
        default: phase = .denied
        }
    }

    // MARK: - permessi e analisi

    func requestAccess() async {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        phase = s == .authorized ? .scanning(0) : .denied
        if s == .authorized { await scan() }
    }

    /// Pulizia in corso: niente scansione (e quindi niente `reconcile`) finché non finisce.
    @Published private(set) var cleaning = false

    func scan() async {
        guard !scanning, !cleaning else { return }
        if case .running = phase { return }
        scanning = true
        defer { scanning = false }
        phase = .scanning(0)
        await LegacyName.renameAlbums()
        await OriginalsCleaner.reconcile(store: store)
        reviewAlbumCheckFailed = await !OriginalsCleaner.sanitizeReviewAlbum(store: store)
        if reviewAlbumCheckFailed {
            message = String(localized: "Non è stato possibile ricontrollare l'album \"\(OriginalsCleaner.reviewAlbumDisplayTitle)\": non eliminarne i video finché un'altra analisi non riesce.")
        }
        let produced = await store.producedIdentifiers()
        let result = await Task.detached(priority: .userInitiated) { [weak self] in
            LibraryScanner.scan(processedIdentifiers: produced) { i, n in
                Task { @MainActor in self?.phase = .scanning(n > 0 ? Double(i) / Double(n) : 0) }
            }
        }.value
        appliedSkips = Job.rememberedSkips(jobs, preset: settings.preset)
        candidates = LibraryScanner.applyRememberedSkips(result, skips: appliedSkips)
        summary = LibrarySummary(candidates)
        await refreshJobs()
        if let e = await store.loadError { message = e }
        resumable = await store.resumableBatch()
        reviewAlbumCount = OriginalsCleaner.reviewAlbumCount()
        phase = .ready
        if section == .running, !isWorking { section = .overview }
        // sviluppo: `--autotest` avvia la prova dopo la prima analisi (nessuna eliminazione)
        if CommandLine.arguments.contains("--autotest"), !autotestStarted {
            autotestStarted = true
            await startTest()
        }
    }
    private var autotestStarted = false

    /// Video già provati e scartati (risparmio insufficiente, metadati non standard): escono da quelli da
    /// comprimere; quelli senza risparmio sufficiente vi tornano con un preset che comprime di più. Subito (dal registro in memoria), senza rifare l'analisi della libreria:
    /// una prova avviata dopo il cambio di preset usa già la lista giusta.
    func applyRememberedSkips() {
        guard summary != nil else { return }
        let skips = Job.rememberedSkips(jobs, preset: settings.preset)
        // a ogni video concluso cambia il registro, quasi mai gli esclusi: niente giro sulla libreria
        guard skips != appliedSkips else { return }
        appliedSkips = skips
        let next = LibraryScanner.applyRememberedSkips(candidates, skips: skips)
        guard next != candidates else { return }
        candidates = next
        summary = LibrarySummary(next)
    }

    /// Esclusi dal registro (risparmio insufficiente, metadati non standard) applicati ai candidati attuali.
    private var appliedSkips: [String: SkipReason] = [:]

    var eligible: [VideoCandidate] { candidates.filter(\.isEligible) }
    var topVideos: [VideoCandidate] { Array(eligibleBySize.prefix(15)) }

    // MARK: - stato della finestra

    /// Prima analisi all'avvio: si mostra a tutta finestra. Le successive avvengono dentro la finestra.
    var isFirstScan: Bool { if case .scanning = phase { return summary == nil } else { return false } }
    /// Avanzamento di un'analisi dentro la finestra (nil se non ce n'è una).
    var inlineScanProgress: Double? {
        if case .scanning(let p) = phase, summary != nil { return p } else { return nil }
    }
    var isWorking: Bool {
        switch phase { case .running, .paused: return true; default: return false }
    }
    var isRunning: Bool { if case .running = phase { return true } else { return false } }
    var canStart: Bool { phase == .ready && !cleaning }
    /// "Rianalizza": fuori da un lavoro in corso e da un'analisi.
    var canRescan: Bool {
        guard !cleaning else { return false }
        switch phase { case .ready, .paused, .finished: return true; default: return false }
    }
    /// Lotto corrente ordinato per nome e suo avanzamento: ricalcolati quando cambia il registro,
    /// non a ogni aggiornamento d'avanzamento (che arriva a ogni fotogramma codificato).
    private(set) var progress = BatchProgress(jobs: [])
    private(set) var sortedBatchJobs: [Job] = []

    private func updateBatchCache() {
        let b = batchJobs
        progress = BatchProgress(jobs: b)
        sortedBatchJobs = b.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
    /// Completati: gruppi e non compressi ricalcolati quando cambia il registro, non a ogni ridisegno
    /// (durante un lavoro la finestra si ridisegna a ogni punto percentuale di ogni video).
    private(set) var completedGroups: [(batch: String, jobs: [Job], date: Date)] = []
    private(set) var leftOutByBatch: [String: [Job]] = [:]

    private func updateCompleted() {
        completedGroups = CompletedBatches.groups(jobs)
        leftOutByBatch = Dictionary(uniqueKeysWithValues: completedGroups.map { ($0.batch, CompletedBatches.leftOut(jobs, batch: $0.batch)) })
    }

    /// Il lotto corrente è concluso (nessun video da elaborare): solo allora si eliminano o raccolgono gli originali.
    var currentBatchIsComplete: Bool { progress.isComplete }

    private func indexCandidates() {
        candidatesById = Dictionary(candidates.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        eligibleBySize = candidates.filter(\.isEligible).sorted { $0.fileSize > $1.fileSize }
        eligibleByDate = eligibleBySize.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        excludedByReason = Dictionary(grouping: candidates.filter { $0.skipReason != nil }, by: { $0.skipReason! })
            .map { (reason: $0.key, videos: $0.value.sorted { $0.fileSize > $1.fileSize }) }
            .sorted { $0.videos.count > $1.videos.count }
    }

    private func updateLastTest() {
        lastTestJobs = LastLocalTest.jobs(in: jobs, fileExists: { FileManager.default.fileExists(atPath: $0) })
    }
    /// La prova sceglie solo video non ancora compressi: quelli già verificati (anche in una prova
    /// precedente) o in corso non entrerebbero nel lotto, che resterebbe vuoto.
    var testSet: [VideoCandidate] {
        let done = Set(jobs.filter { [.verified, .originalDeleted, .running, .checkedLocally].contains($0.state) }.map(\.originalId))
        let open = candidates.filter { !done.contains($0.localIdentifier) }
        // sviluppo: `--prova-ampia N` sceglie N video brevi e vari invece dei 5 rappresentativi
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--prova-ampia") {
            let n = args.indices.contains(i + 1) ? Int(args[i + 1]) ?? 40 : 40
            return LibraryScanner.pickVariedSet(open, count: n)
        }
        return LibraryScanner.pickTestSet(open)
    }

    // MARK: - compressione

    func startTest() async {
        guard phase == .ready, !cleaning else { return }
        let set = testSet
        guard !set.isEmpty else { message = String(localized: "Nessun video adatto alla prova."); return }
        await start(set, isTest: true)
    }

    func startAll() async {
        guard phase == .ready, !cleaning else { return }
        await start(eligible, isTest: false)
    }

    /// Riprende il lavoro interrotto **con le impostazioni salvate del suo lotto**
    /// (preset, modalità di eliminazione, prova o definitivo), non con quelle a schermo.
    func resume() async {
        guard phase == .ready || isPaused, !cleaning else { return }
        let previous = phase
        phase = .running(isTest: false)   // prenota prima del primo await: un secondo clic non fa nulla
        section = .running
        var s: PipelineSettings?
        if let r = resumable { s = r }
        else if let b = currentBatch { s = await store.settings(batch: b) }
        guard let s else {
            message = String(localized: "Impostazioni del lavoro interrotto non trovate."); phase = previous
            if !isWorking { section = .overview }
            return
        }
        resumable = nil
        await run(s)
    }

    private func isComplete(_ batch: String) -> Bool { BatchProgress(jobs: jobs.filter { $0.batch == batch }).isComplete }

    private var isPaused: Bool { if case .paused = phase { return true } else { return false } }

    private func start(_ items: [VideoCandidate], isTest: Bool) async {
        // la fase cambia prima del primo await: un secondo clic non avvia un secondo lavoro
        phase = .running(isTest: isTest)
        section = .running
        pauseRequested = false
        // la cartella della prova si controlla prima di registrare il lotto: una cartella dell'utente con lo
        // stesso nome non si svuota, e la prova non parte
        if isTest && Self.localTests {
            do { try CompressionPipeline.checkNewLocalTestFolder() } catch {
                message = error.localizedDescription
                phase = .ready
                section = .overview
                return
            }
        }
        var s = settings
        s.batch = UUID().uuidString
        s.testAlbumTitle = isTest && !Self.localTests ? Self.testAlbum : nil
        s.localTestFolder = isTest && Self.localTests ? CompressionPipeline.currentLanguageTestFolder.path : nil
        do {
            try await store.enqueue(items.map { ($0.localIdentifier, $0.filename, $0.fileSize) }, batch: s.batch, settings: s)
        } catch {
            message = String(localized: "Registro non scrivibile: \(error.localizedDescription)")
            phase = .ready
            section = .overview
            return
        }
        resumable = nil
        // nessun video entrato nel lotto (tutti già compressi o in corso): niente "completato" a vuoto
        if await store.jobs(batch: s.batch).isEmpty {
            message = isTest ? String(localized: "Tutti i video scelti per la prova sono già stati compressi.")
                : String(localized: "Nessun video da comprimere: sono già tutti compressi.")
            phase = .ready
            section = .overview
            return
        }
        // nuova prova locale: si svuota la cartella, così resta solo l'ultima prova
        if s.localTestFolder != nil {
            do { _ = try CompressionPipeline.newLocalTestFolder() }
            catch {
                // senza la cartella la prova non parte: i video restano in coda, «Riprendi» li riprova
                message = String(localized: "Impossibile svuotare la cartella della prova: \(error.localizedDescription)")
                resumable = await store.resumableBatch()
                phase = .ready
                section = .overview
                return
            }
        }
        await run(s)
    }

    private func run(_ s: PipelineSettings) async {
        let isTest = s.isTest
        let batch = s.batch          // il lotto di questa esecuzione: la pulizia usa questo, non `currentBatch`
        phase = .running(isTest: isTest)
        currentBatch = batch
        lastDeletedCount = nil
        live = [:]
        await refreshJobs()
        let p = CompressionPipeline(store: store, settings: s) { [weak self] ev in
            Task { @MainActor in self?.handle(ev) }
        }
        pipeline = p
        if pauseRequested { await p.cancel() }
        let completed = await p.run()
        pipeline = nil
        await refreshJobs()
        live = [:]
        // una pausa chiesta anche all'ultimo momento impedisce la pulizia
        let paused = pauseRequested
        pauseRequested = false
        guard completed, !paused else {
            phase = .paused(isTest: isTest)
            return
        }
        phase = .finished(isTest: isTest)
        // si guarda il risultato già durante la conferma di eliminazione (non "In corso" a lavoro finito)
        section = isTest ? .test : .completed
        // eliminazione automatica: un'unica conferma di sistema per tutto il lotto (RF-15)
        if !isTest, s.deleteMode == .automatic, !jobs.filter({ $0.batch == batch && $0.state == .verified }).isEmpty {
            await deleteOriginals(batch: batch)
        } else if !isTest, s.deleteMode == .manualReview {
            await collectOriginals(batch: batch)
        }
        // dopo l'eliminazione (o la raccolta) si aggiorna l'analisi della libreria
        await scan()
    }

    func pause() async {
        pauseRequested = true
        await pipeline?.cancel()
        message = String(localized: "Pausa: i video in corso vengono completati, poi il lavoro si ferma. Puoi riprendere quando vuoi, anche dopo aver chiuso l'app.")
    }

    private func handle(_ ev: PipelineEvent) {
        switch ev {
        case .started(let j):
            live[j.originalId] = LiveItem(id: j.originalId, filename: j.filename, step: String(localized: "In avvio"), progress: 0)
        case .step(let id, let s):
            live[id]?.step = s; live[id]?.progress = 0
        case .progress(let id, let p):
            // al massimo un ridisegno per punto percentuale: l'evento arriva a ogni fotogramma
            if let old = live[id]?.progress, abs(p - old) < 0.01, p < 1 { return }
            live[id]?.progress = p
        case .finished(let j):
            live[j.originalId] = nil
            if let i = jobs.firstIndex(where: { $0.originalId == j.originalId }) { jobs[i] = j } else { jobs.append(j) }
        }
    }

    func refreshJobs() async { jobs = await store.all() }

    /// Rapporto anonimo del lotto corrente (o di tutto il registro) negli appunti, per una issue GitHub.
    func copyDiagnostics() async {
        if jobs.isEmpty { await refreshJobs() }
        let list = batchJobs.isEmpty ? jobs : batchJobs
        let excluded = (summary?.skipped ?? [:]).reduce(into: [String: Int]()) { $0[$1.key.rawValue, default: 0] += $1.value }
        let report = DiagnosticReport.make(jobs: list, appVersion: AppInfo.version, excluded: excluded)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        message = String(localized: "Rapporto diagnostico copiato: non contiene nomi di file, date, luoghi né identificativi. Incollalo nella segnalazione su GitHub.")
    }

    // MARK: - pulizia

    /// Lavori del lotto corrente.
    var batchJobs: [Job] { jobs.filter { $0.batch != nil && $0.batch == currentBatch } }
    var verifiedJobs: [Job] { batchJobs.filter { $0.state == .verified } }
    /// Originali in "Eliminati di recente" senza una copia compressa in libreria, in qualunque lotto:
    /// vanno recuperati, quindi "Eliminati di recente" non va svuotato. Un originale già ripristinato non conta.
    /// Ricalcolato a ogni aggiornamento del registro, con un'unica interrogazione a Foto.
    @Published private(set) var originalsToRecover: [Job] = []

    private func updateOriginalsToRecover() {
        let recent = Date().addingTimeInterval(-30 * 86_400)
        let candidates = jobs.filter {
            ($0.state == .failed && $0.note == Job.lostCopyNote) || $0.deletionRequested == true
                || ($0.state == .originalDeleted && $0.updatedAt > recent)
        }
        guard !candidates.isEmpty else { originalsToRecover = []; return }
        let ids = candidates.flatMap { [$0.originalId] + ($0.newId.map { [$0] } ?? []) }
        var present = Set<String>()
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: LibraryWriter.includingHidden)
            .enumerateObjects { a, _, _ in present.insert(a.localIdentifier) }
        originalsToRecover = candidates.filter { j in
            let copyPresent = j.newId.map(present.contains) ?? false
            let lost = (j.state == .failed && j.note == Job.lostCopyNote) || !copyPresent
            return lost && !present.contains(j.originalId)
        }
    }

    /// Spazio già liberato (originali eliminati) e risparmio ancora potenziale (copie verificate).
    var freedBytes: Int64 { batchJobs.filter { $0.state == .originalDeleted }.reduce(0) { $0 + $1.savedBytes } }
    var potentialBytes: Int64 { batchJobs.filter { $0.state == .verified || $0.state == .checkedLocally }.reduce(0) { $0 + $1.savedBytes } }

    func deleteOriginals(batch explicit: String? = nil) async {
        // mai durante un'analisi: `reconcile` riscriverebbe gli stati che l'eliminazione sta impostando;
        // mai su un lotto in pausa (dopo "Pausa" e "Rianalizza" l'app torna pronta con il lotto a metà)
        guard let batch = explicit ?? currentBatch, !cleaning, !scanning, isComplete(batch) else { return }
        cleaning = true
        defer { cleaning = false }
        do {
            lastDeletedCount = try await OriginalsCleaner.deleteVerifiedOriginals(store: store, batch: batch)
        } catch {
            message = String(localized: "Eliminazione non completata: \(error.localizedDescription)")
        }
        await refreshJobs()
    }

    func collectOriginals(batch explicit: String? = nil) async {
        guard let batch = explicit ?? currentBatch, !cleaning, !scanning, isComplete(batch) else { return }
        cleaning = true
        defer { cleaning = false }
        do {
            let n = try await OriginalsCleaner.collectForReview(store: store, batch: batch)
            message = String(localized: "\(n) originali raccolti nell'album \"\(OriginalsCleaner.reviewAlbumDisplayTitle)\".")
            await refreshJobs()
        } catch {
            message = String(localized: "Album non creato: \(error.localizedDescription)")
        }
    }
}

extension Int64 {
    var bytes: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
