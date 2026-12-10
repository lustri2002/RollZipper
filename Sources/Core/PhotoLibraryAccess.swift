import Foundation
import Photos
import UniformTypeIdentifiers

struct PhotoKitPhotoLibrary: PhotoLibraryAccess {
    static var reviewAlbumTitle: String { String(localized: "RollZipper — Photo Originals to Review") }

    func scan(progress: @escaping @Sendable (Int, Int) -> Void) async throws -> PhotoLibraryScan {
        try Self.requireAccess()
        let options = LibraryWriter.includingHidden
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        let collection = PHAsset.fetchAssets(with: .image, options: options)
        let total = collection.count
        var scan = PhotoLibraryScan()
        collection.enumerateObjects { asset, index, stop in
            if Task.isCancelled { stop.pointee = true; return }
            let examined = index + 1
            defer {
                if examined < total, examined.isMultiple(of: 200) { progress(examined, total) }
            }
            guard let resource = Self.resource(asset, excluding: { scan.exclusions[$0, default: 0] += 1 }) else { return }
            let identifier = resource.uniformTypeIdentifier
            guard let format = Self.format(identifier) else {
                scan.exclusions[Self.formatExclusion(identifier), default: 0] += 1
                return
            }
            scan.candidates.append(PhotoCandidate(id: asset.localIdentifier, filename: resource.originalFilename, format: format,
                                                  width: asset.pixelWidth, height: asset.pixelHeight,
                                                  originalBytes: Self.originalBytes(resource), creationDate: asset.creationDate))
        }
        try Task.checkCancellation()
        progress(total, total)
        return scan
    }

    func snapshot(_ id: String, reviewAlbum: String?) async throws -> PhotoAssetSnapshot? {
        try Self.requireAccess()
        return Self.current(id, reviewAlbum: reviewAlbum)
    }

    func download(_ id: String, into folder: URL, maxBytes: Int64) async throws -> URL {
        try Self.requireAccess()
        guard let asset = LibraryWriter.fetchAsset(localIdentifier: id), let resource = Self.resource(asset) else {
            throw PhotoCompressionError.changed
        }
        let target = folder.appendingPathComponent(UUID().uuidString)
        return try await OriginalDownloader.download(resource: resource, assetID: id, to: target, maxBytes: maxBytes)
    }

    func importCopy(_ file: URL, named filename: String, from original: PhotoAssetSnapshot, reviewAlbum: String?,
                    record: @escaping @Sendable (String) throws -> Void) async throws -> String {
        try Self.requireAccess()
        try Task.checkCancellation()
        let outcome = ImportOutcome()
        try await PHPhotoLibrary.shared().performChanges {
            guard Self.current(original.id, reviewAlbum: reviewAlbum) == original,
                  let asset = LibraryWriter.fetchAsset(localIdentifier: original.id) else { return }
            let albums = Self.albums(asset, excluding: reviewAlbum)
            guard Set(albums.map(\.localIdentifier)) == original.albums else { return }

            let request = PHAssetCreationRequest.forAsset()
            guard let placeholder = request.placeholderForCreatedAsset else { return }
            do { try record(placeholder.localIdentifier) }
            catch { outcome.recordFailed = true; return }

            let options = PHAssetResourceCreationOptions()
            options.originalFilename = filename
            options.uniformTypeIdentifier = UTType.heic.identifier
            options.shouldMoveFile = false
            request.addResource(with: .photo, fileURL: file, options: options)
            request.creationDate = original.created
            request.location = asset.location
            request.isFavorite = original.favorite
            request.isHidden = original.hidden
            for album in albums {
                PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
            }
            outcome.id = placeholder.localIdentifier
        }
        if outcome.recordFailed { throw PhotoCompressionError.journal }
        guard let id = outcome.id else { throw PhotoCompressionError.changed }
        return id
    }

