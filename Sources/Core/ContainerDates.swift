import Foundation

/// Creation and modification dates written in the QuickTime file structure: movie (`mvhd`), tracks (`tkhd`)
/// and media (`mdhd`). AVAssetWriter puts the compression time there; some programs outside Photos use them
/// to sort videos, so the copy gets the original's.
/// Values are seconds since 1 January 1904 (UTC), as in the file.
public struct ContainerDates: Equatable, Sendable {
    public struct Pair: Equatable, Sendable { public var created: UInt64; public var modified: UInt64 }
    public struct Track: Equatable, Sendable {
        public var handler: String   // "vide", "soun", "meta"…
        public var header: Pair      // tkhd
        public var media: Pair       // mdhd
    }
    public var movie: Pair
    public var tracks: [Track]

    /// Tracks are paired by type, in file order: the first video with the first video, and so on.
    public func tracks(of handler: String) -> [Track] { tracks.filter { $0.handler == handler } }

    // MARK: - reading

    public static func read(_ url: URL) throws -> ContainerDates {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        let size = try f.seekToEnd()
        guard let moov = try find("moov", in: f, from: 0, to: size).first else { throw DatesError.missing("moov") }
        guard let mvhd = try find("mvhd", in: f, from: moov.body, to: moov.end).first else { throw DatesError.missing("mvhd") }
        let movie = try pair(f, mvhd.body)
        let fragmented = try isFragmented(f, moov)
        var tracks: [Track] = []
        for trak in try find("trak", in: f, from: moov.body, to: moov.end) {
            guard let tkhd = try find("tkhd", in: f, from: trak.body, to: trak.end).first,
                  let mdia = try find("mdia", in: f, from: trak.body, to: trak.end).first,
                  let mdhd = try find("mdhd", in: f, from: mdia.body, to: mdia.end).first,
                  let hdlr = try find("hdlr", in: f, from: mdia.body, to: mdia.end).first else { throw DatesError.missing("trak") }
            try f.seek(toOffset: hdlr.body + 8)   // version+flags, pre_defined
            let handler = String(decoding: try f.read(upToCount: 4) ?? Data(), as: UTF8.self)
            // a track without samples (empty media) is never in a copy: AVAssetWriter doesn't write it.
            // Leaving it out keeps the pairing by type of the other tracks right.
            if try isEmpty(f, mdia, fragmented: fragmented) { continue }
            tracks.append(Track(handler: handler, header: try pair(f, tkhd.body), media: try pair(f, mdhd.body)))
        }
        return ContainerDates(movie: movie, tracks: tracks)
    }

    /// The track has no samples: an empty sample table in a file that isn't fragmented (in a fragmented
    /// file the samples are in the fragments and the table in `moov` is empty anyway).
    static func isEmpty(_ f: FileHandle, _ mdia: Box, fragmented: Bool) throws -> Bool {
        guard !fragmented else { return false }
        return try sampleCount(f, mdia) == 0
    }

    /// Fragmented file: `moov` declares fragments (`mvex`).
    static func isFragmented(_ f: FileHandle, _ moov: Box) throws -> Bool {
        try !find("mvex", in: f, from: moov.body, to: moov.end).isEmpty
    }

    /// Number of samples of a track (`stsz` or `stz2` in `mdia`/`minf`/`stbl`); nil if the table isn't there.
    static func sampleCount(_ f: FileHandle, _ mdia: Box) throws -> UInt64? {
        guard let minf = try find("minf", in: f, from: mdia.body, to: mdia.end).first,
              let stbl = try find("stbl", in: f, from: minf.body, to: minf.end).first,
              let sz = try find("stsz", in: f, from: stbl.body, to: stbl.end).first
                ?? find("stz2", in: f, from: stbl.body, to: stbl.end).first else { return nil }
        try f.seek(toOffset: sz.body + 8)   // version+flags, sample_size (stz2: reserved + field_size)
        let bytes = try f.read(upToCount: 4) ?? Data()
        guard bytes.count == 4 else { return nil }
        return bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    // MARK: - writing

    /// Writes `source`'s dates into `url`: movie and every track paired by type. A value that does not fit
    /// the field (version 0, 32 bits) or tracks without a counterpart throw an error: the copy is not used.
    public static func copy(from source: ContainerDates, to url: URL) throws {
        let f = try FileHandle(forUpdating: url)
        defer { try? f.close() }
        let size = try f.seekToEnd()
        guard let moov = try find("moov", in: f, from: 0, to: size).first,
              let mvhd = try find("mvhd", in: f, from: moov.body, to: moov.end).first else { throw DatesError.missing("moov") }
        try write(source.movie, f, mvhd.body)
        let fragmented = try isFragmented(f, moov)
        var seen: [String: Int] = [:]
        for trak in try find("trak", in: f, from: moov.body, to: moov.end) {
            guard let tkhd = try find("tkhd", in: f, from: trak.body, to: trak.end).first,
                  let mdia = try find("mdia", in: f, from: trak.body, to: trak.end).first,
                  let mdhd = try find("mdhd", in: f, from: mdia.body, to: mdia.end).first,
                  let hdlr = try find("hdlr", in: f, from: mdia.body, to: mdia.end).first else { throw DatesError.missing("trak") }
            // the same tracks as `read`: an empty one has no counterpart and keeps its dates
            if try isEmpty(f, mdia, fragmented: fragmented) { continue }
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

    /// Child boxes of type `type` between `from` and `to` (only the given level, without descending).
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
