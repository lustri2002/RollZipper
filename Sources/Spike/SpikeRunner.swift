import AVFoundation
import Foundation
import Photos

/// Esegue le verifiche della fase 0 e scrive `report.json` nella cartella di output.
@MainActor
final class SpikeRunner: ObservableObject {
    @Published var log: [String] = []

    struct ItemReport: Codable {
        var uuid: String
        var mode: String                    // download-only | transcode-only | import
        var original: AssetSnapshot?
        var downloadSeconds: Double?
        var downloadedBytes: Int64?
        var source: SourceVideoInfo?
        var targetBitrate: Int?
        var transcodeSeconds: Double?
        var output: SourceVideoInfo?
        var outputPath: String?
        var imports: [ImportReport] = []
        var error: String?
    }

    struct ImportReport: Codable {
        var variant: String                 // A = date/GPS espliciti, B = lasciati leggere dal file
        var newLocalIdentifier: String?
        var snapshot: AssetSnapshot?
        var dateDeltaSeconds: Double?
        var locationDeltaDegrees: Double?
        var filenameMatches: Bool?
        var favoriteMatches: Bool?
        var albumsMatch: Bool?
        var error: String?
    }

    struct Report: Codable {
        var startedAt: Date
        var finishedAt: Date?
        var authorization: String
        var items: [ItemReport] = []
    }

    func append(_ s: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[\(ts)] \(s)"
        log.append(line)
        print(line)
    }

    func run(_ args: SpikeArguments) async {
        let auth = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        var report = Report(startedAt: Date(), authorization: "\(auth.rawValue)")
        append("Autorizzazione Foto: \(auth == .authorized ? "OK" : "NEGATA (\(auth.rawValue))")")
        defer { write(report, to: args.out) }
        guard auth == .authorized else { return }

        let originals = args.out.appendingPathComponent("originals")
        let compressed = args.out.appendingPathComponent("compressed")

        // R4 — download
        for uuid in args.downloadOnlyUUIDs {
            var item = ItemReport(uuid: uuid, mode: "download-only")
            if let asset = fetch(uuid, &item) {
                _ = await download(asset, to: originals, &item)
            }
            report.items.append(item)
        }

        // encoder nativo (+ import)
        let toTranscode = args.transcodeOnlyUUIDs.map { ($0, false) } + args.importUUIDs.map { ($0, true) }
        for (uuid, doImport) in toTranscode {
            var item = ItemReport(uuid: uuid, mode: doImport ? "import" : "transcode-only")
            defer { report.items.append(item) }
            guard let asset = fetch(uuid, &item),
                  let src = await download(asset, to: originals, &item) else { continue }
            do {
                let info = try await VideoTranscoder.probe(url: src)
                item.source = info
                let target = BitratePolicy.targetBitrate(width: info.width, height: info.height, fps: info.nominalFPS)
                item.targetBitrate = target
                let name = item.original?.originalFilename ?? "\(uuid).MOV"
                let dst = compressed.appendingPathComponent(uuid).appendingPathComponent(((name as NSString).deletingPathExtension) + ".MOV")

                var extra = [VideoTranscoder.metadataItem(key: "com.osxphotocompressor.source", value: uuid)]
                if doImport {   // R2: titolo/didascalia/keyword scritti nel file
                    extra += [
                        VideoTranscoder.metadataItem(identifier: .quickTimeMetadataTitle, value: "Spike titolo"),
                        VideoTranscoder.metadataItem(identifier: .quickTimeMetadataDescription, value: "Spike didascalia"),
                        VideoTranscoder.metadataItem(identifier: .quickTimeMetadataKeywords, value: "spike,test"),
                    ]
                }
                append("Transcodifica \(name): \(info.width)x\(info.height) \(info.codec) \(String(format: "%.2f", info.nominalFPS))fps \(info.isHDR ? "HDR" : "SDR") \(info.tenBit ? "10bit" : "8bit") rot \(info.rotationDegrees)° — \(String(format: "%.1f", info.currentBitrate / 1e6)) → \(String(format: "%.1f", Double(target) / 1e6)) Mbps")
                let t0 = Date()
                var lastLogged = -1
                try await VideoTranscoder.transcode(source: src, destination: dst, bitrate: target, extraMetadata: extra) { p in
                    let pct = Int(p * 10) * 10
                    if pct > lastLogged { lastLogged = pct; Task { @MainActor in self.append("  \(pct)%") } }
                }
                item.transcodeSeconds = Date().timeIntervalSince(t0)
                item.output = try await VideoTranscoder.probe(url: dst)
                item.outputPath = dst.path
                append("  fatto in \(Int(item.transcodeSeconds!)) s: \(mb(info.fileSize)) → \(mb(item.output!.fileSize))")

                if doImport {
                    for v in args.variants {
                        item.imports.append(await importCopy(of: asset, file: dst, name: name, variant: v, album: args.album, original: item.original))
                    }
                }
            } catch {
                item.error = "\(error)"
                append("  ERRORE: \(error)")
            }
        }
        report.finishedAt = Date()
        append("Finito.")
    }

