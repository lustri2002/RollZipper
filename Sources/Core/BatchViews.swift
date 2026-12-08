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
    /// Ogni video del lotto è concluso: solo allora si possono eliminare o raccogliere gli originali.
    public var isComplete: Bool { total > 0 && done == total }
}

/// L'ultima prova locale, ricostruita dal registro: il lotto di prova con il video concluso più di recente
/// (anche senza copie riuscite, così i motivi dei saltati restano visibili). Le copie i cui file non sono
/// più nella cartella (che si svuota a ogni nuova prova) restano fuori.
public enum LastLocalTest {
    public static func jobs(in all: [Job], fileExists: (String) -> Bool) -> [Job] {
        func hasFiles(_ j: Job) -> Bool {
            guard let c = j.localCopyPath, let o = j.localOriginalPath else { return false }
            return fileExists(c) && fileExists(o)
        }
        let finished = all.filter { $0.isTest && $0.state.isFinished && $0.batch != nil }
        guard let batch = finished.max(by: { $0.updatedAt < $1.updatedAt })?.batch else { return [] }
        let kept = finished.filter { $0.batch == batch && ($0.state != .checkedLocally || hasFiles($0)) }
        // tutte le copie sparite (cartella svuotata a mano): non resta niente da confrontare
        if !kept.contains(where: { $0.state == .checkedLocally }),
           finished.contains(where: { $0.batch == batch && $0.state == .checkedLocally }) { return [] }
        return kept.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
}

/// Lotti definitivi raggruppati, il più recente prima: i video compressi in Foto e, a parte, quelli
/// non compressi con il motivo. Un lotto senza copie riuscite compare lo stesso.
public enum CompletedBatches {
    public static func groups(_ all: [Job]) -> [(batch: String, jobs: [Job], date: Date)] {
        let shown = all.filter { j in
            guard j.batch != nil else { return false }
            if j.state == .verified || j.state == .originalDeleted { return true }
            return !j.isTest && (j.state == .skipped || j.state == .failed)
        }
        var result: [(batch: String, jobs: [Job], date: Date)] = []
        for (batch, js) in Dictionary(grouping: shown, by: { $0.batch! }) {
            let compressed = js.filter { $0.state == .verified || $0.state == .originalDeleted }
            let newest: Date = js.map(\.updatedAt).max() ?? .distantPast
            result.append((batch: batch, jobs: compressed.sorted { $0.updatedAt > $1.updatedAt }, date: newest))
        }
        return result.sorted { $0.date > $1.date }
    }

    /// Video del lotto non compressi (saltati o falliti), per nome file: si mostrano con il motivo.
    public static func leftOut(_ all: [Job], batch: String) -> [Job] {
        all.filter { $0.batch == batch && ($0.state == .skipped || $0.state == .failed) }
            .sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
}
