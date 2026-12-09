import CoreLocation
import Foundation
import Photos

/// Snapshot of an asset's metadata, to compare the original and the compressed copy (SPEC FR-11).
public struct AssetSnapshot: Codable {
    public var localIdentifier: String
    public var originalFilename: String?
    public var creationDate: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var isFavorite: Bool
    public var isHidden: Bool
    public var albums: [String]          // titles (for reports)
    public var albumIds: [String] = []   // identifiers: two same-named albums stay distinct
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

/// Options for creating the compressed copy in Photos.
public struct CreationOptions {
    /// Sets `creationDate` explicitly from the original (variant A) or lets Photos
    /// read it from the file's metadata (variant B). Used by the R1 time zone spike.
    public var setCreationDateExplicitly = true
    /// Sets the location explicitly from the original (R3).
    public var setLocationExplicitly = true
    /// Album aggiuntivo (es. "Test") oltre a quelli dell'originale.
    public var extraAlbumTitle: String?
    /// Additional album already resolved (preferred to the title: avoids same-named albums created in parallel).
    public var extraAlbum: PHAssetCollection?
    /// Called **inside** the request, before the commit, with the copy's id (import journal).
    public var onPlaceholder: ((String) -> Void)?
    public init() {}
}

public enum LibraryWriter {

    public static func fetchAsset(localIdentifier: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: includingHidden).firstObject
    }

    /// Fetch options that include hidden videos (excluded by default).
    public static var includingHidden: PHFetchOptions {
        let o = PHFetchOptions(); o.includeHiddenAssets = true; return o
    }

    /// PhotoKit local identifier from the UUID shown by osxphotos.
    public static func localIdentifier(fromUUID uuid: String) -> String { "\(uuid)/L0/001" }

    /// User albums (editable) that contain the asset.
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

    /// Creates a new video asset in Photos from the compressed file, copying from the original the metadata
    /// that public APIs can handle. Returns the new asset's localIdentifier. Deletes nothing.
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
