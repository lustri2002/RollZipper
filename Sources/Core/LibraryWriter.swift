import CoreLocation
import Foundation
import Photos

/// Fotografia dei metadati di un asset, per confrontare originale e copia compressa (SPEC RF-11).
public struct AssetSnapshot: Codable {
    public var localIdentifier: String
    public var originalFilename: String?
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var isFavorite: Bool
    public var isHidden: Bool
    public var albums: [String]          // titoli (per i report)
    public var albumIds: [String] = []   // identificatori: due album omonimi restano distinti
    public var durationSeconds: Double
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var fileSize: Int64?
    public var mediaSubtypes: UInt
    public var hasAdjustments: Bool

    public static func of(_ asset: PHAsset) -> AssetSnapshot {
        let res = OriginalDownloader.originalVideoResource(for: asset)
        return AssetSnapshot(
            localIdentifier: asset.localIdentifier,
            originalFilename: res?.originalFilename,
            creationDate: asset.creationDate,
            latitude: asset.location?.coordinate.latitude,
            longitude: asset.location?.coordinate.longitude,
            altitude: asset.location?.altitude,
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            albums: LibraryWriter.userAlbums(containing: asset).compactMap(\.localizedTitle).sorted(),
            albumIds: LibraryWriter.userAlbums(containing: asset).map(\.localIdentifier).sorted(),
            durationSeconds: asset.duration,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            fileSize: res?.fileSizeIfKnown,
            mediaSubtypes: asset.mediaSubtypes.rawValue,
            hasAdjustments: PHAssetResource.assetResources(for: asset).contains { $0.type == .fullSizeVideo || $0.type == .adjustmentData }
        )
    }
}

public enum LibraryWriterError: Error, CustomStringConvertible {
    case noPlaceholder
    case notFoundAfterCreation(String)
    public var description: String {
        switch self {
        case .noPlaceholder: return "PhotoKit non ha restituito il placeholder del nuovo asset"
        case .notFoundAfterCreation(let id): return "asset creato ma non ritrovato: \(id)"
        }
    }
}

/// Opzioni per la creazione della copia compressa in Foto.
public struct CreationOptions {
    /// Imposta esplicitamente `creationDate` dall'originale (variante A) oppure lascia che Foto
    /// la legga dai metadati del file (variante B). Serve allo spike R1 sul fuso orario.
    public var setCreationDateExplicitly = true
    /// Imposta esplicitamente la posizione dall'originale (R3).
    public var setLocationExplicitly = true
    /// Album aggiuntivo (es. "Test") oltre a quelli dell'originale.
    public var extraAlbumTitle: String?
    /// Album aggiuntivo già risolto (preferito al titolo: evita album omonimi creati in parallelo).
    public var extraAlbum: PHAssetCollection?
    /// Chiamata **dentro** la richiesta, prima del commit, con l'id della copia (diario delle importazioni).
    public var onPlaceholder: ((String) -> Void)?
    public init() {}
}

public enum LibraryWriter {

    public static func fetchAsset(localIdentifier: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: includingHidden).firstObject
    }

    /// Opzioni di fetch che includono i video nascosti (esclusi per impostazione predefinita).
    public static var includingHidden: PHFetchOptions {
        let o = PHFetchOptions(); o.includeHiddenAssets = true; return o
    }

    /// Identificatore locale PhotoKit dall'UUID mostrato da osxphotos.
    public static func localIdentifier(fromUUID uuid: String) -> String { "\(uuid)/L0/001" }

    /// Album utente (modificabili) che contengono l'asset.
    public static func userAlbums(containing asset: PHAsset) -> [PHAssetCollection] {
        var out: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
            .enumerateObjects { c, _, _ in
                if c.assetCollectionSubtype == .albumRegular { out.append(c) }
            }
        return out
    }

    public static func findOrCreateAlbum(title: String) async throws -> PHAssetCollection {
        let opts = PHFetchOptions()
        opts.predicate = NSPredicate(format: "title == %@", title)
        if let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: opts).firstObject {
            return existing
        }
        var placeholderId: String?
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            placeholderId = req.placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id = placeholderId,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
        else { throw LibraryWriterError.noPlaceholder }
        return album
    }

    /// Crea in Foto un nuovo asset video dal file compresso, copiando dall'originale i metadati
    /// gestibili con API pubbliche. Restituisce il localIdentifier del nuovo asset. Non elimina nulla.
    public static func createCompressedCopy(
        of original: PHAsset,
        fileURL: URL,
        originalFilename: String,
        options: CreationOptions = CreationOptions()
    ) async throws -> String {
        let albums = userAlbums(containing: original).filter { $0.canPerform(.addContent) }
        var extra = options.extraAlbum
        if extra == nil, let title = options.extraAlbumTitle { extra = try await findOrCreateAlbum(title: title) }

        var newId: String?
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let ro = PHAssetResourceCreationOptions()
            ro.originalFilename = originalFilename
            ro.shouldMoveFile = false
            req.addResource(with: .video, fileURL: fileURL, options: ro)

            if options.setCreationDateExplicitly { req.creationDate = original.creationDate }
            if options.setLocationExplicitly, let loc = original.location { req.location = loc }
            req.isFavorite = original.isFavorite
            req.isHidden = original.isHidden

            guard let ph = req.placeholderForCreatedAsset else { return }
            newId = ph.localIdentifier
            options.onPlaceholder?(ph.localIdentifier)
            for album in albums {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([ph] as NSArray)
            }
            if let extra { PHAssetCollectionChangeRequest(for: extra)?.addAssets([ph] as NSArray) }
        }
        guard let id = newId else { throw LibraryWriterError.noPlaceholder }
        guard fetchAsset(localIdentifier: id) != nil else { throw LibraryWriterError.notFoundAfterCreation(id) }
        return id
    }
}