    func createReviewAlbum() async throws -> String {
        try Self.requireAccess()
        let outcome = ImportOutcome()
        let title = Self.reviewAlbumTitle
        try await PHPhotoLibrary.shared().performChanges {
            outcome.id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id = outcome.id else { throw PhotoCompressionError.reviewAlbum }
        return id
    }

    func refreshReview(_ id: String, pairs: [PhotoReviewPair]) async throws -> PhotoReview? {
        try Self.requireAccess()
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else {
            return nil
        }
        let outcome = ReviewOutcome()
        try await PHPhotoLibrary.shared().performChanges {
            guard let request = PHAssetCollectionChangeRequest(for: album) else { return }
            var valid: [String: PHAsset] = [:]
            for pair in pairs {
                guard let asset = LibraryWriter.fetchAsset(localIdentifier: pair.original.id),
                      Self.snapshot(asset, reviewAlbum: id) == pair.original,
                      Self.current(pair.copy.id, reviewAlbum: id) == pair.copy else { continue }
                valid[asset.localIdentifier] = asset
            }
            let originalIDs = Set(valid.keys)
            var stale: [PHAsset] = []
            let current = PHAsset.fetchAssets(in: album, options: LibraryWriter.includingHidden)
            current.enumerateObjects { asset, _, _ in
                if valid.removeValue(forKey: asset.localIdentifier) == nil { stale.append(asset) }
            }
            if !stale.isEmpty { request.removeAssets(stale as NSArray) }
            if !valid.isEmpty { request.addAssets(Array(valid.values) as NSArray) }
            outcome.originalIDs = originalIDs
        }
        guard let originalIDs = outcome.originalIDs else { throw PhotoCompressionError.reviewAlbum }
        return PhotoReview(title: album.localizedTitle, originalIDs: originalIDs)
    }

    private static func requireAccess() throws {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
            throw PhotoCompressionError.permission
        }
    }

    private static func originalBytes(_ resource: PHAssetResource) -> Int64? {
        #if compiler(>=6.4)
        if #available(macOS 27, *), let bytes = resource.dataSize, bytes > 0 { return Int64(bytes) }
        #endif
        return nil
    }

    private static func format(_ identifier: String) -> PhotoCandidate.Format? {
        switch identifier {
        case UTType.jpeg.identifier: return .jpeg
        case UTType.png.identifier: return .png
        default: return nil
        }
    }

    private static func formatExclusion(_ identifier: String) -> PhotoExclusionReason {
        guard let type = UTType(identifier) else { return .otherFormat }
        if type.conforms(to: .heic) || type.conforms(to: .heif) { return .heif }
        if type.conforms(to: .rawImage) { return .raw }
        return .otherFormat
    }

    private static func resource(_ asset: PHAsset, excluding: (PhotoExclusionReason) -> Void = { _ in }) -> PHAssetResource? {
        guard asset.mediaType == .image, asset.sourceType == .typeUserLibrary else {
            excluding(.externalSource)
            return nil
        }
        guard !asset.mediaSubtypes.contains(.photoLive) else {
            excluding(.livePhoto)
            return nil
        }
        guard asset.burstIdentifier == nil else {
            excluding(.burst)
            return nil
        }
        let resources = PHAssetResource.assetResources(for: asset)
        guard resources.count == 1, let resource = resources.first, resource.type == .photo else {
            excluding(.unsupportedResources)
            return nil
        }
        return resource
    }

    private static func current(_ id: String, reviewAlbum: String?) -> PhotoAssetSnapshot? {
        guard let asset = LibraryWriter.fetchAsset(localIdentifier: id) else { return nil }
        return snapshot(asset, reviewAlbum: reviewAlbum)
    }

    private static func snapshot(_ asset: PHAsset, reviewAlbum: String?) -> PhotoAssetSnapshot? {
        guard let modified = asset.modificationDate, let resource = resource(asset) else { return nil }
        let location = asset.location.map {
            PhotoLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, altitude: $0.altitude)
        }
        return PhotoAssetSnapshot(id: asset.localIdentifier, modified: modified, filename: resource.originalFilename,
                                  type: resource.uniformTypeIdentifier, width: asset.pixelWidth, height: asset.pixelHeight,
                                  created: asset.creationDate, location: location, favorite: asset.isFavorite,
                                  hidden: asset.isHidden, albums: Set(albums(asset, excluding: reviewAlbum).map(\.localIdentifier)))
    }

    private static func albums(_ asset: PHAsset, excluding reviewAlbum: String?) -> [PHAssetCollection] {
        LibraryWriter.userAlbums(containing: asset).filter { $0.localIdentifier != reviewAlbum && $0.canPerform(.addContent) }
    }

    /// Written inside the Photos change block and read only after it finishes.
    private final class ImportOutcome: @unchecked Sendable {
        var id: String?
        var recordFailed = false
    }

    private final class ReviewOutcome: @unchecked Sendable {
        var originalIDs: Set<String>?
    }
}
