import AppKit
import Foundation
import Photos
import SwiftUI

/// App state and orchestration of the flow's steps (SPEC §5).
@MainActor
final class AppModel: ObservableObject {
    enum ScanStage: Equatable {
        case videos(Double)
        case photos
    }

    enum Phase: Equatable {
        case needsPermission
        case denied
        case scanning(ScanStage)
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
    @Published var navigation = AppNavigation()
    /// Videos of the last local test run whose files are still in the folder (skipped and failed ones included).
    @Published private(set) var lastTestJobs: [Job] = []
    /// Originals in the review album, counted at the end of every analysis.
    @Published private(set) var reviewAlbumCount = 0
    /// The last check of the review album failed: until an analysis succeeds,
    /// the section does not invite the user to delete its videos.
    @Published private(set) var reviewAlbumCheckFailed = false
    /// Indexes over the library's videos, recomputed only when the analysis changes (not on every draw).
    private(set) var candidatesById: [String: VideoCandidate] = [:]
    private(set) var eligibleBySize: [VideoCandidate] = []
    private(set) var eligibleByDate: [VideoCandidate] = []
    private(set) var excludedByReason: [(reason: SkipReason, videos: [VideoCandidate])] = []
    @Published var message: String?
    @Published var lastDeletedCount: Int?
    /// Batch of the current job: progress, cleanup and resume act only on this one.
    @Published var currentBatch: String? { didSet { updateBatchCache() } }
    /// Interrupted job found at launch (pause, quit or crash), with its saved settings.
    @Published var resumable: PipelineSettings?
    /// Pause requested before the pipeline existed: applied as soon as it starts.
    private var pauseRequested = false
    private var scanning = false

    @Published private(set) var photoLibrary = PhotoLibraryIndex([]) { didSet { updatePhotoOverview() } }
    @Published var selectedPhotoIDs = Set<String>()
    @Published private(set) var photoJobs: [PhotoJob] = [] { didSet { updatePhotoOverview() } }
    private(set) var photoOverview = PhotoOverviewSummary(library: PhotoLibraryIndex([]), jobs: [])
    @Published private(set) var photoJobsLoaded = false
    @Published private(set) var photoScanComplete = false
    @Published private(set) var photoScanError: String?
    @Published private(set) var photoScanProgress: Double?
    private var photoScanID: UUID?
    @Published private(set) var photoReview: PhotoReview?
    @Published private(set) var isPhotoBusy = false
    @Published private(set) var photoProgress: (done: Int, total: Int)?
    @Published private(set) var photoStopRequested = false
    private var photoTask: Task<Void, Error>?
    private var photoRunID: UUID?
    private lazy var photoCompression = PhotoCompression(
        library: PhotoKitPhotoLibrary(), store: PhotoCompressionStore(directory: PhotoCompressionStore.defaultDirectory)
    )

    let store = JobStore(url: JobStore.defaultURL())
    private var pipeline: CompressionPipeline?
    static let testAlbum = OriginalsCleaner.testAlbumTitle
    static var testAlbumDisplayTitle: String { OriginalsCleaner.displayTitle(testAlbum) }
    /// Beta: the test run imports nothing into Photos (and therefore iCloud). Copies and originals stay in the
    /// test folder, emptied on every new test run, so they can be compared.
    static let localTests = true
    static var localTestFolder: URL { CompressionPipeline.localTestFolder }
    /// Folder of the results shown in the Test section: the one where the last test run's copies really are.
    var lastTestFolder: URL {
        lastTestJobs.lazy.compactMap(\.localCopyPath).first.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
            ?? Self.localTestFolder
    }

    /// New version available on GitHub (checked at launch, can be turned off).
    @Published var update: (version: String, url: URL)?

    init() {
        Task { @MainActor [weak self] in self?.update = await UpdateChecker.latest() }
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: phase = .scanning(.videos(0))
        case .notDetermined: phase = .needsPermission
        default: phase = .denied
        }
    }

    // MARK: - permissions and analysis

    func requestAccess() async {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        phase = s == .authorized ? .scanning(.videos(0)) : .denied
        if s == .authorized { await scan() }
    }

    /// Cleanup in progress: no scan (and therefore no `reconcile`) until it ends.
    @Published private(set) var cleaning = false

