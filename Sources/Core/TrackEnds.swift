import Foundation

/// Every track ends as in the original. AVAssetWriter closes all tracks at the same instant
/// (`endSession`) and rounds edit list durations down: a track that in the original ends
/// one tick before the movie (the last frame shorter) or one at 10000 ticks per second in a movie at 600
/// ends 1–2 ms later or earlier in the copy. Here the duration of the single edit list segment (and the
/// track's in `tkhd`) of every track of the copy takes the original's value, if the difference is small
/// and the copy's media reaches that far. The file is changed in place, without changing size.
public enum TrackEnds {
    struct Track {
        var handler: String
        var tkhdBody: UInt64, tkhdVersion: UInt8, duration: UInt64
        var mediaScale: UInt64, mediaDuration: UInt64
        var edit: Edit?   // only if the edit list has exactly one non-empty segment
    }
    struct Edit { var body: UInt64; var version: UInt8; var duration: UInt64; var mediaTime: Int64 }
    struct Movie { var mvhdBody: UInt64; var version: UInt8; var scale: UInt64; var duration: UInt64; var tracks: [Track] }

    /// Maximum difference corrected: 50 ms (beyond that it is something else and verification reports it).
    static let tolerance = 0.05

    public static func copy(from source: URL, to url: URL) throws {
        let s = try read(source)
        let f = try FileHandle(forUpdating: url)
        defer { try? f.close() }
        let o = try read(f)
        guard s.scale == o.scale, s.scale > 0 else { return }
        var seen: [String: Int] = [:]
        var longest: UInt64 = 0
        for t in o.tracks {
            let i = seen[t.handler, default: 0]; seen[t.handler] = i + 1
            longest = max(longest, t.duration)
            let candidates = s.tracks.filter { $0.handler == t.handler }
            guard i < candidates.count, let se = candidates[i].edit, let oe = t.edit,
                  se.duration != oe.duration, oe.mediaTime >= 0, t.mediaScale > 0 else { continue }
            let target = se.duration
            let diff = target > oe.duration ? target - oe.duration : oe.duration - target
            guard Double(diff) / Double(o.scale) <= tolerance else { continue }
            // the segment must not go past the copy's media (at most one movie tick, rounding)
            let available = Double(t.mediaDuration) - Double(oe.mediaTime)
            guard Double(target) / Double(o.scale) <= available / Double(t.mediaScale) + 1 / Double(o.scale) else { continue }
            guard oe.version == 1 || target <= UInt64(UInt32.max), t.tkhdVersion == 1 || target <= UInt64(UInt32.max) else { continue }
            try put(target, f, at: oe.body + 8, wide: oe.version == 1)                       // segment_duration
            try put(target, f, at: t.tkhdBody + (t.tkhdVersion == 1 ? 28 : 20), wide: t.tkhdVersion == 1)
            longest = max(longest, target)
        }
        // the movie lasts as long as the longest track
        if longest > o.duration, o.version == 1 || longest <= UInt64(UInt32.max) {
            try put(longest, f, at: o.mvhdBody + (o.version == 1 ? 24 : 16), wide: o.version == 1)
        }
        try f.synchronize()
    }

    static func read(_ url: URL) throws -> Movie {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        return try read(f)
    }

    static func read(_ f: FileHandle) throws -> Movie {
        let size = try f.seekToEnd()
        typealias D = ContainerDates
        guard let moov = try D.find("moov", in: f, from: 0, to: size).first,
              let mvhd = try D.find("mvhd", in: f, from: moov.body, to: moov.end).first else { throw D.DatesError.missing("moov") }
        let mv = try bytes(f, mvhd.body, 32)
        let mvWide = mv[0] == 1
        var movie = Movie(mvhdBody: mvhd.body, version: mv[0],
                          scale: mvWide ? be(mv, 20, 4) : be(mv, 12, 4),
                          duration: mvWide ? be(mv, 24, 8) : be(mv, 16, 4), tracks: [])
        let fragmented = try D.isFragmented(f, moov)
        for trak in try D.find("trak", in: f, from: moov.body, to: moov.end) {
            guard let tkhd = try D.find("tkhd", in: f, from: trak.body, to: trak.end).first,
                  let mdia = try D.find("mdia", in: f, from: trak.body, to: trak.end).first,
                  let mdhd = try D.find("mdhd", in: f, from: mdia.body, to: mdia.end).first,
                  let hdlr = try D.find("hdlr", in: f, from: mdia.body, to: mdia.end).first else { throw D.DatesError.missing("trak") }
            let th = try bytes(f, tkhd.body, 36), md = try bytes(f, mdhd.body, 32)
            let handler = String(decoding: try bytes(f, hdlr.body + 8, 4), as: UTF8.self)
            let thWide = th[0] == 1, mdWide = md[0] == 1
            var track = Track(handler: handler, tkhdBody: tkhd.body, tkhdVersion: th[0],
                              duration: thWide ? be(th, 28, 8) : be(th, 20, 4),
                              mediaScale: mdWide ? be(md, 20, 4) : be(md, 12, 4),
                              mediaDuration: mdWide ? be(md, 24, 8) : be(md, 16, 4), edit: nil)
            if let edts = try D.find("edts", in: f, from: trak.body, to: trak.end).first,
               let elst = try D.find("elst", in: f, from: edts.body, to: edts.end).first {
                let h = try bytes(f, elst.body, 8)
                let wide = h[0] == 1, count = be(h, 4, 4)
                if count == 1 {
                    let e = try bytes(f, elst.body + 8, wide ? 20 : 12)
                    let mediaTime = wide ? Int64(bitPattern: be(e, 8, 8)) : Int64(Int32(bitPattern: UInt32(be(e, 4, 4))))
                    track.edit = Edit(body: elst.body, version: h[0], duration: wide ? be(e, 0, 8) : be(e, 0, 4), mediaTime: mediaTime)
                }
            }
            // a track without samples is never in a copy (AVAssetWriter doesn't write it): leaving it out
            // keeps the pairing by type of the other tracks right
            if try D.isEmpty(f, mdia, fragmented: fragmented) { continue }
            movie.tracks.append(track)
        }
        return movie
    }

    private static func bytes(_ f: FileHandle, _ at: UInt64, _ n: Int) throws -> [UInt8] {
        try f.seek(toOffset: at)
        guard let d = try f.read(upToCount: n), d.count == n else { throw ContainerDates.DatesError.truncated }
        return [UInt8](d)
    }

    private static func be(_ b: [UInt8], _ i: Int, _ n: Int) -> UInt64 {
        b[i..<i + n].reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func put(_ v: UInt64, _ f: FileHandle, at: UInt64, wide: Bool) throws {
        var d = Data()
        if wide { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        else { withUnsafeBytes(of: UInt32(v).bigEndian) { d.append(contentsOf: $0) } }
        try f.seek(toOffset: at)
        try f.write(contentsOf: d)
    }
}
