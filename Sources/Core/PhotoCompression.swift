import CryptoKit
import Darwin
import Foundation

struct PhotoCandidate: Codable, Equatable, Identifiable, Sendable {
    enum Format: String, Codable, Sendable { case jpeg = "JPEG", png = "PNG" }
    let id: String
    let filename: String
    let format: Format
    let width: Int
    let height: Int
    var originalBytes: Int64? = nil
    var creationDate: Date? = nil
}

struct PhotoLocation: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let altitude: Double

    func matches(_ other: Self) -> Bool {
        abs(latitude - other.latitude) <= 0.0001 && abs(longitude - other.longitude) <= 0.0001
            && abs(altitude - other.altitude) <= 1
    }
}

struct PhotoAssetSnapshot: Codable, Equatable, Sendable {
    let id: String
    let modified: Date
    let filename: String
    let type: String
    let width: Int
    let height: Int
    let created: Date?
    let location: PhotoLocation?
    let favorite: Bool
    let hidden: Bool
    let albums: Set<String>

    var heicFilename: String { (filename as NSString).deletingPathExtension + ".heic" }

    func matchesCopy(_ copy: Self) -> Bool {
        let datesMatch = created.map { date in copy.created.map { abs($0.timeIntervalSince(date)) <= 1 } ?? false }
            ?? (copy.created == nil)
        let locationsMatch = location.map { coordinates in copy.location.map { coordinates.matches($0) } ?? false }
            ?? (copy.location == nil)
        return copy.id != id && copy.type == "public.heic" && copy.filename == heicFilename
            && width == copy.width && height == copy.height && datesMatch && locationsMatch
            && favorite == copy.favorite && hidden == copy.hidden && albums == copy.albums
    }
}

struct PhotoReviewPair: Sendable {
    let original: PhotoAssetSnapshot
    let copy: PhotoAssetSnapshot
}

struct PhotoReview: Sendable {
    let title: String?
    let originalIDs: Set<String>
    var count: Int { originalIDs.count }
}

protocol PhotoLibraryAccess: Sendable {
    func scan(progress: @escaping @Sendable (Int, Int) -> Void) async throws -> PhotoLibraryScan
    func snapshot(_ id: String, reviewAlbum: String?) async throws -> PhotoAssetSnapshot?
    func download(_ id: String, into folder: URL, maxBytes: Int64) async throws -> URL
    func importCopy(_ file: URL, named filename: String, from original: PhotoAssetSnapshot, reviewAlbum: String?,
                    record: @escaping @Sendable (String) throws -> Void) async throws -> String
    func createReviewAlbum() async throws -> String
    /// Reconcile membership after rechecking the passed pairs. Nil means the saved album is missing.
    func refreshReview(_ id: String, pairs: [PhotoReviewPair]) async throws -> PhotoReview?
}

enum PhotoCompressionError: LocalizedError {
    case busy, permission, changed, importedContent, unresolved, journal, reviewAlbum, space

    var errorDescription: String? {
        switch self {
        case .busy: return String(localized: "Photo compression is already in progress.")
        case .permission: return String(localized: "Photo compression requires full access to Photos.")
        case .changed: return String(localized: "The original photo is unavailable or has changed.")
        case .importedContent: return String(localized: "The imported HEIC could not be verified in Photos.")
        case .unresolved: return String(localized: "An earlier import could not be resolved. Check Photos for the copy.")
        case .journal: return String(localized: "The photo import could not be recorded safely.")
        case .reviewAlbum: return String(localized: "The photo review album could not be updated.")
        case .space: return String(localized: "There is not enough temporary space to verify the photo.")
        }
    }
}

struct PhotoJob: Codable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case queued, prepared, imported, verified, skipped, failed

        var label: String {
            switch self {
            case .queued: return String(localized: "Queued")
            case .prepared: return String(localized: "Import needs review")
            case .imported: return String(localized: "Copy awaiting verification")
            case .verified: return String(localized: "Verified at import")
            case .skipped: return String(localized: "Skipped")
            case .failed: return String(localized: "Failed")
            }
        }
    }

    var id: String { candidate.id }
    let candidate: PhotoCandidate
    var status = Status.queued
    var original: PhotoAssetSnapshot?
    var copy: PhotoAssetSnapshot?
    var copyID: String?
    var file: PhotoFileCheck?
    var message: String?
}

