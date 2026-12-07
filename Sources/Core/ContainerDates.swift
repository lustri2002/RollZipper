import Foundation

/// Date di creazione e modifica scritte nella struttura del file QuickTime: filmato (`mvhd`), tracce (`tkhd`)
/// e media (`mdhd`). AVAssetWriter ci mette l'ora della compressione; alcuni programmi fuori da Foto le usano
/// per ordinare i video, quindi la copia riceve quelle dell'originale.
/// I valori sono secondi dal 1° gennaio 1904 (UTC), come nel file.
public struct ContainerDates: Equatable, Sendable {
    public struct Pair: Equatable, Sendable { public var created: UInt64; public var modified: UInt64 }
    public struct Track: Equatable, Sendable {
        public var handler: String   // "vide", "soun", "meta"…
        public var header: Pair      // tkhd
        public var media: Pair       // mdhd
    }
    public var movie: Pair
    public var tracks: [Track]

    /// Le tracce si accoppiano per tipo, nell'ordine del file: la prima video con la prima video, e così via.
    public func tracks(of handler: String) -> [Track] { tracks.filter { $0.handler == handler } }

    // MARK: - lettura

    public static func read(_ url: URL) throws -> ContainerDates {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        let size = try f.seekToEnd()
        guard let moov = try find("moov", in: f, from: 0, to: size).first else { throw DatesError.missing("moov") }
        guard let mvhd = try find("mvhd", in: f, from: moov.body, to: moov.end).first else { throw DatesError.missing("mvhd") }
        let movie = try pair(f, mvhd.body)
        var tracks: [Track] = []
        for trak in try find("trak", in: f, from: moov.body, to: moov.end) {
            guard let tkhd = try find("tkhd", in: f, from: trak.body, to: trak.end).first,
                  let mdia = try find("mdia", in: f, from: trak.body, to: trak.end).first,
                  let mdhd = try find("mdhd", in: f, from: mdia.body, to: mdia.end).first,
                  let hdlr = try find("hdlr", in: f, from: mdia.body, to: mdia.end).first else { throw DatesError.missing("trak") }
            try f.seek(toOffset: hdlr.body + 8)   // versione+flag, pre_defined
            let handler = String(decoding: try f.read(upToCount: 4) ?? Data(), as: UTF8.self)
            tracks.append(Track(handler: handler, header: try pair(f, tkhd.body), media: try pair(f, mdhd.body)))
        }
        return ContainerDates(movie: movie, tracks: tracks)
    }

    // MARK: - scrittura

    /// Scrive in `url` le date di `source`: filmato e ogni traccia accoppiata per tipo. Un valore che non sta
    /// nel campo (versione 0, 32 bit) o tracce senza corrispondente lanciano un errore: la copia non si usa.
    public static func copy(from source: ContainerDates, to url: URL) throws {
        let f = try FileHandle(forUpdating: url)
        defer { try? f.close() }
        let size = try f.seekToEnd()
        guard let moov = try find("moov", in: f, from: 0, to: size).first,
              let mvhd = try find("mvhd", in: f, from: moov.body, to: moov.end).first else { throw DatesError.missing("moov") }
        try write(source.movie, f, mvhd.body)
        var seen: [String: Int] = [:]
        for trak in try find("trak", in: f, from: moov.body, to: moov.end) {
            guard let tkhd = try find("tkhd", in: f, from: trak.body, to: trak.end).first,
                  let mdia = try find("mdia", in: f, from: trak.body, to: trak.end).first,
                  let mdhd = try find("mdhd", in: f, from: mdia.body, to: mdia.end).first,
                  let hdlr = try find("hdlr", in: f, from: mdia.body, to: mdia.end).first else { throw DatesError.missing("trak") }
            try f.seek(toOffset: hdlr.body + 8)
            let handler = String(decoding: try f.read(upToCount: 4) ?? Data(), as: UTF8.self)
            let i = seen[handler, default: 0]; seen[handler] = i + 1
            let candidates = source.tracks(of: handler)
            guard i < candidates.count else { throw DatesError.unmatchedTrack(handler) }
            try write(candidates[i].header, f, tkhd.body)
            try write(candidates[i].media, f, mdhd.body)
        }
        try f.synchronize()
    }

    // MARK: - box

    public enum DatesError: Error, LocalizedError {
        case missing(String), unmatchedTrack(String), tooLarge, truncated
        public var errorDescription: String? {
            switch self {
            case .missing(let b): return "struttura del file senza \(b)"
            case .unmatchedTrack(let h): return "traccia \(h) senza corrispondente nell'originale"
            case .tooLarge: return "data dell'originale fuori dal campo della copia"
            case .truncated: return "file troncato"
            }
        }
    }

    struct Box { let type: String; let start: UInt64; let body: UInt64; let end: UInt64 }

    /// Box figli di tipo `type` tra `from` e `to` (solo il livello indicato, senza scendere).
    static func find(_ type: String, in f: FileHandle, from: UInt64, to: UInt64) throws -> [Box] {
        var out: [Box] = []
        var off = from
        while off + 8 <= to {
            try f.seek(toOffset: off)
            guard let h = try f.read(upToCount: 8), h.count == 8 else { throw DatesError.truncated }
            var size = UInt64(be32(h, 0)); var header: UInt64 = 8
            let t = String(decoding: h[4..<8], as: UTF8.self)
            if size == 1 {
                guard let x = try f.read(upToCount: 8), x.count == 8 else { throw DatesError.truncated }
                size = be64(x, 0); header = 16
            } else if size == 0 { size = to - off }
            guard size >= header, off + size <= to else { throw DatesError.truncated }
            if t == type { out.append(Box(type: t, start: off, body: off + header, end: off + size)) }
            off += size
        }
        return out
    }

    /// Box "full" (versione + flag): versione 0 → date a 32 bit, versione 1 → a 64 bit.
    private static func pair(_ f: FileHandle, _ body: UInt64) throws -> Pair {
        try f.seek(toOffset: body)
        guard let d = try f.read(upToCount: 20), d.count >= 12 else { throw DatesError.truncated }
        if d[d.startIndex] == 1 {
            guard d.count >= 20 else { throw DatesError.truncated }
            return Pair(created: be64(d, 4), modified: be64(d, 12))
        }
        return Pair(created: UInt64(be32(d, 4)), modified: UInt64(be32(d, 8)))
    }

    private static func write(_ p: Pair, _ f: FileHandle, _ body: UInt64) throws {
        try f.seek(toOffset: body)
        guard let v = try f.read(upToCount: 1)?.first else { throw DatesError.truncated }
        var d = Data()
        if v == 1 {
            for x in [p.created, p.modified] { withUnsafeBytes(of: x.bigEndian) { d.append(contentsOf: $0) } }
        } else {
            guard p.created <= UInt64(UInt32.max), p.modified <= UInt64(UInt32.max) else { throw DatesError.tooLarge }
            for x in [UInt32(p.created), UInt32(p.modified)] { withUnsafeBytes(of: x.bigEndian) { d.append(contentsOf: $0) } }
        }
        try f.seek(toOffset: body + 4)
        try f.write(contentsOf: d)
    }

    private static func be32(_ d: Data, _ i: Int) -> UInt32 {
        let s = d.startIndex + i
        return d[s..<s + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    private static func be64(_ d: Data, _ i: Int) -> UInt64 {
        let s = d.startIndex + i
        return d[s..<s + 8].reduce(0) { $0 << 8 | UInt64($1) }
    }
}