    func scan() async {
        await scanLibrary(includePhotos: true)
    }

    private func scanLibrary(includePhotos: Bool) async {
        guard !scanning, !cleaning, !isPhotoBusy else { return }
        if case .running = phase { return }
        scanning = true
        defer { scanning = false }
        phase = .scanning(.videos(0))
        await LegacyName.renameAlbums()
        await OriginalsCleaner.reconcile(store: store)
        reviewAlbumCheckFailed = await !OriginalsCleaner.sanitizeReviewAlbum(store: store)
        if reviewAlbumCheckFailed {
            message = String(localized: "Couldn't check the album \"\(OriginalsCleaner.reviewAlbumDisplayTitle)\" again: don't delete its videos until another scan succeeds.")
        }
        let produced = await store.producedIdentifiers()
        let result = await Task.detached(priority: .userInitiated) { [weak self] in
            LibraryScanner.scan(processedIdentifiers: produced) { i, n in
                let progress = n > 0 ? Double(i) / Double(n) : 0
                Task { @MainActor in
                    guard let self, case .scanning(.videos(let current)) = self.phase, progress > current else { return }
                    self.phase = .scanning(.videos(progress))
                }
            }
        }.value
        await refreshJobs()
        if let e = await store.loadError { message = e }
        resumable = await store.resumableBatch()
        reviewAlbumCount = OriginalsCleaner.reviewAlbumCount()
        if includePhotos {
            phase = .scanning(.photos)
            await loadPhotoLibrary()
        }
        appliedSkips = Job.rememberedSkips(jobs, preset: settings.preset)
        candidates = LibraryScanner.applyRememberedSkips(result, skips: appliedSkips)
        summary = LibrarySummary(candidates)
        phase = .ready
        // development: `--autotest` starts the test run after the first analysis (no deletion)
        if CommandLine.arguments.contains("--autotest"), !autotestStarted {
            autotestStarted = true
            await startTest()
        }
    }
    private var autotestStarted = false

    /// Videos already tried and rejected (insufficient savings, non-standard metadata): they leave the to-compress
    /// list; those without enough savings come back with a preset that compresses more. Immediately (from the
    /// in-memory registry), without re-analyzing the library: a test started after changing preset already uses the
    /// right list.
    func applyRememberedSkips() {
        guard summary != nil else { return }
        let skips = Job.rememberedSkips(jobs, preset: settings.preset)
        // every finished video changes the registry, the exclusions almost never: no pass over the library
        guard skips != appliedSkips else { return }
        appliedSkips = skips
        let next = LibraryScanner.applyRememberedSkips(candidates, skips: skips)
        guard next != candidates else { return }
        candidates = next
        summary = LibrarySummary(next)
    }

    /// Exclusions from the registry (insufficient savings, non-standard metadata) applied to the current candidates.
    private var appliedSkips: [String: SkipReason] = [:]

    var eligible: [VideoCandidate] { candidates.filter(\.isEligible) }

    // MARK: - window state

    /// First analysis at launch: shown full-window. Later ones happen inside the window.
    var isFirstScan: Bool { if case .scanning = phase { return summary == nil } else { return false } }
    /// Progress of an analysis inside the window (nil if there is none).
    var inlineScanStage: ScanStage? {
        if case .scanning(let stage) = phase, summary != nil { return stage } else { return nil }
    }
    var isWorking: Bool {
        switch phase { case .running, .paused: return true; default: return false }
    }
    var isRunning: Bool { if case .running = phase { return true } else { return false } }
    var canStart: Bool { phase == .ready && !cleaning && !isPhotoBusy }
    /// "Re-analyze": outside a running job and an analysis.
    var canRescan: Bool {
        guard !cleaning, !isPhotoBusy else { return false }
        switch phase { case .ready, .paused, .finished: return true; default: return false }
    }
    /// Current batch sorted by name and its progress: recomputed when the registry changes,
    /// not on every progress update (which arrives for every encoded frame).
    private(set) var progress = BatchProgress(jobs: [])
    private(set) var sortedBatchJobs: [Job] = []