struct PhotoCompressionStore: Sendable {
    let directory: URL

    static var defaultDirectory: URL {
        JobStore.defaultURL().deletingLastPathComponent().appendingPathComponent("Photo compression", isDirectory: true)
    }

    func jobs() throws -> [PhotoJob] {
        let folder = directory.appendingPathComponent("jobs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .map { try read(PhotoJob.self, at: $0) }
            .sorted { ($0.candidate.filename, $0.id) < ($1.candidate.filename, $1.id) }
    }

    func save(_ job: PhotoJob) throws { try write(job, at: file(job.id, folder: "jobs")) }

    func recordPlaceholder(_ id: String, for original: String) throws {
        try write(id, at: file(original, folder: "imports"))
    }

    func placeholder(for original: String) throws -> String? { try readIfPresent(file(original, folder: "imports")) }

    func clearPlaceholder(for original: String) {
        try? FileManager.default.removeItem(at: file(original, folder: "imports"))
    }

    func reviewAlbum() throws -> String? { try readIfPresent(directory.appendingPathComponent("review-album.json")) }

    func saveReviewAlbum(_ id: String) throws { try write(id, at: directory.appendingPathComponent("review-album.json")) }

    func lock() throws -> FileHandle {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("batch.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            try? handle.close()
            throw PhotoCompressionError.busy
        }
        return handle
    }

    private func file(_ id: String, folder: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        return directory.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
    }

    private func read<T: Decodable>(_ type: T.Type, at file: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: file))
    }

    private func readIfPresent<T: Decodable>(_ file: URL) throws -> T? {
        do { return try read(T.self, at: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func write<T: Encodable>(_ value: T, at file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}

actor PhotoCompression {
    typealias Encoder = @Sendable (URL, URL) throws -> PhotoFileCheck
    static let maximumFileBytes: Int64 = 256_000_000
    private let library: any PhotoLibraryAccess
    private let store: PhotoCompressionStore
    private let workRoot: URL
    private let encode: Encoder
    private var running = false

    init(library: any PhotoLibraryAccess, store: PhotoCompressionStore,
         workRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("RollZipper-HEIC", isDirectory: true),
         encode: @escaping Encoder = { try PhotoHEIC.encode($0, to: $1) }) {
        self.library = library
        self.store = store
        self.workRoot = workRoot
        self.encode = encode
    }

    func libraryIndex(progress: @escaping @Sendable (Int, Int) -> Void) async throws -> PhotoLibraryIndex {
        let scan = try await library.scan(progress: progress)
        return PhotoLibraryIndex(scan.candidates, exclusions: scan.exclusions)
    }
    func jobs() throws -> [PhotoJob] { try store.jobs() }

    func run(_ selected: [PhotoCandidate], progress: @Sendable (Int, Int) -> Void) async throws {
        guard !running else { throw PhotoCompressionError.busy }
        let lock = try store.lock()
        running = true
        defer { running = false; try? lock.close() }
        var entries = Dictionary(uniqueKeysWithValues: try store.jobs().map { ($0.id, $0) })
        let reviewAlbum = try store.reviewAlbum()

        // Deduplicate repeated selections and persist queued inputs before starting any downloads.
        var queue: [String] = []
        var seen = Set<String>()
        for candidate in selected where seen.insert(candidate.id).inserted {
            if let job = entries[candidate.id], job.status == .verified { continue }
            let job = entries[candidate.id] ?? PhotoJob(candidate: candidate)
            try store.save(job)
            entries[job.id] = job
            queue.append(job.id)
        }
        try cleanTemporaryFiles()
        progress(0, queue.count)
        for (index, id) in queue.enumerated() {
            try Task.checkCancellation()
            guard let job = entries[id] else { continue }
            try await process(job, reviewAlbum: reviewAlbum)
            progress(index + 1, queue.count)
        }
    }

    private func process(_ initial: PhotoJob, reviewAlbum: String?) async throws {
        let folder = workRoot.appendingPathComponent("job-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var job = initial
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if job.status == .prepared {
                guard let id = try store.placeholder(for: job.id) else { throw PhotoCompressionError.unresolved }
                job.copyID = id
                job.status = .imported
                try store.save(job)
                store.clearPlaceholder(for: job.id)
            }
            if job.status != .imported {
                try await encodeAndImport(&job, folder: folder, reviewAlbum: reviewAlbum)
            }
            try await verify(&job, folder: folder, reviewAlbum: reviewAlbum)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            job.message = error.localizedDescription
            if job.status != .prepared && job.status != .imported {
                job.status = error is PhotoHEICError ? .skipped : .failed
            }
            try store.save(job)
        }
    }

    private func encodeAndImport(_ job: inout PhotoJob, folder: URL, reviewAlbum: String?) async throws {
        guard let original = try await library.snapshot(job.id, reviewAlbum: reviewAlbum),
              original.type == "public.jpeg" || original.type == "public.png" else { throw PhotoCompressionError.changed }
        guard let free = DiskBudget.freeSpace(folder),
              free > 2_000_000_000 + Self.maximumFileBytes * 3 else { throw PhotoCompressionError.space }
        let source = try await library.download(job.id, into: folder, maxBytes: Self.maximumFileBytes)
        let output = folder.appendingPathComponent("encoded.heic")
        let check = try encode(source, output)
        try Task.checkCancellation()
        guard try await library.snapshot(job.id, reviewAlbum: reviewAlbum) == original else { throw PhotoCompressionError.changed }
        let pending = PhotoJob(candidate: job.candidate, status: .prepared, original: original, file: check)
        try store.save(pending)
        job = pending

        let durable = store
        let originalID = original.id
        let copyID = try await library.importCopy(output, named: original.heicFilename, from: original, reviewAlbum: reviewAlbum) {
            try durable.recordPlaceholder($0, for: originalID)
        }
        var imported = job
        imported.status = .imported
        imported.copyID = copyID
        try store.save(imported)
        job = imported
        store.clearPlaceholder(for: job.id)
    }

    private func verify(_ job: inout PhotoJob, folder: URL, reviewAlbum: String?) async throws {
        guard let copyID = job.copyID, let original = job.original, let expected = job.file,
              try await library.snapshot(job.id, reviewAlbum: reviewAlbum) == original,
              let copy = try await library.snapshot(copyID, reviewAlbum: reviewAlbum),
              original.matchesCopy(copy) else { throw PhotoCompressionError.importedContent }
        let file = try await library.download(copyID, into: folder, maxBytes: expected.copyBytes)
        guard try PhotoHEIC.bytes(file) == expected.copyBytes,
              try PhotoHEIC.digest(file) == expected.digest,
              try await library.snapshot(copyID, reviewAlbum: reviewAlbum) == copy,
              try await library.snapshot(job.id, reviewAlbum: reviewAlbum) == original else {
            throw PhotoCompressionError.importedContent
        }
        var verified = job
        verified.status = .verified
        verified.copy = copy
        verified.message = nil
        try store.save(verified)
        job = verified
    }

    func prepareReview() async throws -> PhotoReview {
        guard !running else { throw PhotoCompressionError.busy }
        let lock = try store.lock()
        running = true
        defer { running = false; try? lock.close() }
        let pairs = try store.jobs().compactMap { job -> PhotoReviewPair? in
            guard job.status == .verified, let original = job.original, let copy = job.copy else { return nil }
            return PhotoReviewPair(original: original, copy: copy)
        }
        if let id = try store.reviewAlbum(), let review = try await library.refreshReview(id, pairs: pairs) {
            return review
        }
        // A missing album can mean that Photos opened another library. Re-create only if a verified pair is here.
        for pair in pairs {
            guard try await library.snapshot(pair.original.id, reviewAlbum: nil) == pair.original,
                  try await library.snapshot(pair.copy.id, reviewAlbum: nil) == pair.copy else { continue }
            let id = try await library.createReviewAlbum()
            try store.saveReviewAlbum(id)
            guard let review = try await library.refreshReview(id, pairs: pairs) else { throw PhotoCompressionError.reviewAlbum }
            return review
        }
        return PhotoReview(title: nil, originalIDs: [])
    }

    private func cleanTemporaryFiles() throws {
        try FileManager.default.createDirectory(at: workRoot, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: workRoot, includingPropertiesForKeys: nil)
        for file in files where file.lastPathComponent.hasPrefix("job-") {
            if UUID(uuidString: String(file.lastPathComponent.dropFirst(4))) != nil {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
