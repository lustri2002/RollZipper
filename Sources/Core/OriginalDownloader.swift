import Foundation
import Photos

public enum DownloadError: Error, CustomStringConvertible {
    case noVideoResource(String)
    case failed(String, Error)
    case stalled(TimeInterval)
    case tooLarge

    public var description: String {
        switch self {
        case .tooLarge: return String(localized: "The original photo is too large to process safely.")
        case .stalled(let t): return String(format: "download da iCloud fermo da %.0f s: interrotto", t)
        case .noVideoResource(let id): return "nessuna risorsa video originale per \(id)"
        case .failed(let id, let e): return "download fallito per \(id): \(e.localizedDescription)"
        }
    }
}

/// Downloads (from iCloud too) an asset's ORIGINAL video resource through PhotoKit (SPEC FR-4).
public enum OriginalDownloader {

    /// The original resource: `.video` (never `.fullSizeVideo`, which is the edited version).
    public static func originalVideoResource(for asset: PHAsset) -> PHAssetResource? {
        PHAssetResource.assetResources(for: asset).first { $0.type == .video }
    }

    /// Downloads the original into `directory`. If the file already exists with the same size, it is reused.
    public static func download(
        asset: PHAsset,
        to directory: URL,
        stallTimeout: TimeInterval = 180,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        guard let resource = originalVideoResource(for: asset) else {
            throw DownloadError.noVideoResource(asset.localIdentifier)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeId = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
        let ext = (resource.originalFilename as NSString).pathExtension
        let dst = directory.appendingPathComponent("\(safeId).\(ext.isEmpty ? "mov" : ext)")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: dst.path),
           let size = attrs[.size] as? Int64, size > 0,
           size == resource.fileSizeIfKnown {
            return dst
        }
        return try await download(resource: resource, assetID: asset.localIdentifier, to: dst,
                                  stallTimeout: stallTimeout, progress: progress)
    }

    /// Streams an explicitly chosen resource. Photo imports use a byte limit instead of private size metadata.
    static func download(resource: PHAssetResource, assetID: String, to dst: URL, maxBytes: Int64? = nil,
                         stallTimeout: TimeInterval = 180, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: dst)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        // a download that makes no progress for `stallTimeout` seconds is stopped (I11): without this
        // a video stuck on iCloud stops the job forever
        let watch = StallWatch()
        options.progressHandler = { p in watch.touch(); progress?(p) }

        FileManager.default.createFile(atPath: dst.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dst)
        defer { try? handle.close() }

        let manager = PHAssetResourceManager.default()
        let watchdog = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if watch.idleSeconds > stallTimeout, let id = watch.stall() { manager.cancelDataRequest(id) }
            }
        }
        defer { watchdog.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let id = manager.requestData(for: resource, options: options, dataReceivedHandler: { data in
                    watch.touch()
                    guard watch.writeError == nil else { return }
                    do {
                        if let maxBytes, try handle.offset() + UInt64(data.count) > UInt64(maxBytes) {
                            throw DownloadError.tooLarge
                        }
                        try handle.write(contentsOf: data)
                    } catch {
                        watch.fail(error)
                        if let requestID = watch.requestID { manager.cancelDataRequest(requestID) }
                    }
                }, completionHandler: { error in
                    if watch.stalled { cont.resume(throwing: DownloadError.stalled(stallTimeout)) }
                    else if let e = watch.writeError ?? error { cont.resume(throwing: DownloadError.failed(assetID, e)) }
                    else { cont.resume() }
                })
                watch.set(id)
                if Task.isCancelled || watch.writeError != nil { manager.cancelDataRequest(id) }
            }
        } onCancel: {
            if let id = watch.requestID { manager.cancelDataRequest(id) }
        }
        try Task.checkCancellation()
        return dst
    }
}

extension PHAssetResource {
    /// Size of the original if known. Uses an undocumented KVC key: to be replaced before release.
    public var fileSizeIfKnown: Int64? {
        (value(forKey: "fileSize") as? NSNumber)?.int64Value
    }
}

/// State shared between PhotoKit's callbacks and the stall check.
final class StallWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    private var id: PHAssetResourceDataRequestID?
    private var didStall = false
    private var error: Error?

    func touch() { lock.withLock { last = Date() } }
    func set(_ id: PHAssetResourceDataRequestID) { lock.withLock { self.id = id; last = Date() } }
    func fail(_ e: Error) { lock.withLock { if error == nil { error = e } } }
    var idleSeconds: TimeInterval { lock.withLock { Date().timeIntervalSince(last) } }
    var requestID: PHAssetResourceDataRequestID? { lock.withLock { id } }
    var stalled: Bool { lock.withLock { didStall } }
    var writeError: Error? { lock.withLock { error } }
    /// Marks the stall only once and returns the request to cancel.
    func stall() -> PHAssetResourceDataRequestID? {
        lock.withLock {
            guard !didStall, let id else { return nil }
            didStall = true
            return id
        }
    }
}
