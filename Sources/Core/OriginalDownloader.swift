import Foundation
import Photos

public enum DownloadError: Error, CustomStringConvertible {
    case noVideoResource(String)
    case failed(String, Error)
    case stalled(TimeInterval)

    public var description: String {
        switch self {
        case .stalled(let t): return String(format: "download da iCloud fermo da %.0f s: interrotto", t)
        case .noVideoResource(let id): return "nessuna risorsa video originale per \(id)"
        case .failed(let id, let e): return "download fallito per \(id): \(e.localizedDescription)"
        }
    }
}

/// Scarica (anche da iCloud) la risorsa video ORIGINALE di un asset tramite PhotoKit (SPEC RF-4).
public enum OriginalDownloader {

    /// La risorsa originale: `.video` (mai `.fullSizeVideo`, che è la versione modificata).
    public static func originalVideoResource(for asset: PHAsset) -> PHAssetResource? {
        PHAssetResource.assetResources(for: asset).first { $0.type == .video }
    }

    /// Scarica l'originale in `directory`. Se il file esiste già con la stessa dimensione, lo riusa.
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
        try? FileManager.default.removeItem(at: dst)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        // un download che non avanza per `stallTimeout` secondi viene interrotto (I11): senza questo
        // un video bloccato su iCloud ferma il lavoro per sempre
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
                    do { try handle.write(contentsOf: data) } catch { watch.fail(error) }
                }, completionHandler: { error in
                    if watch.stalled { cont.resume(throwing: DownloadError.stalled(stallTimeout)) }
                    else if let e = watch.writeError ?? error { cont.resume(throwing: DownloadError.failed(asset.localIdentifier, e)) }
                    else { cont.resume() }
                })
                watch.set(id)
            }
        } onCancel: {
            if let id = watch.requestID { manager.cancelDataRequest(id) }
        }
        return dst
    }
}

extension PHAssetResource {
    /// Dimensione dell'originale se nota. Usa una chiave KVC non documentata: va sostituita prima del rilascio.
    public var fileSizeIfKnown: Int64? {
        (value(forKey: "fileSize") as? NSNumber)?.int64Value
    }
}

/// Stato condiviso tra i callback di PhotoKit e il controllo di stallo.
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
    /// Segna lo stallo una sola volta e restituisce la richiesta da annullare.
    func stall() -> PHAssetResourceDataRequestID? {
        lock.withLock {
            guard !didStall, let id else { return nil }
            didStall = true
            return id
        }
    }
}
