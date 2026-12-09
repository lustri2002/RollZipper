import AVFoundation
import Foundation
import Photos

/// Settings of a compression job (SPEC §5.3).
public struct PipelineSettings: Codable, Equatable {
    public var preset: QualityPreset = .balanced
    public var deleteMode: DeleteMode = .automatic
    public var concurrency = 2
    public var testAlbumTitle: String?            // if present: test mode with the copies in Photos
    /// If present: local-only test. Copy and original end up in this folder, nothing goes into Photos.
    public var localTestFolder: String?
    public var isTest: Bool { testAlbumTitle != nil || localTestFolder != nil }
    public var batch = ""                         // batch to process (JobStore)
    public var cleanupDone = false                // batch cleanup already done
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decodeIfPresent(QualityPreset.self, forKey: .preset) ?? .balanced
        deleteMode = try c.decodeIfPresent(DeleteMode.self, forKey: .deleteMode) ?? .automatic
        concurrency = try c.decodeIfPresent(Int.self, forKey: .concurrency) ?? 2
        // a batch saved under the app's old name resumes in the renamed test album
        testAlbumTitle = try c.decodeIfPresent(String.self, forKey: .testAlbumTitle).map { LegacyName.albumTitles[$0] ?? $0 }
        localTestFolder = try c.decodeIfPresent(String.self, forKey: .localTestFolder)
        batch = try c.decodeIfPresent(String.self, forKey: .batch) ?? ""
        cleanupDone = try c.decodeIfPresent(Bool.self, forKey: .cleanupDone) ?? false
    }
}

public enum DeleteMode: String, Codable, CaseIterable {
    case automatic      // deletion with a single confirmation at the end of the job (FR-15)
    case manualReview   // originals collected in an album (FR-14)
}

/// Events for the UI.
public enum PipelineEvent {
    case started(Job)
    case step(String, String)           // id, description
    case progress(String, Double)       // id, 0…1 of the current phase
    case finished(Job)
}

public enum PipelineError: Error, CustomStringConvertible {
    case assetMissing
    case excluded(SkipReason)
    case notWorthIt(Int64, Int64)
    case verification(String)
    /// Only the last frame has a different duration: retry once without frame reordering.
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
    /// Start of the note of a video skipped for insufficient savings: the registry recognizes it from this.
    static let notWorthItPrefix = "risparmio insufficiente"

    var isSkip: Bool {
        switch self { case .excluded, .notWorthIt: return true; default: return false }
    }
}

