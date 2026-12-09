import Foundation

/// State of a video in the registry (SPEC FR-13).
public enum JobState: String, Codable {
    case pending
    case running
    case verified          // compressed copy imported and verified: the original can be deleted
    case originalDeleted   // original deleted (in Recently Deleted)
    case skipped
    case failed
    case checkedLocally    // local test run: copy verified and saved in a folder, never entered Photos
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
    /// Test copies replaced by a re-compression: they stay in Photos and must never be treated as originals.
    public var archivedCopyIds: [String]?
    /// Technical data of the source (for the anonymous diagnostic report).
    public var traits: VideoTraits?
    public var note: String?          // skip or error reason
    public var attempts: Int = 0
    public var updatedAt: Date = Date()
    public var isTest: Bool = false
    /// The linked copy (`newId`) was created during a test run and is in the test album.
    public var testCopy: Bool?
    /// Copy format: copies from an earlier version are never reused, the video is compressed again.
    /// 1: without track metadata and timed tracks. 2: without movie/track dates and audio links ("fall").
    public var copyVersion: Int?
    public static let currentCopyVersion = 3
    /// Deletion of the original requested from Photos, outcome not saved yet.
    public var deletionRequested: Bool?
    public static let lostCopyNote = "copia sparita durante la conferma: recupera l'originale da Eliminati di recente"
    /// Job (batch) it belongs to: cleanup and resume act only on their own batch.
    public var batch: String?
    /// Local test run: where the copy and the original are.
    public var localCopyPath: String?
    public var localOriginalPath: String?
    /// Lightest preset with which the copy did not get small enough. With this one or a heavier one
    /// the video is not tried again; it is kept even if the video is re-queued with a lighter preset.
    public var notWorthItPreset: QualityPreset?
    /// The file has metadata a copy would lose (rewritten by ffmpeg or similar): the file does not change,
    /// the video is not tried again with any preset.
    public var nonStandardMetadata: Bool?

    public init(originalId: String, filename: String, originalBytes: Int64, isTest: Bool = false, batch: String? = nil) {
        self.originalId = originalId; self.filename = filename
        self.originalBytes = originalBytes; self.state = .pending; self.isTest = isTest; self.batch = batch
    }

    /// Outcome of a video not compressed under `preset`: state, note and, for rejections that would repeat
    /// (insufficient savings, non-standard metadata), the reason to remember.
    public mutating func record(_ e: PipelineError, preset: QualityPreset) {
        state = e.isSkip ? .skipped : .failed; note = e.description
        switch e {
        case .notWorthIt: markNotWorthIt(under: preset)
        case .excluded(.nonStandardMetadata): nonStandardMetadata = true
        default: break
        }
    }

    /// Rejected for insufficient savings with `preset`: the lightest of the presets tried is kept.
    public mutating func markNotWorthIt(under preset: QualityPreset) {
        if let old = notWorthItPreset, old.multiplier <= preset.multiplier { return }
        notWorthItPreset = preset
    }

    /// Videos not to try again with `preset`: rejected for insufficient savings with a preset that compresses as
    /// much or more (with more quality the copy would be even larger) and not compressed into Photos later
    /// (a successful local test run leaves the original as it is: it does not count).
    public static func notWorthItIdentifiers(_ jobs: [Job], preset: QualityPreset) -> Set<String> {
        Set(jobs.filter { j in
            guard let tried = j.notWorthItPreset, [.pending, .skipped, .failed, .checkedLocally].contains(j.state) else { return false }
            return preset.multiplier >= tried.multiplier
        }.map(\.originalId))
    }