    private func updateBatchCache() {
        let b = batchJobs
        progress = BatchProgress(jobs: b)
        sortedBatchJobs = b.sorted { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending }
    }
    /// Completed: groups and non-compressed videos recomputed when the registry changes, not on every redraw
    /// (during a job the window redraws at every percentage point of every video).
    private(set) var completedGroups: [(batch: String, jobs: [Job], date: Date)] = []
    private(set) var leftOutByBatch: [String: [Job]] = [:]

    private func updateCompleted() {
        completedGroups = CompletedBatches.groups(jobs)
        leftOutByBatch = Dictionary(uniqueKeysWithValues: completedGroups.map { ($0.batch, CompletedBatches.leftOut(jobs, batch: $0.batch)) })
    }

    /// The current batch is finished (no video left to process): only then are the originals deleted or collected.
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
    /// The test run picks only videos not yet compressed: those already verified (even in an earlier test run)
    /// or in progress would not enter the batch, which would stay empty.
    var testSet: [VideoCandidate] {
        let done = Set(jobs.filter { [.verified, .originalDeleted, .running, .checkedLocally].contains($0.state) }.map(\.originalId))
        let open = candidates.filter { !done.contains($0.localIdentifier) }
        // development: `--wide-test N` picks N short, varied videos instead of the 5 representative ones
        let args = CommandLine.arguments
        if let i = (args.firstIndex(of: "--wide-test") ?? args.firstIndex(of: "--prova-ampia")) {
            let n = args.indices.contains(i + 1) ? Int(args[i + 1]) ?? 40 : 40
            return LibraryScanner.pickVariedSet(open, count: n)
        }
        return LibraryScanner.pickTestSet(open)
    }

    // MARK: - compression

    func startTest() async {
        guard canStart else { return }
        let set = testSet
        guard !set.isEmpty else { message = String(localized: "No videos suitable for the test."); return }
        await start(set, isTest: true)
    }

    func startAll() async {
        guard canStart else { return }
        await start(eligible, isTest: false)
    }

    /// Resumes the interrupted job **with its batch's saved settings**
    /// (preset, deletion mode, test or real job), not with those on screen.
    func resume() async {
        guard phase == .ready || isPaused, !cleaning, !isPhotoBusy else { return }
        let previous = phase
        phase = .running(isTest: false)   // reserved before the first await: a second click does nothing
        navigation.showActivity(.running)
        var s: PipelineSettings?
        if let r = resumable { s = r }
        else if let b = currentBatch { s = await store.settings(batch: b) }
        guard let s else {
            message = String(localized: "Settings of the interrupted job not found."); phase = previous
            if !isWorking { navigation.area = .overview }
            return
        }
        resumable = nil
        await run(s)
    }

    private func isComplete(_ batch: String) -> Bool { BatchProgress(jobs: jobs.filter { $0.batch == batch }).isComplete }

    private var isPaused: Bool { if case .paused = phase { return true } else { return false } }