/// Processes the queued jobs: download → quality search → encode → verify → import → metadata check.
/// Deletes nothing: deletion is a separate step (`OriginalsCleaner`).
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
        // complete downloads left by the version with the old name stay reusable on resume
        self.workRoot = workRoot ?? LegacyName.supportDirectory(in: FileManager.default.temporaryDirectory, newName: "RollZipper")
        self.onEvent = onEvent
        self.budget = DiskBudget(volume: self.workRoot)
        self.journal = ImportJournal(storeURL: store.url)
    }

    public func cancel() { cancelled = true }

    /// Processes the batch's queued jobs. Returns `true` if the queue was completed,
    /// `false` if the job was paused (videos still queued).
    @discardableResult
    public func run() async -> Bool {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Compressing videos")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        // test album resolved only once: two workers don't create two same-named albums
        if let title = settings.testAlbumTitle {
            // no start without the test album: the workers must not create one each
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
        // finished only if every video in the batch is in a final state
        let finished = await store.isBatchFinished(settings.batch)
        return !cancelled && finished
    }

    // MARK: - one video

    private func process(_ id: String) async {
        guard !cancelled else { return }
        // atomic pending → running transition: if another job already took it, skip it
        guard (try? await store.claim(id)) == true else { return }
        let dir = workRoot.appendingPathComponent(settings.batch, isDirectory: true)
            .appendingPathComponent(id.replacingOccurrences(of: "/", with: "_"), isDirectory: true)
        var reservedBytes: Int64 = 0
        do {
            if let j = await store.job(id) { onEvent(.started(j)) }

            guard let asset = LibraryWriter.fetchAsset(localIdentifier: id) else { throw PipelineError.assetMissing }
            // the user may have changed it after the analysis: exclusions are checked again here
            if let r = LibraryScanner.hardSkipReason(for: asset) { throw PipelineError.excluded(r) }
            let original = AssetSnapshot.of(asset)
            let filename = original.originalFilename ?? "video.MOV"

            // copy already created in an earlier attempt (crash, failed verification): reused only if its
            // recorded quality meets the current preset, then its metadata in Photos is checked again
            // copy from an earlier version of the app (less complete): not reused, it stays among the archived ones
            if let prev = await store.job(id), let prevId = prev.newId, (prev.copyVersion ?? 1) < Job.currentCopyVersion {
                try await store.update(id) {
                    $0.archivedCopyIds = ($0.archivedCopyIds ?? []) + [prevId]
                    $0.newId = nil; $0.newBytes = nil; $0.quality = nil; $0.meanPSNR = nil; $0.lowPSNR = nil
                    $0.testCopy = nil; $0.copyVersion = nil
                }
            }
            // (not in the local test: nothing in Photos is touched there, it is always re-compressed)
            if settings.localTestFolder == nil, let prev = await store.job(id), let prevId = prev.newId,
               LibraryWriter.fetchAsset(localIdentifier: prevId) != nil {
                onEvent(.step(id, String(localized: "Verifying the existing copy")))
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

            // 1) disk space for original and copy, then download with retries for network errors
            let need = DiskBudget.need(forOriginal: await store.job(id)?.originalBytes ?? 0)
            onEvent(.step(id, String(localized: "Waiting for disk space")))
            try await budget.reserve(need, isCancelled: { await self.isCancelled })
            reservedBytes = need
            onEvent(.step(id, String(localized: "Downloading from iCloud")))
            let src = try await withRetry(attempts: 3) {
                try await OriginalDownloader.download(asset: asset, to: dir) { p in self.onEvent(.progress(id, p)) }
            }
            let info = try await VideoTranscoder.probe(url: src)
            try await store.update(id) { $0.traits = VideoTraits(info) }
            // file rewritten by ffmpeg or similar: date and place in keys that AVFoundation cannot copy
            if try await Self.hasNonStandardMetadata(src) { throw PipelineError.excluded(.nonStandardMetadata) }

            // 2) quality search on the samples
            onEvent(.step(id, String(localized: "Choosing the quality")))
            let found = try await QualityProbe.search(source: src, info: info, preset: settings.preset,
                                                      workDirectory: dir.appendingPathComponent("samples"))
            // the estimate from the samples is indicative: reject only if not even in theory anything is saved;
            // the binding threshold (FR-10) applies to the real file
            guard found.estimatedBytes * 100 <= info.fileSize * 115 else {
                throw PipelineError.notWorthIt(info.fileSize, found.estimatedBytes)
            }

            // 3) full encode + 4) verification; if the quality check fails, a second
            //    encode at higher quality (FR-9)
            let out = dir.appendingPathComponent("out").appendingPathComponent((filename as NSString).deletingPathExtension + ".MOV")
            var quality = found.quality
            var check: QualityMeasurement
            var outInfo: SourceVideoInfo
            var qualityRaised = false
            var reordering = true
            while true {
                onEvent(.step(id, String(localized: "Compressing (quality \(Int((quality * 100).rounded())))")))
                try await VideoTranscoder.transcode(
                    source: src, destination: out, rate: .quality(quality),
                    extraMetadata: [VideoTranscoder.metadataItem(key: Self.sourceKey, value: id)],
                    allowFrameReordering: reordering
                ) { p in self.onEvent(.progress(id, p)) }
                onEvent(.step(id, String(localized: "Verifying")))
                outInfo = try await VideoTranscoder.probe(url: out)
                do {
                    try await verifyStructure(source: src, output: out, srcInfo: info, outInfo: outInfo)
                } catch PipelineError.lastFrameDuration(_) where reordering {
                    // with B-frames the encoder sometimes recomputes the duration of the last frame:
                    // without reordering the last displayed frame is also the last decoded one and the duration stays the real one
                    reordering = false
                    continue
                }
                do {
                    check = try await verifyQuality(source: src, output: out, srcInfo: info)
                    break
                } catch PipelineError.verification(_) where !qualityRaised && quality < 1.0 {
                    qualityRaised = true
                    quality = quality >= 0.9 ? 1.0 : min(1.0, quality + 0.06)   // second encode at a higher quality, up to the maximum
                }
            }
            guard SavingsEstimator.isWorthIt(fileSize: info.fileSize, estimated: outInfo.fileSize) else {
                throw PipelineError.notWorthIt(info.fileSize, outInfo.fileSize)
            }

            // local test: copy and original stay in a folder, to compare them; Photos is not touched
            if let folder = settings.localTestFolder {
                onEvent(.step(id, String(localized: "Saving to the test folder")))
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

            // 5) import: the copy's id is recorded right away, before the metadata check,
            //    so an unverified copy never stays out of the registry
            onEvent(.step(id, String(localized: "Importing into Photos")))
            var opts = CreationOptions()
            opts.extraAlbum = testAlbum
            opts.extraAlbumTitle = testAlbum == nil ? settings.testAlbumTitle : nil
            let isTestRun = testAlbum != nil   // in the test album: archived on the final run, unless adopted there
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
            // test copy only if it is really in the test album
            try await store.update(id) { $0.state = .verified; $0.testCopy = self.testAlbum != nil }
        } catch is LocalDone {
            // local test finished: state already saved
        } catch let e as PipelineError {
            let preset = settings.preset
            try? await store.update(id) { $0.record(e, preset: preset) }
        } catch {
            try? await store.update(id) { $0.state = .failed; $0.note = "\(error)" }
        }
        try? FileManager.default.removeItem(at: dir)
        if reservedBytes > 0 { await budget.release(reservedBytes) }
        if let j = await store.job(id) { onEvent(.finished(j)) }
    }

    private var isCancelled: Bool { cancelled }

    private struct LocalDone: Error {}

    /// Name of the local test folder in Movies, in the app's two languages.
    public static let localTestFolderName = BilingualName(it: "RollZipper — Prova", en: "RollZipper — Test")
    public static var moviesFolder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true) }

    /// Local test folder: just one, emptied at the start of every test (only the last one remains).
    /// It is the one already there, in either language; otherwise the one in the app's language.
    public static var localTestFolder: URL { localTestFolder(in: moviesFolder) }

    /// Folder of a new test: the one in the app's language (see `newLocalTestFolder`).
    public static var currentLanguageTestFolder: URL {
        moviesFolder.appendingPathComponent(localTestFolderName.current(), isDirectory: true)
    }

    static func localTestFolder(in movies: URL, english: Bool = AppLanguage.isEnglish) -> URL {
        let current = movies.appendingPathComponent(localTestFolderName.current(english: english), isDirectory: true)
        let other = movies.appendingPathComponent(localTestFolderName.other(english: english), isDirectory: true)
        let fm = FileManager.default
        return !fm.fileExists(atPath: current.path) && fm.fileExists(atPath: other.path) ? other : current
    }

    /// Marker written by the app in the test folder: only a folder that has it (or, for the tests
    /// of 0.2.0-beta.1, the Italian name) is emptied or deleted. Any other folder with the
    /// same name is never touched.
    static let testFolderMarker = ".rollzipper-prova"

    public enum LocalTestFolderError: Error, LocalizedError {
        case notCreatedByApp(String)
        public var errorDescription: String? {
            switch self {
            case .notCreatedByApp(let name):
                return String(localized: "Your Movies folder already has a \"\(name)\" folder that RollZipper didn't create: move or rename it, then try again.")
            }
        }
    }

    /// The folder belongs to the app's test: it has the marker, or it has the Italian name (the tests of
    /// 0.2.0-beta.1 did not write the marker and the folder was already emptied back then).
    static func isAppTestFolder(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(testFolderMarker).path)
            || folder.lastPathComponent == localTestFolderName.it
    }

    /// Checks, without touching anything, that a new test can use the folder in the app's language.
    public static func checkNewLocalTestFolder(in movies: URL = moviesFolder, english: Bool = AppLanguage.isEnglish) throws {
        let folder = movies.appendingPathComponent(localTestFolderName.current(english: english), isDirectory: true)
        if FileManager.default.fileExists(atPath: folder.path), !isAppTestFolder(folder) {
            throw LocalTestFolderError.notCreatedByApp(folder.lastPathComponent)
        }
    }

    /// Folder of a new test, in the app's language, empty and marked. The one named in the other
    /// language (the previous test, run with the app in the other language) is deleted only if it belongs to the app.
    public static func newLocalTestFolder(in movies: URL = moviesFolder, english: Bool = AppLanguage.isEnglish) throws -> URL {
        try checkNewLocalTestFolder(in: movies, english: english)
        let folder = movies.appendingPathComponent(localTestFolderName.current(english: english), isDirectory: true)
        try emptyLocalTestFolder(folder)
        try Data().write(to: folder.appendingPathComponent(testFolderMarker))
        let other = movies.appendingPathComponent(localTestFolderName.other(english: english), isDirectory: true)
        if FileManager.default.fileExists(atPath: other.path), isAppTestFolder(other) { try FileManager.default.removeItem(at: other) }
        return folder
    }

    /// Empties the local test folder: it only holds files created by the app (copies and downloaded originals).
    public static func emptyLocalTestFolder(_ folder: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Moves copy and original into the test folder: "name.ext" (original) and "name — compresso.MOV".
    /// A name already present (two videos with the same name) gets a number.
    /// In the app's language: "name — compressed.MOV" in English.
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

    /// File structure: duration of every track, audio tracks, rotation, colour, frames, file metadata.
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
        // every track (video and audio) must cover the same range: a shortened audio track does not pass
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
        // visible frames: same count and same instants (also at variable frame rate).
        // Pre-roll samples (timestamps before the start of the track) are not shown and do not count.
        let a = try await Self.displayedFrames(source), b = try await Self.displayedFrames(output)
        var lastFrame: String?   // reported last: the retry is only useful if everything else is fine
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
        // file metadata (date with time zone, GPS ISO 6709, make/model, software…): all present and equal
        let missing = try await Self.missingFileMetadata(source: source, output: output)
        // metadata with unresolved numeric keys (file rewritten by ffmpeg or similar): AVFoundation cannot
        // copy them and the copy would lose date and place. The video stays as it is.
        if !missing.isEmpty, missing.allSatisfy({ $0.hasPrefix("itsk/") || $0.hasPrefix("uiso/") }) {
            throw PipelineError.verification("metadati in formato non standard (file riscritto da un altro programma): video lasciato intatto")
        }
        if !missing.isEmpty { throw PipelineError.verification("metadati del file mancanti: " + missing.joined(separator: ", ")) }
        if let d = try Self.containerDatesDifference(source: source, output: output) { throw PipelineError.verification(d) }
        let trackMissing = try await Self.missingTrackMetadata(source: source, output: output)
        if !trackMissing.isEmpty { throw PipelineError.verification("metadati delle tracce mancanti: " + trackMissing.prefix(5).joined(separator: ", ")) }
        if let lastFrame { throw PipelineError.lastFrameDuration(lastFrame) }
    }

    /// Ranges of the final quality check, aligned to the original's displayed frames.
    static func verificationRanges(source: URL, duration: Double) async throws -> [CMTimeRange] {
        try await SampleRanges.frameAligned(source: source, duration: duration, length: 3)
    }

    /// Quality on the sample ranges of the final file: mean **and** 5th percentile (FR-9).
    private func verifyQuality(source: URL, output: URL, srcInfo: SourceVideoInfo) async throws -> QualityMeasurement {
        var ms: [QualityMeasurement] = []
        for r in try await Self.verificationRanges(source: source, duration: srcInfo.durationSeconds) {
            ms.append(try await FrameComparator.measure(reference: source, distorted: output, timeRange: r))
        }
        let frames = ms.reduce(0) { $0 + $1.frames }
        guard frames > 0, ms.allSatisfy({ $0.frames > 0 }) else { throw PipelineError.verification("nessun fotogramma misurato") }
        let mse = ms.reduce(0.0) { $0 + pow(10, -$1.meanPSNR / 10) * Double($1.frames) } / Double(frames)
        let m = QualityMeasurement(frames: frames, meanPSNR: min(QualityMeasurement.identicalPSNR, -10 * log10(max(mse, 1e-10))),
                                   lowPSNR: ms.map(\.lowPSNR).min() ?? 0, minPSNR: ms.map(\.minPSNR).min() ?? 0)
        // 0.5 dB tolerance compared with the search samples (different ranges)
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
        return out   // order of the tracks in the file: video then audio, as written
    }

    /// Container metadata present in the original and missing or different in the copy.
    /// Every occurrence counts (same identifier in several languages): multisets of
    /// identifier + language + value are compared.
    /// Colour: HDR, bit depth and range always equal; primaries, transfer and matrix equal if the original
    /// declares them. An original without colour tags (some videos saved from the web) gets from the encoder
    /// the ones players assign to it anyway (BT.601 for small videos, BT.709 for HD): the pixels
    /// pass through without conversion, the only change is that the tag is now written.
    /// Same encoded dimensions, same pixel aspect ratio (even if written with different numbers) and same visible area.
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

    /// Metadata the copy would lose (`itsk/…` from ffmpeg and similar, ISO `uiso/…` keys except the software).
    static func hasNonStandardMetadata(_ url: URL) async throws -> Bool {
        try await VideoTranscoder.hasUnportableMetadata(AVURLAsset(url: url).load(.metadata))
    }

    static func missingFileMetadata(source: URL, output: URL) async throws -> [String] {
        // the original as the copy must write it (software in ISO format becomes ©swr)
        let a = try await metadataEntries(VideoTranscoder.portableMetadata(AVURLAsset(url: source).load(.metadata)))
        let b = try await metadataEntries(AVURLAsset(url: output).load(.metadata))
        return a.keys.sorted().filter { (b[$0] ?? 0) < a[$0]! }.map { String($0.prefix(120)) }
    }

    /// Creation and modification dates of movie, tracks and media: equal to the original (tracks paired by type).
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

    /// Multiset of identifier + language + typed value.
    static func metadataEntries(_ items: [AVMetadataItem]) async throws -> [String: Int] {
        var d: [String: Int] = [:]
        for item in items {
            guard let key = item.identifier?.rawValue, !key.contains(sourceKey), !key.contains(LegacyName.sourceKey) else { continue }
            let value = try await item.load(.value)
            let lang = (item.extendedLanguageTag ?? item.locale?.identifier ?? "")
                .replacingOccurrences(of: "_", with: "-").lowercased()
            let typed: String
            if item.identifier == .quickTimeUserDataSoftware {
                // the type of the converted text is read from the copy as undeclared: the text is what counts
                typed = "testo:\(try await item.load(.stringValue) ?? "nil")"
            } else if let data = value as? Data ?? (value as? NSData).map({ Data(referencing: $0) }) {
                typed = "\(item.dataType ?? "data"):\(data.base64EncodedString())"   // byte for byte
            } else {
                typed = "\(item.dataType ?? "\(value.map { "\(type(of: $0))" } ?? "nil")"):\(value.map { "\($0)" } ?? "nil")"
            }
            d["\(key) [\(lang)] = \(typed)", default: 0] += 1
        }
        return d
    }

    /// Track metadata (lens, focal length…) and timed metadata tracks (orientation, faces,
    /// Live Photo): they must all be in the copy, with the same samples, instants and links
    /// (except tracks with neither samples nor metadata of their own).
    static func missingTrackMetadata(source: URL, output: URL) async throws -> [String] {
        let sa = AVURLAsset(url: source), oa = AVURLAsset(url: output)
        // empty timed metadata tracks aren't copied (see VideoTranscoder.emptyTimedMetadataTrackIDs)
        let se = try await VideoTranscoder.emptyTimedMetadataTrackIDs(in: sa)
        let oe = try await VideoTranscoder.emptyTimedMetadataTrackIDs(in: oa)
        var problems: [String] = []
        // track metadata, for video and audio in file order
        for type in [AVMediaType.video, .audio] {
            let st = try await sa.loadTracks(withMediaType: type), ot = try await oa.loadTracks(withMediaType: type)
            for (i, (s, o)) in zip(st, ot).enumerated() {
                let a = try await metadataEntries(s.load(.metadata)), b = try await metadataEntries(o.load(.metadata))
                for k in a.keys.sorted() where (b[k] ?? 0) < a[k]! { problems.append("traccia \(type.rawValue) \(i + 1): " + String(k.prefix(100))) }
                if try await links(s, in: sa, ignoring: se) != links(o, in: oa, ignoring: oe) { problems.append("traccia \(type.rawValue) \(i + 1): legami con le altre tracce diversi") }
            }
        }
        // timed metadata tracks
        let sm = try await sa.loadTracks(withMediaType: .metadata).filter { !se.contains($0.trackID) }
        let om = try await oa.loadTracks(withMediaType: .metadata).filter { !oe.contains($0.trackID) }
        guard sm.count == om.count else { return problems + ["tracce di metadati \(sm.count) vs \(om.count)"] }
        for (i, (s, o)) in zip(sm, om).enumerated() {
            let name = "traccia di metadati \(i + 1)"
            let si = try await identifiers(s), oi = try await identifiers(o)
            if si != oi { problems.append("\(name): contenuto diverso"); continue }
            if try await s.load(.isEnabled) != o.load(.isEnabled) { problems.append("\(name): abilitazione diversa") }
            let sm = try await metadataEntries(s.load(.metadata)), om = try await metadataEntries(o.load(.metadata))
            if sm.contains(where: { (om[$0.key] ?? 0) < $0.value }) { problems.append("\(name): metadati della traccia") }
            if try await links(s, in: sa, ignoring: se) != links(o, in: oa, ignoring: oe) { problems.append("\(name): legami con le altre tracce diversi") }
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

    /// Links to other tracks, described by the link type and the type (and position) of the target track.
    /// Tracks in `ignoring` (empty metadata tracks) neither count as targets nor shift the positions.
    private static func links(_ t: AVAssetTrack, in asset: AVAsset, ignoring: Set<CMPersistentTrackID>) async throws -> [String] {
        let all = try await asset.load(.tracks).filter { !ignoring.contains($0.trackID) }
        var out: [String] = []
        for type in try await t.load(.availableTrackAssociationTypes) {
            for ref in try await t.loadAssociatedTracks(ofType: type) where !ignoring.contains(ref.trackID) {
                let same = all.filter { $0.mediaType == ref.mediaType }
                out.append("\(type.rawValue)>\(ref.mediaType.rawValue)#\(same.firstIndex { $0.trackID == ref.trackID } ?? -1)")
            }
        }
        return out.sorted()
    }

    private struct TimedSample { let time: Double; let duration: Double; let data: Data }

    /// Samples **as displayed**: media times mapped onto the timeline with the edit list's single segment,
    /// the part outside the segment cut off (it is never shown). Two files with different edit lists but the same
    /// presentation come out equal. An edit list with several segments or a different rate is not compared: error.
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
            // outside the segment: not shown (a zero-duration sample counts if it falls inside)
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

    /// A displayed frame: presentation instant and duration.
    struct ShownFrame: Equatable { let time: Double; let duration: Double }

    /// First difference between the displayed frames of original and copy (1 ms tolerance).
    enum FrameTimingDifference: Equatable {
        case count(original: Int, copy: Int)
        case time(index: Int, copy: Double, original: Double)
        /// a gap (or an overlap) between frames would change playback
        case duration(index: Int, copy: Double, original: Double, isLast: Bool)
    }

    /// Same count and same instants (also at variable frame rate), then same durations.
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

    /// **Displayed** frames (instant and duration), as a player presents them.
    /// - Track with a single edit list segment (the iPhone case): read without decoding, applying
    ///   the segment to the media times; pre-roll and samples marked DoNotDisplay are excluded.
    /// - Edit list with several segments or a rate other than 1: read with decoding, which applies the edit list
    ///   exactly as playback does (slower, but rare).
    static func displayedFrames(_ url: URL) async throws -> [ShownFrame] {
        try await displayedFrameTimeline(url).map { ShownFrame(time: $0.start.seconds, duration: $0.duration.seconds) }
    }

    /// Exact start of each displayed frame, sorted, and the end of the last one (see `displayedFrames`).
    static func displayedFrameStarts(_ url: URL) async throws -> (starts: [CMTime], end: CMTime) {
        let frames = try await displayedFrameTimeline(url)
        return (frames.map(\.start), frames.last.map { CMTimeAdd($0.start, $0.duration) } ?? .zero)
    }

    /// Displayed frames as exact times (`displayedFrames` gives them in seconds).
    private static func displayedFrameTimeline(_ url: URL) async throws -> [(start: CMTime, duration: CMTime)] {
        let asset = AVURLAsset(url: url)
        guard let t = try await asset.loadTracks(withMediaType: .video).first else { return [] }
        let segments = try await t.load(.segments).filter { !$0.isEmpty }
        let simple = segments.count == 1 && segments[0].timeMapping.source.duration == segments[0].timeMapping.target.duration
        let r = try AVAssetReader(asset: asset)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: simple ? nil
            : [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        o.alwaysCopiesSampleData = false
        r.add(o); r.startReading()
        var frames: [(start: CMTime, duration: CMTime)] = []
        let map = segments.first?.timeMapping
        while let sb = o.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sb)
            guard count > 0 else { continue }   // marker buffer, no frames
            if !simple {
                // decoded: times already in the presentation timeline
                let pts = CMSampleBufferGetPresentationTimeStamp(sb), dur = CMSampleBufferGetDuration(sb)
                if pts.isNumeric { frames.append((pts, dur.isNumeric ? dur : .zero)) }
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
                // exact CMTime comparison: counts if the range [pts, end) intersects [s0, s1)
                guard CMTimeCompare(end, s0) > 0, CMTimeCompare(pts, s1) < 0 else { continue }
                let shownStart = CMTimeMaximum(pts, s0), shownEnd = CMTimeMinimum(end, s1)
                let tStart = CMTimeAdd(map.target.start, CMTimeSubtract(shownStart, s0))
                frames.append((tStart, CMTimeSubtract(shownEnd, shownStart)))
            }
        }
        if r.status == .failed { throw r.error ?? PipelineError.verification("lettura fotogrammi") }
        return frames.sorted { CMTimeCompare($0.start, $1.start) < 0 }
    }

    /// Instants only (for tests and messages).
    static func displayedFrameTimes(_ url: URL) async throws -> [Double] { try await displayedFrames(url).map(\.time) }

    /// Reads the new asset back from Photos and compares its metadata with the original (FR-11).
    /// A field present in the original and missing in the copy is an error.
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

/// Deletion of verified originals (FR-15) or collection in an album (FR-14), always limited to one batch.
public enum OriginalsCleaner {
    public static let reviewAlbumTitle = "RollZipper — Originali sostituiti"
    public static let testAlbumTitle = "RollZipper — Prova"

    static let technicalKey = "technicalAlbumIds"   // title → id of the album created by the app

    /// The titles above are the keys (in Italian) under which the app remembers its albums; in Photos the album
    /// has the name in the app's language and is renamed if the language changes (`LegacyName.renameAlbums`).
    static let albumNames: [String: BilingualName] = [
        reviewAlbumTitle: BilingualName(it: reviewAlbumTitle, en: "RollZipper — Replaced Originals"),
        testAlbumTitle: BilingualName(it: testAlbumTitle, en: "RollZipper — Test"),
    ]

    /// Name in Photos of the app's album with key `key`, in the app's language.
    public static func displayTitle(_ key: String, english: Bool = AppLanguage.isEnglish) -> String {
        albumNames[key]?.current(english: english) ?? key
    }
    /// Title of the review album **as it is in Photos** (found by id: the user may have renamed it,
    /// or the rename into the app's language may not have succeeded yet); if the album is not there, the name it will have.
    public static var reviewAlbumDisplayTitle: String {
        existingReviewAlbum()?.localizedTitle ?? displayTitle(reviewAlbumTitle)
    }

    /// Albums **created by the app** (identified by id, not by title: a personal album with the same name counts
    /// as a user album). They are left out of the comparison between original and copy.
    public static func technicalAlbumIds() -> Set<String> {
        Set((UserDefaults.standard.dictionary(forKey: technicalKey) as? [String: String] ?? [:]).values)
    }

    /// The app's technical album: only the one the app itself created is reused, never a user album with the same name.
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

    /// `unknown`: both the original and the copy are missing, probably another Photos library is open:
    /// nothing is touched.
    enum Check { case ok, gone, unknown, problem(String) }

    /// Compares the **current** state of original and copy (synchronous: also used inside `performChanges`):
    /// copy present and unmodified, same duration, same albums (except the app's technical ones),
    /// date, location, favourite and hidden; original still replaceable.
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

    /// Applies `check` to every job and records the outcome of those that fail.
    /// The batch is closed only if every verified job has been handled (`handled`: collected in the review
    /// album; with deletion the handled ones are no longer `.verified`). A skipped one, for example because
    /// undetermined (`unknown`), keeps the batch open: "Resume" offers it again.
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

    /// On reopening: a verified job whose original is gone (deletion completed in Photos
    /// but registry not updated, or removed by the user) is recorded as deleted.
    public static func reconcile(store: JobStore) async {
        // copies imported into Photos but not recorded in the registry (quit between commit and save)
        await store.recoverImports(ImportJournal(storeURL: store.url)) { LibraryWriter.fetchAsset(localIdentifier: $0) != nil }
        // deletion interrupted by the app quitting before the outcome was saved
        for j in await store.verified() where j.deletionRequested == true {
            let origGone = LibraryWriter.fetchAsset(localIdentifier: j.originalId) == nil
            let copyGone = j.newId.flatMap({ LibraryWriter.fetchAsset(localIdentifier: $0) }) == nil
            try? await store.update(j.originalId) {
                $0.deletionRequested = nil
                if origGone && copyGone { $0.state = .failed; $0.note = Job.lostCopyNote }
                else if origGone { $0.state = .originalDeleted }
            }
        }
        // if the copy is missing too, probably another Photos library is open: nothing is touched
        for j in await store.verified() where LibraryWriter.fetchAsset(localIdentifier: j.originalId) == nil
            && j.newId.flatMap({ LibraryWriter.fetchAsset(localIdentifier: $0) }) != nil {
            try? await store.update(j.originalId) { $0.state = .originalDeleted; $0.note = $0.note ?? "originale non più presente in Foto" }
        }
    }

    /// Deletes the batch's verified originals in **a single request**: macOS shows a single confirmation.
    /// The originals go to "Recently Deleted".
    @discardableResult
    public static func deleteVerifiedOriginals(store: JobStore, batch: String) async throws -> Int {
        let jobs = await stillReplaceable(await store.verified(batch: batch), store: store)
        guard !jobs.isEmpty else { await finishIfDetermined(store: store, batch: batch); return 0 }
        let technical = technicalAlbumIds()
        // the full check is repeated **inside** the request, on the state at commit time:
        // whatever no longer passes (e.g. GPS updated by iCloud in the meantime) is not deleted
        final class Outcome: @unchecked Sendable { var sent: [String] = []; var rejected: [(String, String)] = [] }
        let outcome = Outcome()
        // marker saved **before** the request: if the app quits between the deletion in Photos and
        // saving the outcome, on restart `reconcile` knows the deletion was in progress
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
            // confirmation denied or error: nothing was deleted
            try? await store.updateMany(jobs.map(\.originalId)) { $0.deletionRequested = nil }
            throw error
        }
        let rejected = Dictionary(outcome.rejected, uniquingKeysWith: { a, _ in a })
        let sent = Set(outcome.sent)
        // PhotoKit applies the deletion after the user's confirmation, without checking again: if in the meantime
        // a copy has disappeared, the original is in "Recently Deleted" and must be flagged for recovery.
        // Outcome and removal of the deletion-in-progress marker: a single write.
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

    /// Manual review mode: collects the batch's verified originals in an album.
    public static func collectForReview(store: JobStore, batch: String) async throws -> Int {
        let jobs = await stillReplaceable(await store.verified(batch: batch), store: store)
        guard !jobs.isEmpty || existingReviewAlbum() != nil else { await finishIfDetermined(store: store, batch: batch); return 0 }
        let collected = try await updateReviewAlbum(store: store, adding: jobs)
        await finishIfDetermined(store: store, batch: batch, handled: collected)
        return collected.count
    }

    /// Cleans up the review album (at scan time, even without a new batch).
    /// - Returns: false if the cleanup failed (the album may hold originals that are no longer replaceable).
    @discardableResult
    public static func sanitizeReviewAlbum(store: JobStore) async -> Bool {
        guard existingReviewAlbum() != nil else { return true }
        do { _ = try await updateReviewAlbum(store: store, adding: []); return true } catch { return false }
    }

    /// How many originals are in the review album (0 if the album is not there).
    public static func reviewAlbumCount() -> Int {
        guard let album = existingReviewAlbum() else { return 0 }
        return PHAsset.fetchAssets(in: album, options: LibraryWriter.includingHidden).count
    }

    private static func existingReviewAlbum() -> PHAssetCollection? {
        (UserDefaults.standard.dictionary(forKey: technicalKey) as? [String: String])?[reviewAlbumTitle]
            .flatMap { PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject }
    }

    /// The album is shared between batches and must hold **only** originals with a verified copy that is still
    /// valid, so it is safe to delete every original in it. In a single request to Photos, on the state at commit time:
    /// everything that no longer passes the check (or that the registry doesn't know) leaves, the new ones that pass it enter.
    /// Returns the ids added.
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
