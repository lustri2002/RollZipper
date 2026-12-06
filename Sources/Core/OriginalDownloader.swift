import Foundation
import Photos

public enum DownloadError: Error, CustomStringConvertible {
    case noVideoResource(String)
    case failed(String, Error)

    public var description: String {
        switch self {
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
        progress: ((Double) -> Void)? = nil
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
        options.progressHandler = { p in progress?(p) }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: dst, options: options) { error in
                if let error { cont.resume(throwing: DownloadError.failed(asset.localIdentifier, error)) }
                else { cont.resume() }
            }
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
