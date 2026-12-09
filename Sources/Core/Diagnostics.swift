import Foundation

/// Caratteristiche tecniche di un video, senza nulla che lo identifichi (SPEC §9, issue template).
public struct VideoTraits: Codable, Equatable {
    public var codec: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public var hdr: Bool
    public var tenBit: Bool
    public var durationSeconds: Double
    public var mbps: Double

    public init(_ i: SourceVideoInfo) {
        codec = i.codec; width = i.width; height = i.height
        fps = (i.nominalFPS * 100).rounded() / 100
        hdr = i.isHDR; tenBit = i.tenBit
        durationSeconds = i.durationSeconds
        mbps = (i.currentBitrate / 1e6 * 10).rounded() / 10
    }
}

/// Rapporto diagnostico **anonimo** da incollare in una issue GitHub: nessun nome di file, nessun
/// identificativo di Foto, nessuna data, nessuna posizione. Solo dati tecnici ed esiti.
public enum DiagnosticReport {

    /// Toglie dai messaggi d'errore identificativi e nomi di file che potrebbero contenerli.
    public static func scrub(_ text: String) -> String {
        var s = text
        let patterns = [
            #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(/L0/\d+)?"#,   // id di Foto
            #"[^\s/"'()]+\.(mov|MOV|mp4|MP4|m4v|M4V|heic|HEIC|jpg|JPG|jpeg|png)\b"#,                     // nomi di file
            #"(file://)?/(Users|Volumes|private|var|tmp|Library)/[^"'\n]*"#,                               // percorsi, anche con spazi
        ]
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: "‹…›", options: .regularExpression)
        }
        return s
    }

    /// Nota di un lavoro ridotta a ciò che si può pubblicare: mai valori di metadati (GPS, date,
    /// didascalie), solo categorie fisse, chiavi dei metadati e codici d'errore.
    public static func reportNote(_ note: String?) -> String {
        guard let note, !note.isEmpty else { return "" }
        if note.hasPrefix("verifica fallita: metadati del file mancanti") {
            // si riportano solo chiavi di un elenco fisso, mai testo preso dalla nota (può contenere didascalie)
            let list = note.components(separatedBy: "metadati del file mancanti: ").dropFirst().joined()
            let found = knownMetadataKeys.filter { list.hasPrefix("\($0) [") || list.contains(", \($0) [") }
            return "verifica fallita: metadati del file mancanti: " + (found.isEmpty ? "altri" : found.joined(separator: ", "))
        }
        // può contenere valori (obiettivo, campioni): nel rapporto solo la categoria
        if note.hasPrefix("verifica fallita: metadati delle tracce mancanti") { return "verifica fallita: metadati delle tracce mancanti" }
        let safePrefixes = [
            "verifica fallita: metadati in formato non standard",
            "verifica fallita: date del filmato", "verifica fallita: date della traccia",
            "verifica fallita: durata", "verifica fallita: tracce audio", "verifica fallita: rotazione",
            "verifica fallita: proprietà del colore", "verifica fallita: numero di tracce", "verifica fallita: ordine delle tracce",
            "verifica fallita: traccia ", "verifica fallita: fotogramm", "verifica fallita: nessun fotogramma",
            "verifica fallita: qualità", "verifica fallita: metadati: ", "verifica fallita: nuovo asset",
            "verifica fallita: esiste già una copia", "verifica fallita: la copia è sparita", "verifica fallita: copia non aggiunta",
            "escluso: ", "risparmio insufficiente", "spazio su disco insufficiente", "download da iCloud fermo", "il video non è più", "originale ", "la copia ", "copia di prova",
            "durata della copia", "album diversi", "copia sparita", "data diversa", "posizione diversa", "preferito o nascosto",
        ]
        if safePrefixes.contains(where: { note.hasPrefix($0) }) {
            return String(scrub(note).prefix(160))
        }
        // Errore di sistema: solo dominio e codice, mai il testo (può contenere percorsi o nomi).
        let domain = matches(#"(?<=Domain=)[A-Za-z0-9._]+"#, in: note).first
        let code = matches(#"(?<=Code=)-?\d+"#, in: note).first
        return "errore" + (domain.map { " \($0)" } ?? "") + (code.map { " \($0)" } ?? "")
    }

    /// Chiavi di metadati QuickTime note, le sole che il rapporto può nominare.
    static let knownMetadataKeys = [
        "location.ISO6709", "location.accuracy.horizontal", "location.name", "location.body", "location.note",
        "location.role", "location.date", "creationdate", "make", "model", "software", "description", "title",
        "keywords", "comment", "author", "artist", "copyright", "album", "content.identifier", "live-photo.auto",
        "live-photo.vitality-score", "camera.focal_length.35mm_equivalent", "camera.lens_model", "camera.identifier",
        "full-frame-rate-playback-intent", "cinematic-video", "information", "collection.user", "rating.user",
        "year", "genre", "director", "producer", "publisher", "displayname", "detected-face",
    ].map { "mdta/com.apple.quicktime." + $0 } + ["udta/%A9xyz", "udta/%A9mak", "udta/%A9mod", "udta/%A9swr", "udta/%A9day"]

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    /// Versione di macOS in cifre, con la build ("27.2.0 (25C56)"): `operatingSystemVersionString` è nella lingua del Mac.
    public static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        let b = String(cString: build)
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" + (b.isEmpty ? "" : " (\(b))")
    }

    /// Il rapporto è sempre in inglese, qualunque sia la lingua dell'app: lo leggono i manutentori nelle issue.
    /// - Parameter maxRows: righe di dettaglio al massimo (le issue GitHub hanno un limite di lunghezza);
    ///   prima i video falliti o saltati, che sono quelli utili per una segnalazione.
    public static func make(jobs allJobs: [Job], appVersion: String,
                            osVersion: String = DiagnosticReport.osVersion,
                            maxRows: Int = 150, excluded: [String: Int] = [:]) -> String {
        let jobs = allJobs
        func rank(_ s: JobState) -> Int { s == .failed ? 0 : s == .skipped ? 1 : 2 }
        let detailed = Array(allJobs.enumerated().sorted { (rank($0.element.state), $0.offset) < (rank($1.element.state), $1.offset) }
            .map(\.element).prefix(maxRows))
        var lines: [String] = []
        lines.append("### RollZipper diagnostic report")
        lines.append("- App: \(appVersion)")
        lines.append("- macOS: \(osVersion)")
        var counts: [JobState: Int] = [:]
        for j in jobs { counts[j.state, default: 0] += 1 }
        lines.append("- Video: " + [JobState.verified, .originalDeleted, .checkedLocally, .skipped, .failed, .pending, .running]
            .map { "\($0.rawValue) \(counts[$0] ?? 0)" }.joined(separator: ", "))
        if !excluded.isEmpty {
            lines.append("- Excluded by the scan: " + excluded.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        }
        let orig = jobs.reduce(Int64(0)) { $0 + $1.originalBytes }
        let new = jobs.compactMap(\.newBytes).reduce(Int64(0), +)
        if orig > 0 { lines.append(String(format: "- Total: %.1f GB queued, %.1f GB of copies", Double(orig) / 1e9, Double(new) / 1e9)) }
        lines.append("")
        lines.append("| # | Result | Codec | Resolution | fps | HDR | Duration | Mbit/s | q | PSNR | Savings | Note |")
        lines.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
        for (i, j) in detailed.enumerated() {
            let t = j.traits
            let res = t.map { "\($0.width)×\($0.height)" } ?? "?"
            let hdr = t.map { $0.hdr ? "yes" : ($0.tenBit ? "10 bit" : "no") } ?? "?"
            let dur = t.map { String(format: "%.0f s", $0.durationSeconds) } ?? "?"
            let ratio = j.newBytes.map { String(format: "−%.0f %%", (1 - Double($0) / Double(max(1, j.originalBytes))) * 100) } ?? "—"
            let fps: String = t.map { String(format: "%g", $0.fps) } ?? "?"
            let mbps: String = t.map { String(format: "%g", $0.mbps) } ?? "?"
            let q: String = j.quality.map { String(format: "%.2f", $0) } ?? "—"
            let psnr: String = j.meanPSNR.map { String(format: "%.1f", $0) } ?? "—"
            let note: String = NoteText.english(reportNote(j.note)).replacingOccurrences(of: "|", with: "/")
            var row: [String] = ["\(i + 1)", j.state.rawValue, t?.codec ?? "?", res, fps, hdr, dur]
            row += [mbps, q, psnr, ratio, note]
            lines.append("| " + row.joined(separator: " | ") + " |")
        }
        if jobs.count > detailed.count { lines.append("\n… \(jobs.count - detailed.count) more videos omitted (all included in the counts above).") }
        return lines.joined(separator: "\n")
    }
}

/// Confronto delle versioni di rilascio (tag GitHub).
public enum ReleaseVersion {
    /// Versione "v1.2.3-beta.4+build": nil se non conforme (tag estranei vengono ignorati).
    public static func parse(_ s: String) -> (nums: [Int], pre: [String]?)? {
        let num = #"(0|[1-9][0-9]*)"#, pre = #"(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"#
        let pattern = "^v?\(num)\\.\(num)\\.\(num)(?:-(\(pre)(?:\\.\(pre))*))?(?:\\+[0-9A-Za-z-]+(?:\\.[0-9A-Za-z-]+)*)?$"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func group(_ i: Int) -> String? { Range(m.range(at: i), in: s).map { String(s[$0]) } }
        let nums = (1...3).compactMap { group($0).flatMap { Int($0) } }
        guard nums.count == 3 else { return nil }
        return (nums, group(4).map { $0.split(separator: ".").map(String.init) })
    }

    public static func isValid(_ s: String) -> Bool { parse(s) != nil }

    /// Ordine SemVer; una versione non valida non è mai "più vecchia" né "più nuova".
    public static func isOlder(_ a: String, than b: String) -> Bool {
        guard let (na, pa) = parse(a), let (nb, pb) = parse(b) else { return false }
        if na != nb { return na.lexicographicallyPrecedes(nb) }
        switch (pa, pb) {
        case (nil, _): return false
        case (_?, nil): return true
        case let (x?, y?):
            for (i, j) in zip(x, y) where i != j {
                // numerici: solo cifre ASCII, confrontati come stringhe (nessun limite di Int)
                func numeric(_ s: String) -> String? { s.utf8.allSatisfy { (48...57).contains($0) } ? s : nil }
                switch (numeric(i), numeric(j)) {
                case let (m?, n?): return m.count != n.count ? m.count < n.count : m < n
                case (_?, nil): return true          // numerico < alfanumerico
                case (nil, _?): return false
                default: return i < j
                }
            }
            return x.count < y.count
        }
    }
}