    /// Videos not to try again with `preset`, with the reason: non-standard metadata (with any preset)
    /// and insufficient savings (see `notWorthItIdentifiers`). Only videos not compressed into Photos.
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

/// Persistent job registry: a JSON file written atomically after every change.
/// It is the source of truth for resuming work (FR-19) and for deletion (FR-15).
/// Every change is applied in memory **only after** the save succeeded.
public actor JobStore {
    public let url: URL
    private var jobs: [String: Job] = [:]
    /// If the existing registry could not be read: it is set aside (never overwritten) and reported.
    public private(set) var loadError: String?
    /// Settings of every batch (preset, deletion mode, test): resume uses these.
    private var batches: [String: PipelineSettings] = [:]
    /// True if the existing registry was neither read nor set aside: no writes, so it is not lost.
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
                    loadError = String(localized: "The job log couldn't be read and was kept as \(aside.lastPathComponent).")
                } else {
                    writesBlocked = true
                    loadError = String(localized: "The job log (\(url.path)) can't be read and couldn't be set aside: the app won't write anything until it's fixed.")
                }
            }
        }
        let bURL = Self.batchesURL(url)
        if fm.fileExists(atPath: bURL.path) {
            if let data = try? Data(contentsOf: bURL), let b = try? Self.decoder.decode([String: PipelineSettings].self, from: data) {
                batches = b
            } else {
                writesBlocked = true
                loadError = (loadError.map { $0 + " " } ?? "") + String(localized: "The job settings (\(bURL.lastPathComponent)) can't be read: the app won't write anything until they're fixed.")
            }
        }
        // registry written before `notWorthItPreset`: the rejection is derived from the note and the batch's preset
        let savedBatches = batches
        for (k, j) in jobs where j.state == .skipped && j.notWorthItPreset == nil
            && j.note?.hasPrefix(PipelineError.notWorthItPrefix) == true {
            jobs[k]?.notWorthItPreset = j.batch.flatMap { savedBatches[$0]?.preset } ?? .balanced
        }
        let metadataNote = PipelineError.excluded(.nonStandardMetadata).description
        for (k, j) in jobs where j.state == .skipped && j.nonStandardMetadata == nil && j.note == metadataNote {
            jobs[k]?.nonStandardMetadata = true
        }
        // a job left "running" (crash/quit) goes back to the queue
        for (k, j) in jobs where j.state == .running { jobs[k]?.state = .pending }
    }

    public static func defaultURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // data created when the app was called OSxPhotoCompressor moves to the new folder
        return LegacyName.supportDirectory(in: support, newName: "RollZipper").appendingPathComponent("jobs.json")
    }

    public func all() -> [Job] { Self.sorted(jobs) }
    public func job(_ id: String) -> Job? { jobs[id] }

    /// Identifiers of the assets created by the app (not to be compressed again).
    public func producedIdentifiers() -> Set<String> {
        Set(jobs.values.compactMap(\.newId) + jobs.values.flatMap { $0.archivedCopyIds ?? [] })
    }

    /// Puts the videos in batch `batch` and records its settings.
    /// - new, failed or skipped → queued (a copy already created stays linked in `newId`);
    /// - skipped for non-standard metadata → left alone (they would be rejected again);
    /// - queued in another batch → moved to this one, with this one's kind (test/real);
    /// - verified **during a test run** → adopted by a real job, without re-encoding;
    /// - verified in a real job (e.g. under manual review), in progress or already deleted → left alone.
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
                        // test copy under the new preset: compressed again; the test copy stays in its album
                        if let old = j.newId { j.archivedCopyIds = (j.archivedCopyIds ?? []) + [old] }
                        j.state = .pending; j.batch = batch; j.isTest = false; j.newId = nil; j.testCopy = nil; j.copyVersion = nil
                        j.newBytes = nil; j.quality = nil; j.meanPSNR = nil; j.lowPSNR = nil
                        j.note = (j.copyVersion ?? 1) < Job.currentCopyVersion
                            ? "copia di prova creata da una versione precedente: ricompressa (la copia di prova resta nell'album di prova)"
                            : "copia di prova sotto il nuovo preset: ricompressa (la copia di prova resta nell'album di prova)"
                    }
                case .pending, .failed, .skipped, .checkedLocally:
                    // non-standard metadata: the file does not change, it would be rejected again after download
                    // (also when the batch resumes). It stays excluded where it is; a linked copy is handled below instead.
                    if j.nonStandardMetadata == true, j.newId == nil { continue }
                    // copy from a test run interrupted after import, under the real job's preset:
                    // it stays in the test album, archived (never treated as an original), and is compressed again
                    // (always towards a real job: the copy is in the test album, never to be reused)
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

    /// Videos not to try again with `preset`, with the reason (see `Job.rememberedSkips`).
    public func rememberedSkips(preset: QualityPreset) -> [String: SkipReason] {
        Job.rememberedSkips(Array(jobs.values), preset: preset)
    }

    /// Videos not to try again with `preset` (see `Job.notWorthItIdentifiers`).
    public func notWorthItIdentifiers(preset: QualityPreset) -> Set<String> {
        Job.notWorthItIdentifiers(Array(jobs.values), preset: preset)
    }

    /// Does the verified copy meet the preset (quality floor and PSNR thresholds)?
    static func meets(_ j: Job, _ preset: QualityPreset) -> Bool {
        guard (j.copyVersion ?? 1) >= Job.currentCopyVersion else { return false }
        guard let q = j.quality, let mean = j.meanPSNR, let low = j.lowPSNR else { return false }
        let hdr = j.wasHDR ?? false
        return q >= QualityStart.floor(preset: preset, hdr: hdr) - 0.001
            && QualityTarget.forPreset(preset, hdr: hdr).isMet(by: QualityMeasurement(frames: 1, meanPSNR: mean + 0.5, lowPSNR: low + 0.5, minPSNR: low))
    }

    /// Several changes saved together (e.g. the outcome of a deletion): all or none.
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

    /// Atomic pending → running transition: a video is never processed twice in parallel.
    public func claim(_ id: String) throws -> Bool {
        guard let j = jobs[id], j.state == .pending else { return false }
        try update(id) { $0.state = .running; $0.attempts += 1; $0.note = nil }
        return true
    }

    public func pending(batch: String? = nil) -> [Job] { all().filter { $0.state == .pending && (batch == nil || $0.batch == batch) } }
    public func verified(batch: String? = nil) -> [Job] { all().filter { $0.state == .verified && (batch == nil || $0.batch == batch) } }
    public func jobs(batch: String) -> [Job] { all().filter { $0.batch == batch } }

    /// Batch to resume at launch, with its saved settings: videos still queued, or a
    /// real job finished but with cleanup never run (e.g. a last-moment pause).
    public func resumableBatch() -> PipelineSettings? {
        if let b = pending().last(where: { $0.batch != nil })?.batch, let s = batches[b] { return s }
        let waiting = batches.values.filter { s in
            !s.isTest && !s.cleanupDone && isBatchFinished(s.batch)
                && jobs.values.contains { $0.batch == s.batch && $0.state == .verified }
        }
        return waiting.first
    }

    /// The batch's cleanup (deletion or collection) has been run.
    public func markCleanupDone(batch: String) {
        guard var s = batches[batch] else { return }
        s.cleanupDone = true
        var nb = batches; nb[batch] = s
        if (try? saveBatches(nb)) != nil { batches = nb }
    }

    /// The batch is finished only if every video is in a final state (neither queued nor in progress).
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
