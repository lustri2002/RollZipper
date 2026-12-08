import AppKit
import Photos

/// Miniature dei video prese da Foto. **Mai** un download da iCloud (`isNetworkAccessAllowed = false`):
/// se la miniatura non è sul Mac, la cella mostra un segnaposto.
@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    /// Lato in pixel delle miniature richieste: basta per celle fino a 180 pt su schermi Retina.
    static let pixelSize = CGSize(width: 360, height: 360)

    private let manager = PHCachingImageManager()
    private let cache = NSCache<NSString, NSImage>()
    private var assets: [String: PHAsset] = [:]
    private let options: PHImageRequestOptions = {
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = false
        o.deliveryMode = .highQualityFormat
        o.resizeMode = .fast
        o.isSynchronous = false
        o.version = .current
        return o
    }()

    private init() { cache.countLimit = 500 }

    func image(for localIdentifier: String) async -> NSImage? {
        if let hit = cache.object(forKey: localIdentifier as NSString) { return hit }
        guard let asset = asset(for: localIdentifier) else { return nil }
        let manager = self.manager, options = self.options
        let request = RequestBox(manager: manager)
        let image: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<NSImage?, Never>) in
                request.start(cont)
                let id = manager.requestImage(for: asset, targetSize: Self.pixelSize, contentMode: .aspectFill, options: options) { img, info in
                    if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                    request.finish(img)
                }
                request.set(id)
            }
        } onCancel: {
            request.cancel()
        }
        if let image { cache.setObject(image, forKey: localIdentifier as NSString) }
        return image
    }

    private func asset(for id: String) -> PHAsset? {
        if let a = assets[id] { return a }
        // come l'analisi: anche i video nascosti (le opzioni predefinite li escludono)
        let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: LibraryWriter.includingHidden).firstObject
        assets[id] = a
        return a
    }
}

/// Stato di una richiesta condiviso tra il gestore di Foto e l'annullamento del `Task`:
/// la continuazione riprende una sola volta, con l'immagine o con nil se la cella è sparita.
private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private let manager: PHImageManager
    private var id: PHImageRequestID?
    private var cont: CheckedContinuation<NSImage?, Never>?
    private var cancelled = false

    init(manager: PHImageManager) { self.manager = manager }

    func start(_ c: CheckedContinuation<NSImage?, Never>) {
        lock.lock(); let alreadyCancelled = cancelled; if !alreadyCancelled { cont = c }; lock.unlock()
        if alreadyCancelled { c.resume(returning: nil) }
    }

    func set(_ id: PHImageRequestID) {
        lock.lock(); self.id = id; let c = cancelled; lock.unlock()
        if c { manager.cancelImageRequest(id) }
    }

    func finish(_ image: NSImage?) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: image)
    }

    func cancel() {
        lock.lock(); cancelled = true; let id = self.id; let c = cont; cont = nil; lock.unlock()
        if let id { manager.cancelImageRequest(id) }
        c?.resume(returning: nil)
    }
}