    private func start(_ items: [VideoCandidate], isTest: Bool) async {
        // the phase changes before the first await: a second click does not start a second job
        phase = .running(isTest: isTest)
        navigation.showActivity(.running)
        pauseRequested = false
        // the test folder is checked before the batch is recorded: a user folder with the same name
        // is not emptied, and the test run does not start
        if isTest && Self.localTests {
            do { try CompressionPipeline.checkNewLocalTestFolder() } catch {
                message = error.localizedDescription
                phase = .ready
                navigation.area = .overview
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
            message = String(localized: "Can't write the job log: \(error.localizedDescription)")
            phase = .ready
            navigation.area = .overview
            return
        }
        resumable = nil
        // no video entered the batch (all already compressed or in progress): no empty "completed"
        if await store.jobs(batch: s.batch).isEmpty {
            message = isTest ? String(localized: "All the videos chosen for the test are already compressed.")
                : String(localized: "No videos to compress: they are all compressed already.")
            phase = .ready
            navigation.area = .overview
            return
        }
        // new local test run: the folder is emptied, so only the last test run remains
        if s.localTestFolder != nil {
            do { _ = try CompressionPipeline.newLocalTestFolder() }
            catch {
                // without the folder the test run does not start: the videos stay queued, «Resume» tries them again
                message = String(localized: "Couldn't empty the test folder: \(error.localizedDescription)")
                resumable = await store.resumableBatch()
                phase = .ready
                navigation.area = .overview
                return
            }
        }
        await run(s)
    }

    private func run(_ s: PipelineSettings) async {
        let isTest = s.isTest
        let batch = s.batch          // this run's batch: cleanup uses this one, not `currentBatch`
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
        // a pause requested even at the last moment prevents cleanup
        let paused = pauseRequested
        pauseRequested = false
        guard completed, !paused else {
            phase = .paused(isTest: isTest)
            return
        }
        phase = .finished(isTest: isTest)
        // the result is shown already during the deletion confirmation (not "In Progress" once the job is over)
        navigation.showActivity(isTest ? .test : .videoResults)
        // automatic deletion: a single system confirmation for the whole batch (FR-15)
        if !isTest, s.deleteMode == .automatic, !jobs.filter({ $0.batch == batch && $0.state == .verified }).isEmpty {
            await deleteOriginals(batch: batch)
        } else if !isTest, s.deleteMode == .manualReview {
            await collectOriginals(batch: batch)
        }
        // A video job changes the video results only.
        await scanLibrary(includePhotos: false)
    }

    func pause() async {
        pauseRequested = true
        await pipeline?.cancel()
        message = String(localized: "Pausing: the videos in progress are finished, then the job stops. You can resume whenever you like, even after quitting the app.")
    }

    private func handle(_ ev: PipelineEvent) {
        switch ev {
        case .started(let j):
            live[j.originalId] = LiveItem(id: j.originalId, filename: j.filename, step: String(localized: "Starting"), progress: 0)
        case .step(let id, let s):
            live[id]?.step = s; live[id]?.progress = 0
        case .progress(let id, let p):
            // at most one redraw per percentage point: the event arrives for every frame
            if let old = live[id]?.progress, abs(p - old) < 0.01, p < 1 { return }
            live[id]?.progress = p
        case .finished(let j):
            live[j.originalId] = nil
            if let i = jobs.firstIndex(where: { $0.originalId == j.originalId }) { jobs[i] = j } else { jobs.append(j) }
        }
    }

    func refreshJobs() async { jobs = await store.all() }

    /// Anonymous report of the current batch (or of the whole registry) to the clipboard, for a GitHub issue.
    func copyDiagnostics() async {
        if jobs.isEmpty { await refreshJobs() }
        let list = batchJobs.isEmpty ? jobs : batchJobs
        let excluded = (summary?.skipped ?? [:]).reduce(into: [String: Int]()) { $0[$1.key.rawValue, default: 0] += $1.value }
        let report = DiagnosticReport.make(jobs: list, appVersion: AppInfo.version, excluded: excluded)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        message = String(localized: "Diagnostic report copied: it contains no file names, dates, places or identifiers. Paste it into your GitHub issue.")
    }

    // MARK: - cleanup

    /// Jobs of the current batch.
    var batchJobs: [Job] { jobs.filter { $0.batch != nil && $0.batch == currentBatch } }
    var verifiedJobs: [Job] { batchJobs.filter { $0.state == .verified } }
    /// Originals in "Recently Deleted" without a compressed copy in the library, in any batch:
    /// they must be recovered, so "Recently Deleted" must not be emptied. An original already restored does not count.
    /// Recomputed on every registry update, with a single query to Photos.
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

    /// Space already freed (originals deleted) and savings still potential (verified copies).
    var freedBytes: Int64 { batchJobs.filter { $0.state == .originalDeleted }.reduce(0) { $0 + $1.savedBytes } }
    var potentialBytes: Int64 { batchJobs.filter { $0.state == .verified || $0.state == .checkedLocally }.reduce(0) { $0 + $1.savedBytes } }

    func deleteOriginals(batch explicit: String? = nil) async {
        // never during an analysis: `reconcile` would overwrite the states deletion is setting;
        // never on a paused batch (after "Pause" and "Re-analyze" the app is ready again with the batch half done)
        guard let batch = explicit ?? currentBatch, !cleaning, !scanning, !isPhotoBusy, isComplete(batch) else { return }
        cleaning = true
        defer { cleaning = false }
        do {
            lastDeletedCount = try await OriginalsCleaner.deleteVerifiedOriginals(store: store, batch: batch)
        } catch {
            message = String(localized: "Deletion not completed: \(error.localizedDescription)")
        }
        await refreshJobs()
    }

    func collectOriginals(batch explicit: String? = nil) async {
        guard let batch = explicit ?? currentBatch, !cleaning, !scanning, !isPhotoBusy, isComplete(batch) else { return }
        cleaning = true
        defer { cleaning = false }
        do {
            let n = try await OriginalsCleaner.collectForReview(store: store, batch: batch)
            message = String(localized: "Originals collected in the album \"\(OriginalsCleaner.reviewAlbumDisplayTitle)\": \(n).")
            await refreshJobs()
        } catch {
            message = String(localized: "Album not created: \(error.localizedDescription)")
        }
    }

    // MARK: - Photo compression

    private func updatePhotoOverview() {
        photoOverview = PhotoOverviewSummary(library: photoLibrary, jobs: photoJobs)
    }

    var canUsePhotos: Bool {
        guard !isPhotoBusy, !cleaning, !scanning else { return false }
        switch phase {
        case .ready, .finished: return true
        default: return false
        }
    }

    func scanPhotos() async {
        guard canUsePhotos else { return }
        isPhotoBusy = true
        defer { isPhotoBusy = false }
        await loadPhotoLibrary()
    }

    private func loadPhotoLibrary() async {
        let scanID = UUID()
        photoScanID = scanID
        photoScanProgress = 0
        defer {
            photoScanID = nil
            photoScanProgress = nil
        }
        do {
            photoJobs = try await photoCompression.jobs()
            photoJobsLoaded = true
            photoLibrary = try await photoCompression.libraryIndex { [weak self] examined, total in
                let progress = total == 0 ? 1 : Double(examined) / Double(total)
                Task { @MainActor [weak self] in
                    guard let self, self.photoScanID == scanID,
                          let current = self.photoScanProgress, progress > current else { return }
                    self.photoScanProgress = progress
                }
            }
            selectedPhotoIDs.formIntersection(photoLibrary.bySize.map(\.id))
            photoScanComplete = true
            photoScanError = nil
            photoReview = nil
        } catch is CancellationError {
            return
        } catch {
            photoScanComplete = false
            photoScanError = error.localizedDescription
        }
    }

    func refreshPhotoJobs() async {
        defer { photoJobsLoaded = true }
        do { photoJobs = try await photoCompression.jobs() }
        catch { message = error.localizedDescription }
    }

    func compressPhotos(_ selected: [PhotoCandidate]) async {
        guard canUsePhotos, !selected.isEmpty else { return }
        selectedPhotoIDs.subtract(selected.map(\.id))
        isPhotoBusy = true
        photoStopRequested = false
        photoReview = nil
        photoProgress = (0, selected.count)
        navigation.showActivity(.running)
        let run = UUID()
        photoRunID = run
        defer {
            photoRunID = nil
            photoTask = nil
            photoProgress = nil
            photoStopRequested = false
            isPhotoBusy = false
            navigation.finishPhotoRun()
        }
        let engine = photoCompression
        let task = Task {
            try await engine.run(selected) { [self] done, total in
                Task { @MainActor in
                    guard self.photoRunID == run, done >= (self.photoProgress?.done ?? 0) else { return }
                    self.photoProgress = (done, total)
                }
            }
        }
        photoTask = task
        do {
            try await task.value
        } catch is CancellationError {
            // Queued photos and copies that still need verification remain in the photo registry.
        } catch {
            message = error.localizedDescription
        }
        await refreshPhotoJobs()
    }

    func stopPhotoCompression() {
        guard let photoTask else { return }
        photoStopRequested = true
        photoTask.cancel()
    }

    func reviewPhotoOriginals() async {
        guard canUsePhotos else { return }
        isPhotoBusy = true
        defer { isPhotoBusy = false }
        do {
            let review = try await photoCompression.prepareReview()
            photoReview = review
            guard review.count > 0 else {
                message = String(localized: "No photo originals are ready for review.")
                return
            }
            let title = review.title ?? PhotoKitPhotoLibrary.reviewAlbumTitle
            message = String(localized: "Open the album “\(title)” in Photos to review \(review.count) originals.")
            if let photos = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
                NSWorkspace.shared.open(photos)
            }
        } catch {
            message = error.localizedDescription
        }
    }

}

extension Int64 {
    var bytes: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
