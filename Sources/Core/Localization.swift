import Foundation

/// Interface language. Source strings are in English; the Italian translation is in the `Localizable.xcstrings` catalog.
/// Job **notes** stay in Italian in the registry (the logic and the diagnostic report recognize them
/// from there) and are translated only when shown (`NoteText`).
public enum AppLanguage {
    /// The app is shown in English: macOS picked English among the app's languages (also as the fallback
    /// for people who use neither Italian nor English).
    public static var isEnglish: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true }
}

/// Name the app creates (album, folder) in both languages: created in the app's language and found in either.
public struct BilingualName: Equatable {
    public let it: String
    public let en: String
    public func current(english: Bool = AppLanguage.isEnglish) -> String { english ? en : it }
    public func other(english: Bool = AppLanguage.isEnglish) -> String { english ? it : en }
    public var all: [String] { [it, en] }
}

/// English translation of the job notes (skip reasons, check results, errors).
/// Notes are written in Italian and stay that way in the registry: here the known phrases are replaced,
/// leaving the rest as it is (numbers, metadata keys, text of system errors).
public enum NoteText {
    /// Note in the app's language.
    public static func display(_ note: String) -> String { AppLanguage.isEnglish ? english(note) : note }

    public static func english(_ note: String) -> String {
        var s = note
        // comparison after import: "metadati: data, posizione mancante, nome file…" (fixed items)
        if let r = s.range(of: "verifica fallita: metadati: ") {
            let items = s[r.upperBound...].components(separatedBy: ", ").map { importedItems[$0] ?? $0 }
            s = String(s[..<r.upperBound]) + items.joined(separator: ", ")
        }
        for (pattern, template) in patterns {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        for (it, en) in phrases { s = s.replacingOccurrences(of: it, with: en) }
        return s
    }

    static let importedItems = [
        "data": "date", "data mancante": "missing date", "posizione": "location", "posizione mancante": "missing location",
        "nome file": "file name", "preferito": "favorite", "nascosto": "hidden", "album": "albums",
    ]

    /// Phrases with values in the middle: translated first, whole.
    static let patterns: [(String, String)] = [
        (#"fotogramma (\d+) a ([\d.]+) s invece di ([\d.]+) s"#, "frame $1 at $2 s instead of $3 s"),
        (#"fotogramma (\d+) dura ([\d.]+) s invece di ([\d.]+) s"#, "frame $1 lasts $2 s instead of $3 s"),
        (#"campione (\d+) a ([\d.]+) s invece di ([\d.]+) s"#, "sample $1 at $2 s instead of $3 s"),
        (#"campione (\d+) diverso"#, "sample $1 differs"),
        (#"qualità ([\d.]+) dB \(p5 ([\d.]+)\) sotto l'obiettivo ([\d.]+) \(p5 ([\d.]+)\)"#,
         "quality $1 dB (p5 $2) below the target $3 (p5 $4)"),
        (#"date della traccia (\S+) (\d+) diverse dall'originale"#, "dates of $1 track $2 differ from the original"),
        (#"traccia (\S+) (\d+): legami con le altre tracce diversi"#, "$1 track $2: different links to other tracks"),
        (#"traccia di metadati (\d+)"#, "metadata track $1"),
        (#"traccia (\S+) (\d+): "#, "$1 track $2: "),
        (#"traccia (\S+) in più nella copia"#, "extra $1 track in the copy"),
        (#"traccia (\S+) senza corrispondente nell'originale"#, "$1 track with no match in the original"),
        (#"traccia (\S+): abilitazione o lingua diverse"#, "$1 track: different enabled state or language"),
        (#"traccia (\S+): ([\d.]+)–([\d.]+) s vs"#, "$1 track: $2–$3 s vs"),
        (#"download da iCloud fermo da (\d+) s: interrotto"#, "iCloud download stalled for $1 s: stopped"),
        (#"(\d+) % dell'originale"#, "$1% of the original"),
        (#"servono altri ([\d.]+) GB liberi"#, "another $1 GB of free space is needed"),
        (#"durata ([\d.]+) vs ([\d.]+) s"#, "duration $1 vs $2 s"),
        (#"tracce audio (\d+) vs (\d+)"#, "audio tracks $1 vs $2"),
        (#"numero di tracce (\d+) vs (\d+)"#, "track count $1 vs $2"),
        (#"tracce di metadati (\d+) vs (\d+)"#, "metadata tracks $1 vs $2"),
        (#"fotogrammi (\d+) vs (\d+)"#, "frames $1 vs $2"),
        (#"campioni (\d+) vs (\d+)"#, "samples $1 vs $2"),
        // system error in the diagnostic report: "errore <domain> <code>"
        (#"^errore\b"#, "error"),
    ]

    /// Fixed phrases, from the longest (which contain the shorter ones) to the shortest.
    static let phrases: [(String, String)] = [
        // registry and resume
        ("copia sparita durante la conferma: recupera l'originale da Eliminati di recente",
         "copy disappeared during confirmation: recover the original from Recently Deleted"),
        ("copia di prova creata da una versione precedente: ricompressa (la copia di prova resta nell'album di prova)",
         "test copy made by an earlier version: compressed again (the test copy stays in the test album)"),
        ("copia di prova sotto il nuovo preset: ricompressa (la copia di prova resta nell'album di prova)",
         "test copy below the new preset: compressed again (the test copy stays in the test album)"),
        ("copia ritrovata dopo un'interruzione: da riverificare", "copy found after an interruption: to be verified again"),
        // check before deletion
        ("la copia compressa non è più nella libreria", "the compressed copy is no longer in the library"),
        ("originale cambiato dopo la verifica", "original changed after verification"),
        ("la copia è stata modificata in Foto dopo la verifica", "the copy was edited in Photos after verification"),
        ("durata della copia diversa dall'originale", "copy duration differs from the original"),
        ("album diversi tra originale e copia", "albums differ between original and copy"),
        ("data diversa tra originale e copia", "date differs between original and copy"),
        ("posizione diversa tra originale e copia", "location differs between original and copy"),
        ("preferito o nascosto diversi tra originale e copia", "favorite or hidden status differs between original and copy"),
        (": originale tolto dall'album di revisione", ": original removed from the review album"),
        (": originale conservato", ": original kept"),
        ("originale rimosso fuori dall'app", "original removed outside the app"),
        ("originale non più presente in Foto", "original no longer in Photos"),
        // verification of the copy
        ("esiste già una copia compressa", "a compressed copy already exists"),
        ("con qualità non registrata o sotto l'obiettivo: controllala ed eliminala in Foto prima di riprovare",
         "with unrecorded or below-target quality: check it and delete it in Photos before trying again"),
        ("la copia è sparita durante la verifica", "the copy disappeared during verification"),
        ("copia non aggiunta all'album di prova", "copy not added to the test album"),
        ("metadati in formato non standard (file riscritto da un altro programma): video lasciato intatto",
         "metadata in a non-standard format (file rewritten by another program): video left untouched"),
        ("traccia di metadati con edit list complessa: video lasciato intatto",
         "metadata track with a complex edit list: video left untouched"),
        ("geometria diversa (dimensioni, rapporto dei pixel o zona visibile)",
         "different geometry (size, pixel aspect ratio or clean aperture)"),
        ("proprietà del colore diverse (HDR, profondità, range o primari)",
         "different color properties (HDR, bit depth, range or primaries)"),
        ("date del filmato diverse dall'originale", "movie dates differ from the original"),
        ("metadati del file mancanti: altri", "missing file metadata: others"),
        ("metadati del file mancanti", "missing file metadata"),
        ("metadati delle tracce mancanti", "missing track metadata"),
        ("metadati in formato non standard", "metadata in a non-standard format"),
        ("legami con le altre tracce diversi", "different links to other tracks"),
        ("ordine delle tracce diverso", "different track order"),
        ("rotazione diversa", "different rotation"),
        ("nessun fotogramma misurato", "no frames measured"),
        ("lettura dei metadati temporizzati", "reading timed metadata"),
        ("lettura fotogrammi", "reading frames"),
        ("nuovo asset non trovato", "new asset not found"),
        (": contenuto diverso", ": different content"),
        (": abilitazione diversa", ": different enabled state"),
        (": metadati della traccia", ": track metadata"),
        ("verifica fallita: ", "verification failed: "),
        // metadata comparison after import ("metadati: data, posizione mancante…")
        ("metadati: ", "metadata: "),
        // skips
        ("escluso: ", "excluded: "),
        ("modificato in foto", "edited in photos"),
        ("modalità cinema", "cinematic mode"),
        ("condiviso", "shared"),
        ("già compresso", "already compressed"),
        ("già leggero", "already efficient"),
        ("dimensione sconosciuta", "unknown size"),
        ("metadati non standard", "non-standard metadata"),
        ("risparmio insufficiente", "not enough savings"),
        ("spazio su disco insufficiente", "not enough disk space"),
        ("il video non è più nella libreria", "the video is no longer in the library"),
        // read, encode and download errors
        ("struttura del file senza", "file structure without"),
        ("data dell'originale fuori dal campo della copia", "original date out of the copy's range"),
        ("file troncato", "truncated file"),
        ("numero di fotogrammi diverso", "different frame count"),
        ("fotogrammi non allineati", "frames not aligned"),
        ("dimensioni dei fotogrammi diverse", "different frame sizes"),
        ("formato pixel non gestito", "unsupported pixel format"),
        ("nessuna traccia video in", "no video track in"),
        ("nessuna traccia video", "no video track"),
        ("lettura fallita", "read failed"),
        ("scrittura fallita", "write failed"),
        ("impossibile aggiungere input", "cannot add input"),
        ("metadati temporizzati", "timed metadata"),
        ("input legame", "input link"),
        ("nessuna risorsa video originale per", "no original video resource for"),
        ("download fallito per", "download failed for"),
        ("PhotoKit non ha restituito il placeholder del nuovo asset", "PhotoKit did not return the new asset's placeholder"),
        ("asset creato ma non ritrovato", "asset created but not found"),
    ]
}
