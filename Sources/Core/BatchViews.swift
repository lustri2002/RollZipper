import Foundation

// Views over the registry used by the interface: no writes, no access to Photos.

extension JobState {
    /// The video will no longer be processed in this batch (compressed, skipped or failed).
    public var isFinished: Bool {
        switch self {
        case .verified, .originalDeleted, .skipped, .failed, .checkedLocally: return true
        case .pending, .running: return false
        }
    }

    /// Compressed and verified copy (in Photos or, in the local test run, in the folder).
    public var isCompressed: Bool { self == .verified || self == .originalDeleted || self == .checkedLocally }
}

extension Job {
    /// Photos video to show as the thumbnail: the copy when it is in Photos (after deletion the original
    /// is in "Recently Deleted" and Photos does not return it), otherwise the original.
    public var displayAssetId: String {
        if state == .verified || state == .originalDeleted, let n = newId { return n }
        return originalId
    }
}

/// Progress of a batch: it counts the local test run's videos too.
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
    /// Every video in the batch is finished: only then can the originals be deleted or collected.
    public var isComplete: Bool { total > 0 && done == total }
}

/// The last local test run, rebuilt from the registry: the test batch with the most recently finished video
/// (even without successful copies, so the skip reasons stay visible). Copies whose files are no longer in
/// the folder (which is emptied on every new test run) are left out.
public enum LastLocalTest {
    public static func jobs(in all: [Job], fileExists: (String) -> Bool) -> [Job] {
        func hasFiles(_ j: Job) -> Bool {
            guard let c = j.localCopyPath, let o = j.localOriginalPath else { return false }
            return fileExists(c) && fileExists(o)
        }
        let finished = all.filter { $0.isTest && $0.state.isFinished && $0.batch != nil }
        guard let batch = finished.max(by: { $0.updatedAt < $1.updatedAt })?.batch else { return [] }
        let kept = finished.filter { $0.batch == batch && ($0.state != .checkedLocally || hasFiles($0)) }
        // every copy is gone (folder emptied by hand): nothing left to compare
        if !kept.contains(where: { $0.state == .checkedLocally }),
           finished.contains(where: { $0.batch == batch && $0.state == .checkedLocally }) { return [] }
        return kept.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
}

/// Real batches grouped, the most recent first: the videos compressed in Photos and, separately, those
/// not compressed with the reason. A batch without successful copies shows up anyway.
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

    /// Batch videos not compressed (skipped or failed), by file name: shown with the reason.
    public static func leftOut(_ all: [Job], batch: String) -> [Job] {
        all.filter { $0.batch == batch && ($0.state == .skipped || $0.state == .failed) }
            .sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
}
