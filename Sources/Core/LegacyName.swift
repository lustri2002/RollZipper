import Foundation
import Photos

/// L'app si chiamava OSxPhotoCompressor. Qui c'è tutto ciò che serve a ritrovare i dati creati con il
/// vecchio nome: registro, preferenze (tra cui gli id degli album creati dall'app), album in Foto e il
/// contrassegno scritto nelle copie già importate.
public enum LegacyName {
    /// Contrassegno delle copie create con il vecchio nome: nel confronto dei metadati si ignora come quello nuovo.
    static let sourceKey = "com.osxphotocompressor.source"
    static let supportFolderName = "OSxPhotoCompressor"
    static let defaultsDomain = "com.osxphotocompressor.OSxPhotoCompressor"
    /// Si annota a migrazione delle preferenze fatta, per non ricopiarle a ogni avvio.
    static let migratedKey = "migratedFromOSxPhotoCompressor"
    static let albumTitles = [
        "OSxPhotoCompressor — Originali sostituiti": OriginalsCleaner.reviewAlbumTitle,
        "OSxPhotoCompressor — Prova": OriginalsCleaner.testAlbumTitle,
    ]

    /// Cartella dei dati dell'app dentro `base` (Application Support, o la cartella temporanea). Se c'è solo
    /// quella col vecchio nome la sposta; se lo spostamento non riesce continua a usare la vecchia, così il
    /// registro non va perso. Se ci sono tutte e due e la nuova non ha ancora un registro (`jobs.json`), vi
    /// sposta i file della vecchia che non ci sono già; altrimenti vale la nuova e la vecchia non si tocca.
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
            // il registro per ultimo: finché non è passato, i dati restano quelli della vecchia cartella
            let names = try fm.contentsOfDirectory(atPath: old.path)
            for name in names.filter({ $0 != "jobs.json" }) + names.filter({ $0 == "jobs.json" })
            where !fm.fileExists(atPath: new.appendingPathComponent(name).path) {
                try fm.moveItem(at: old.appendingPathComponent(name), to: new.appendingPathComponent(name))
            }
        } catch {
            // spostamento a metà: si usa la cartella dove si trova il registro
            return fm.fileExists(atPath: new.appendingPathComponent("jobs.json").path) ? new : old
        }
        // si cancella solo se è rimasta vuota: un file con lo stesso nome nella nuova non si perde
        if (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true { try? fm.removeItem(at: old) }
        return new
    }

    /// Copia nelle preferenze dell'app quelle salvate con il vecchio identificatore, una volta sola e senza
    /// sovrascrivere valori già presenti. Gli id degli album creati dall'app passano sotto i titoli nuovi.
    public static func migrateDefaults(
        to defaults: UserDefaults = .standard,
        from legacy: [String: Any]? = nil   // nil: le preferenze salvate con il vecchio identificatore
    ) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        for (key, value) in legacy ?? UserDefaults.standard.persistentDomain(forName: defaultsDomain) ?? [:] {
            if key == OriginalsCleaner.technicalKey, let map = value as? [String: String] {
                // album per album: un album già creato col nome nuovo non fa perdere gli altri
                var merged = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
                for (title, id) in map where merged[albumTitles[title] ?? title] == nil { merged[albumTitles[title] ?? title] = id }
                defaults.set(merged, forKey: key)
            } else if defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: migratedKey)
    }

    /// Rinomina in Foto gli album creati dall'app che hanno ancora il titolo vecchio. Si riconoscono per id
    /// (mai per titolo): un album dell'utente con lo stesso nome non si tocca. Se non riesce si riprova al
    /// prossimo avvio; il titolo serve solo all'utente, l'app ritrova gli album per id.
    public static func renameAlbums(defaults: UserDefaults = .standard) async {
        let map = defaults.dictionary(forKey: OriginalsCleaner.technicalKey) as? [String: String] ?? [:]
        let renamed = Set(albumTitles.values)
        let ids = map.filter { renamed.contains($0.key) }.map(\.value)
        guard !ids.isEmpty else { return }
        var pending: [(PHAssetCollection, String)] = []
        PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: ids, options: nil).enumerateObjects { c, _, _ in
            if let title = c.localizedTitle, let new = albumTitles[title] { pending.append((c, new)) }
        }
        guard !pending.isEmpty else { return }
        let todo = pending
        try? await PHPhotoLibrary.shared().performChanges {
            for (c, title) in todo { PHAssetCollectionChangeRequest(for: c)?.title = title }
        }
    }
}