    // MARK: - passi

    private func fetch(_ uuid: String, _ item: inout ItemReport) -> PHAsset? {
        guard let asset = LibraryWriter.fetchAsset(localIdentifier: LibraryWriter.localIdentifier(fromUUID: uuid)) else {
            item.error = "asset non trovato"
            append("\(uuid): asset non trovato")
            return nil
        }
        item.original = AssetSnapshot.of(asset)
        return asset
    }

    private func download(_ asset: PHAsset, to dir: URL, _ item: inout ItemReport) async -> URL? {
        let name = item.original?.originalFilename ?? asset.localIdentifier
        append("Download \(name) (\(mb(item.original?.fileSize ?? 0)))…")
        let t0 = Date()
        var lastLogged = -1
        do {
            let url = try await OriginalDownloader.download(asset: asset, to: dir) { p in
                let pct = Int(p * 4) * 25
                if pct > lastLogged { lastLogged = pct; Task { @MainActor in self.append("  download \(pct)%") } }
            }
            item.downloadSeconds = Date().timeIntervalSince(t0)
            item.downloadedBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
            append("  ok in \(Int(item.downloadSeconds!)) s")
            return url
        } catch {
            item.downloadSeconds = Date().timeIntervalSince(t0)
            item.error = "\(error)"
            append("  ERRORE download: \(error)")
            return nil
        }
    }

    private func importCopy(of original: PHAsset, file: URL, name: String, variant: String, album: String, original snap: AssetSnapshot?) async -> ImportReport {
        var r = ImportReport(variant: variant)
        var opts = CreationOptions()
        opts.setCreationDateExplicitly = (variant == "A")
        opts.setLocationExplicitly = (variant == "A")
        opts.extraAlbumTitle = "\(album) \(variant)"
        do {
            let id = try await LibraryWriter.createCompressedCopy(of: original, fileURL: file, originalFilename: name, options: opts)
            r.newLocalIdentifier = id
            try await Task.sleep(nanoseconds: 3_000_000_000)   // lascia a Foto il tempo di leggere i metadati del file
            guard let asset = LibraryWriter.fetchAsset(localIdentifier: id) else { throw LibraryWriterError.notFoundAfterCreation(id) }
            let s = AssetSnapshot.of(asset)
            r.snapshot = s
            if let a = snap?.creationDate, let b = s.creationDate { r.dateDeltaSeconds = b.timeIntervalSince(a) }
            if let la = snap?.latitude, let lo = snap?.longitude {
                if let nla = s.latitude, let nlo = s.longitude { r.locationDeltaDegrees = max(abs(nla - la), abs(nlo - lo)) }
            } else {
                r.locationDeltaDegrees = s.latitude == nil ? 0 : nil
            }
            r.filenameMatches = (s.originalFilename == name)
            r.favoriteMatches = (s.isFavorite == snap?.isFavorite)
            r.albumsMatch = Set(s.albums.filter { $0 != opts.extraAlbumTitle }) == Set(snap?.albums ?? [])
            append("  import \(variant): \(id) Δdata=\(r.dateDeltaSeconds.map { String(format: "%.1f", $0) } ?? "nil")s ΔGPS=\(r.locationDeltaDegrees.map { String(format: "%.5f", $0) } ?? "MANCANTE") nome=\(r.filenameMatches!) pref=\(r.favoriteMatches!) album=\(r.albumsMatch!)")
        } catch {
            r.error = "\(error)"
            append("  ERRORE import \(variant): \(error)")
        }
        return r
    }

    private func write(_ report: Report, to dir: URL) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            let url = dir.appendingPathComponent("report.json")
            try enc.encode(report).write(to: url)
            append("Report: \(url.path)")
        } catch {
            append("Impossibile scrivere il report: \(error)")
        }
    }

    private func mb(_ bytes: Int64) -> String { String(format: "%.1f MB", Double(bytes) / 1e6) }
}
