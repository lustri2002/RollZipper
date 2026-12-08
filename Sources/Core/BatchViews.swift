import Foundation

// Viste sul registro usate dall'interfaccia: nessuna scrittura, nessun accesso a Foto.

extension JobState {
    /// Il video non verrà più elaborato in questo lotto (compresso, saltato o fallito).
    public var isFinished: Bool {
        switch self {
        case .verified, .originalDeleted, .skipped, .failed, .checkedLocally: return true
        case .pending, .running: return false
        }
    }

    /// Copia compressa e verificata (in Foto o, nella prova locale, nella cartella).
    public var isCompressed: Bool { self == .verified || self == .originalDeleted || self == .checkedLocally }
}

extension Job {
    /// Video di Foto da mostrare come miniatura: la copia quando è in Foto (dopo l'eliminazione l'originale
    /// è in "Eliminati di recente" e Foto non lo restituisce), altrimenti l'originale.
    public var displayAssetId: String {
        if state == .verified || state == .originalDeleted, let n = newId { return n }
        return originalId
    }
}

/// Avanzamento di un lotto: conta anche i video della prova locale.
public struct BatchProgress: Equatable {
    public let total: Int
    public let done: Int
    public let compressed: Int
    public let skipped: Int
    public let failed: Int
    public let savedBytes: Int64

    public init(jobs: [Job]) {
        total = jobs.count
        done = jobs.filter(\.state.isFinished).count
        compressed = jobs.filter(\.state.isCompressed).count
        skipped = jobs.filter { $0.state == .skipped }.count
        failed = jobs.filter { $0.state == .failed }.count
        savedBytes = jobs.reduce(0) { $0 + $1.savedBytes }
    }

    public var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
}

/// L'ultima prova locale, ricostruita dal registro: il lotto dell'ultima copia ancora presente nella
/// cartella della prova (che si svuota a ogni nuova prova).
public enum LastLocalTest {
    public static func jobs(in all: [Job], fileExists: (String) -> Bool) -> [Job] {
        func hasFiles(_ j: Job) -> Bool {
            guard let c = j.localCopyPath, let o = j.localOriginalPath else { return false }
            return fileExists(c) && fileExists(o)
        }
        let kept = all.filter { $0.state == .checkedLocally && hasFiles($0) }
        guard let batch = kept.max(by: { $0.updatedAt < $1.updatedAt })?.batch else { return [] }
        return all
            .filter { $0.batch == batch && ($0.state != .checkedLocally || hasFiles($0)) }
            .sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
}

/// Video compressi in Foto raggruppati per lotto, il più recente prima.
public enum CompletedBatches {
    public static func groups(_ all: [Job]) -> [(batch: String, jobs: [Job])] {
        let done = all.filter { ($0.state == .verified || $0.state == .originalDeleted) && $0.batch != nil }
        return Dictionary(grouping: done, by: { $0.batch! })
            .map { (batch: $0.key, jobs: $0.value.sorted { $0.updatedAt > $1.updatedAt }) }
            .sorted { ($0.jobs.first?.updatedAt ?? .distantPast) > ($1.jobs.first?.updatedAt ?? .distantPast) }
    }

    /// Video del lotto non compressi (saltati o falliti), per nome file: si mostrano con il motivo.
    public static func leftOut(_ all: [Job], batch: String) -> [Job] {
        all.filter { $0.batch == batch && ($0.state == .skipped || $0.state == .failed) }
            .sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
}
