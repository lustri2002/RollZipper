import Foundation

// MARK: - Disk budget (I11)

/// Disk space shared by jobs running in parallel: before the download, every video reserves space
/// for the downloaded original and for the copy (at most as large as the original), plus a fixed margin for the
/// system. If the space is not enough it waits for another job to free its own; if nobody has reserved any,
/// the video fails with a clear message instead of filling the disk.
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

    /// Space to reserve for an original of `bytes`: original + copy.
    public static func need(forOriginal bytes: Int64) -> Int64 { max(bytes, 1) * 2 }

    @Sendable public static func freeSpace(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        let v = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }

    /// Reserves `bytes`. Waits until another job frees space; throws `PipelineError.noDiskSpace`
    /// if space is missing and no other job has reserved any (waiting would not help).
    public func reserve(_ bytes: Int64, pollNanoseconds: UInt64 = 2_000_000_000,
                        isCancelled: @Sendable () async -> Bool = { false }) async throws {
        while true {
            // unknown space: go ahead without a budget instead of blocking everything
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

/// Import journal: the copy's id is noted **inside** the Photos request, before the commit,
/// with a synchronous file write. If the app quits (or the registry is not saved) between the commit in Photos
/// and the registry update, at the next scan the copy is reattached to its job and
/// no unknown duplicate is left in the library.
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

    /// Next to the job registry.
    public init(storeURL: URL) {
        directory = storeURL.deletingLastPathComponent().appendingPathComponent("importazioni-in-corso", isDirectory: true)
    }

    private func file(_ originalId: String) -> URL {
        let safe = originalId.replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent(safe + ".json")
    }

    /// Synchronous: called inside the `performChanges` block.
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
    /// Reattaches the copies noted in the journal and missing from the registry. `exists` tells whether an asset is in Photos.
    /// An entry whose copy does not exist (commit never happened) is discarded. Returns the reattached copies.
    @discardableResult
    public func recoverImports(_ journal: ImportJournal, exists: @Sendable (String) -> Bool) -> Int {
        var recovered = 0
        for e in journal.entries() {
            guard let j = job(e.originalId) else { journal.remove(e.originalId); continue }
            if j.newId == e.newId || (j.archivedCopyIds ?? []).contains(e.newId) { journal.remove(e.originalId); continue }
            guard exists(e.newId) else { journal.remove(e.originalId); continue }
            do {
                try update(e.originalId) {
                    // an (other) copy already linked is not lost: it goes among the archived ones
                    if let old = $0.newId, old != e.newId { $0.archivedCopyIds = ($0.archivedCopyIds ?? []) + [old] }
                    $0.newId = e.newId; $0.newBytes = e.newBytes; $0.wasHDR = e.wasHDR
                    $0.quality = e.quality; $0.meanPSNR = e.meanPSNR; $0.lowPSNR = e.lowPSNR
                    $0.testCopy = e.testCopy
                    $0.copyVersion = e.copyVersion
                    // not verified: back to the queue, resume re-verifies it instead of re-encoding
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
