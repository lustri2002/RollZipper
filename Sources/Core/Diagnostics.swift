import Foundation

/// Technical characteristics of a video, with nothing that identifies it (SPEC §9, issue template).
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

/// **Anonymous** diagnostic report to paste into a GitHub issue: no file name, no
/// Photos identifier, no date, no location. Only technical data and outcomes.
public enum DiagnosticReport {

    /// Strips from error messages identifiers and file names that could contain them.
    public static func scrub(_ text: String) -> String {
        var s = text
        let patterns = [
            #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(/L0/\d+)?"#,   // Photos id
            #"[^\s/"'()]+\.(mov|MOV|mp4|MP4|m4v|M4V|heic|HEIC|jpg|JPG|jpeg|png)\b"#,                     // file names
            #"(file://)?/(Users|Volumes|private|var|tmp|Library)/[^"'\n]*"#,                               // paths, even with spaces
        ]
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: "‹…›", options: .regularExpression)
        }
        return s
    }

    /// A job's note reduced to what can be published: never metadata values (GPS, dates,
    /// captions), only fixed categories, metadata keys and error codes.
    public static func reportNote(_ note: String?) -> String {
        guard let note, !note.isEmpty else { return "" }
        if note.hasPrefix("verifica fallita: metadati del file mancanti") {
            // only keys from a fixed list are reported, never text taken from the note (it may contain captions)
            let list = note.components(separatedBy: "metadati del file mancanti: ").dropFirst().joined()
            let found = knownMetadataKeys.filter { list.hasPrefix("\($0) [") || list.contains(", \($0) [") }
            return "verifica fallita: metadati del file mancanti: " + (found.isEmpty ? "altri" : found.joined(separator: ", "))
        }
        // may contain values (lens, samples): only the category in the report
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
        // System error: only domain and code, never the text (it may contain paths or names).
        let domain = matches(#"(?<=Domain=)[A-Za-z0-9._]+"#, in: note).first
        let code = matches(#"(?<=Code=)-?\d+"#, in: note).first
        return "errore" + (domain.map { " \($0)" } ?? "") + (code.map { " \($0)" } ?? "")
    }

    /// Known QuickTime metadata keys, the only ones the report may name.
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

    /// Numeric macOS version, with the build ("27.2.0 (25C56)"): `operatingSystemVersionString` is in the Mac's language.
    public static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        let b = String(cString: build)
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" + (b.isEmpty ? "" : " (\(b))")
    }

    /// The report is always in English, whatever the app's language: maintainers read it in the issues.
    /// - Parameter maxRows: maximum number of detail rows (GitHub issues have a length limit);
    ///   failed or skipped videos first, since they are the useful ones for a report.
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

/// Comparison of release versions (GitHub tags).
public enum ReleaseVersion {
    /// Version "v1.2.3-beta.4+build": nil if non-conforming (unrelated tags are ignored).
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

    /// SemVer order; an invalid version is never "older" or "newer".
    public static func isOlder(_ a: String, than b: String) -> Bool {
        guard let (na, pa) = parse(a), let (nb, pb) = parse(b) else { return false }
        if na != nb { return na.lexicographicallyPrecedes(nb) }
        switch (pa, pb) {
        case (nil, _): return false
        case (_?, nil): return true
        case let (x?, y?):
            for (i, j) in zip(x, y) where i != j {
                // numeric: ASCII digits only, compared as strings (no Int limit)
                func numeric(_ s: String) -> String? { s.utf8.allSatisfy { (48...57).contains($0) } ? s : nil }
                switch (numeric(i), numeric(j)) {
                case let (m?, n?): return m.count != n.count ? m.count < n.count : m < n
                case (_?, nil): return true          // numeric < alphanumeric
                case (nil, _?): return false
                default: return i < j
                }
            }
            return x.count < y.count
        }
    }
}
