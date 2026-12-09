import Foundation
import Photos

/// The app used to be called OSxPhotoCompressor. Everything needed to find the data created under the
/// old name is here: registry, preferences (including the ids of the albums the app created), albums in Photos
/// and the marker written into copies already imported.
public enum LegacyName {
    /// Marker of copies created under the old name: ignored in the metadata comparison like the new one.
    static let sourceKey = "com.osxphotocompressor.source"
    static let supportFolderName = "OSxPhotoCompressor"
    static let defaultsDomain = "com.osxphotocompressor.OSxPhotoCompressor"
    /// Noted once the preferences migration is done, so they are not copied again at every launch.
    static let migratedKey = "migratedFromOSxPhotoCompressor"
    static let albumTitles = [
        "OSxPhotoCompressor — Originali sostituiti": OriginalsCleaner.reviewAlbumTitle,
        "OSxPhotoCompressor — Prova": OriginalsCleaner.testAlbumTitle,
    ]

    /// The app's data folder inside `base` (Application Support, or the temporary folder). If only the one with
    /// the old name exists it moves it; if the move fails it keeps using the old one, so the
    /// registry is not lost. If both exist and the new one has no registry yet (`jobs.json`), it
    /// moves there the old one's files it does not have yet; otherwise the new one wins and the old one is left alone.
    static func supportDirectory(in base: URL, newName: String) -> URL {
        let fm = FileManager.default
        let new = base.appendingPathComponent(newName, isDirectory: true)
        let old = base.appendingPathComponent(supportFolderName, isDirectory: true)
        guard fm.fileExists(atPath: old.path) else { return new }
        guard fm.fileExists(atPath: new.path) else {
            do { try fm.moveItem(at: old, to: new); return new } catch { return old }
        }
        guard !fm.fileExists(atPath: new.appendingPathComponent("jobs.json").path),
              fm.fileExists(atPath: old.appendingPathComponent("jobs.json").path) else { return new }
        do {
            // the registry last: until it has moved, the data is the old folder's
            let names = try fm.contentsOfDirectory(atPath: old.path)
            for name in names.filter({ $0 != "jobs.json" }) + names.filter({ $0 == "jobs.json" })
            where !fm.fileExists(atPath: new.appendingPathComponent(name).path) {
                try fm.moveItem(at: old.appendingPathComponent(name), to: new.appendingPathComponent(name))
            }
        } catch {
            // half-done move: the folder where the registry is gets used
            return fm.fileExists(atPath: new.appendingPathComponent("jobs.json").path) ? new : old
        }
        // deleted only if it is left empty: a file with the same name in the new one is not lost
        if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
        return new
    }

    /// Copies into the app's preferences those saved under the old identifier, only once and without
    /// overwriting values already there. The ids of the albums the app created move under the new titles.
    public static func migrateDefaults(
        to defaults: UserDefaults = .standard,
        from legacy: [String: Any]? = nil   // nil: the preferences saved under the old identifier
    ) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        for (key, value) in legacy ?? UserDefaults.standard.persistentDomain(forName: defaultsDomain) ?? [:] {
            if key == OriginalsCleaner.technicalKey, let map = value as? [String: String] {
                // album by album: an album already created with the new name does not lose the others
                var merged = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
                for (title, id) in map where merged[albumTitles[title] ?? title] == nil { merged[albumTitles[title] ?? title] = id }
                defaults.set(merged, forKey: key)
            } else if defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: migratedKey)
    }

    /// Renames in Photos the albums the app created that still have the old title or the other language's one.
    /// They are recognized by id (never by title): a user album with the same name is left alone, and so is
    /// an app album the user renamed. If it fails it is retried at the next launch; the title is only for
    /// the user, the app finds albums by id.
    public static func renameAlbums(defaults: UserDefaults = .standard) async {
        let map = defaults.dictionary(forKey: OriginalsCleaner.technicalKey) as? [String: String] ?? [:]
        let keyById = Dictionary(map.filter { OriginalsCleaner.albumNames[$0.key] != nil }.map { ($0.value, $0.key) },
                                 uniquingKeysWith: { a, _ in a })
        guard !keyById.isEmpty else { return }
        var pending: [(PHAssetCollection, String)] = []
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: Array(keyById.keys), options: nil).enumerateObjects { c, _, _ in
            if let key = keyById[c.localIdentifier], let title = c.localizedTitle,
               let new = renamedTitle(current: title, key: key, english: AppLanguage.isEnglish) {
                pending.append((c, new))
            }
        }
        guard !pending.isEmpty else { return }
        let todo = pending
        try? await PHPhotoLibrary.shared().performChanges {
            for (c, title) in todo { PHAssetCollectionChangeRequest(for: c)?.title = title }
        }
    }

    /// New title for the app's album with key `key` that is now called `current`: nil if it already has the right
    /// title or if it has none of the titles the app gives (the user renamed it).
    static func renamedTitle(current: String, key: String, english: Bool) -> String? {
        let known = (OriginalsCleaner.albumNames[key]?.all ?? [key]) + albumTitles.filter { $0.value == key }.map(\.key)
        let target = OriginalsCleaner.displayTitle(key, english: english)
        return known.contains(current) && current != target ? target : nil
    }
}
