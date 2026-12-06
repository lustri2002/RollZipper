import Foundation
import Photos
import SwiftUI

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
    @Published var candidates: [VideoCandidate] = []
    @Published var summary: LibrarySummary?
    @Published var settings = PipelineSettings()
    @Published var live: [String: LiveItem] = [:]
    @Published var jobs: [Job] = []
    @Published var message: String?
    @Published var lastDeletedCount: Int?
    /// Lotto del lavoro corrente: avanzamento, pulizia e ripresa agiscono solo su questo.
    @Published var currentBatch: String?
    /// Lavoro interrotto trovato all'avvio (pausa, chiusura o crash), con le sue impostazioni salvate.
    @Published var resumable: PipelineSettings?
    /// Pausa chiesta prima che la pipeline esistesse: applicata appena parte.
    private var pauseRequested = false
    private var scanning = false

    let store = JobStore(url: JobStore.defaultURL())
    private var pipeline: CompressionPipeline?
    static let testAlbum = OriginalsCleaner.testAlbumTitle

    init() {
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

    func scan() async {
        guard !scanning else { return }
        if case .running = phase { return }
        scanning = true
        defer { scanning = false }
        phase = .scanning(0)
        await OriginalsCleaner.reconcile(store: store)
        let produced = await store.producedIdentifiers()
        let result = await Task.detached(priority: .userInitiated) { [weak self] in
            LibraryScanner.scan(processedIdentifiers: produced) { i, n in
                Task { @MainActor in self?.phase = .scanning(n > 0 ? Double(i) / Double(n) : 0) }
            }
        }.value
        candidates = result
        summary = LibrarySummary(result)
        await refreshJobs()
        if let e = await store.loadError { message = e }
        resumable = await store.resumableBatch()
        phase = .ready
        // sviluppo: `--autotest` avvia la prova dopo la prima analisi (solo album di prova, nessuna eliminazione)
        if CommandLine.arguments.contains("--autotest"), !autotestStarted {
            autotestStarted = true
            await startTest()
        }
    }
    private var autotestStarted = false

    var eligible: [VideoCandidate] { candidates.filter(\.isEligible) }
    var topVideos: [VideoCandidate] { Array(eligible.sorted { $0.fileSize > $1.fileSize }.prefix(15)) }
    var testSet: [VideoCandidate] { LibraryScanner.pickTestSet(candidates) }

    // MARK: - compressione

    func startTest() async {
        guard phase == .ready else { return }
        let set = testSet
        guard !set.isEmpty else { message = "Nessun video adatto alla prova."; return }
        await start(set, isTest: true)
    }

    func startAll() async {
        guard phase == .ready else { return }
        await start(eligible, isTest: false)
    }

    /// Riprende il lavoro interrotto **con le impostazioni salvate del suo lotto**
    /// (preset, modalità di eliminazione, prova o definitivo), non con quelle a schermo.
    func resume() async {
        guard phase == .ready || isPaused else { return }
        let previous = phase
        phase = .running(isTest: false)   // prenota prima del primo await: un secondo clic non fa nulla
        var s: PipelineSettings?
        if let r = resumable { s = r }
        else if let b = currentBatch { s = await store.settings(batch: b) }
        guard let s else { message = "Impostazioni del lavoro interrotto non trovate."; phase = previous; return }
        resumable = nil
        await run(s)
    }

    private var isPaused: Bool { if case .paused = phase { return true } else { return false } }

    private func start(_ items: [VideoCandidate], isTest: Bool) async {
        // la fase cambia prima del primo await: un secondo clic non avvia un secondo lavoro
        phase = .running(isTest: isTest)
        pauseRequested = false
        var s = settings
        s.batch = UUID().uuidString
        s.testAlbumTitle = isTest ? Self.testAlbum : nil
        do {
            try await store.enqueue(items.map { ($0.localIdentifier, $0.filename, $0.fileSize) }, batch: s.batch, settings: s)
        } catch {
            message = "Registro non scrivibile: \(error.localizedDescription)"
            phase = .ready
            return
        }
        resumable = nil
        await run(s)
    }

    private func run(_ s: PipelineSettings) async {
        let isTest = s.testAlbumTitle != nil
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
        // eliminazione automatica: un'unica conferma di sistema per tutto il lotto (RF-15)
        if !isTest, s.deleteMode == .automatic, !jobs.filter({ $0.batch == batch && $0.state == .verified }).isEmpty {
            await deleteOriginals(batch: batch)
        } else if !isTest, s.deleteMode == .manualReview {
            await collectOriginals(batch: batch)
        }
    }

    func pause() async {
        pauseRequested = true
        await pipeline?.cancel()
        message = "Pausa: i video in corso vengono completati, poi il lavoro si ferma. Puoi riprendere quando vuoi, anche dopo aver chiuso l'app."
    }

    private func handle(_ ev: PipelineEvent) {
        switch ev {
        case .started(let j):
            live[j.originalId] = LiveItem(id: j.originalId, filename: j.filename, step: "In avvio", progress: 0)
        case .step(let id, let s):
            live[id]?.step = s; live[id]?.progress = 0
        case .progress(let id, let p):
            live[id]?.progress = p
        case .finished(let j):
            live[j.originalId] = nil
            if let i = jobs.firstIndex(where: { $0.originalId == j.originalId }) { jobs[i] = j } else { jobs.append(j) }
        }
    }

    func refreshJobs() async { jobs = await store.all() }

    // MARK: - pulizia

    /// Lavori del lotto corrente.
    var batchJobs: [Job] { jobs.filter { $0.batch != nil && $0.batch == currentBatch } }
    var verifiedJobs: [Job] { batchJobs.filter { $0.state == .verified } }
    /// Spazio già liberato (originali eliminati) e risparmio ancora potenziale (copie verificate).
    var freedBytes: Int64 { batchJobs.filter { $0.state == .originalDeleted }.reduce(0) { $0 + $1.savedBytes } }
    var potentialBytes: Int64 { batchJobs.filter { $0.state == .verified }.reduce(0) { $0 + $1.savedBytes } }

    func deleteOriginals(batch explicit: String? = nil) async {
        guard let batch = explicit ?? currentBatch else { return }
        do {
            lastDeletedCount = try await OriginalsCleaner.deleteVerifiedOriginals(store: store, batch: batch)
        } catch {
            message = "Eliminazione non completata: \(error.localizedDescription)"
        }
        await refreshJobs()
    }

    func collectOriginals(batch explicit: String? = nil) async {
        guard let batch = explicit ?? currentBatch else { return }
        do {
            let n = try await OriginalsCleaner.collectForReview(store: store, batch: batch)
            message = "\(n) originali raccolti nell'album \"\(OriginalsCleaner.reviewAlbumTitle)\"."
            await refreshJobs()
        } catch {
            message = "Album non creato: \(error.localizedDescription)"
        }
    }
}

extension Int64 {
    var bytes: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
