import AVFoundation
import Foundation
import VideoToolbox

/// Caratteristiche del video sorgente rilevanti per la ricompressione.
public struct SourceVideoInfo: Codable {
    public var width: Int            // dimensioni dei fotogrammi codificati (prima della rotazione)
    public var height: Int
    public var nominalFPS: Double
    public var durationSeconds: Double
    public var fileSize: Int64
    public var codec: String
    public var tenBit: Bool
    public var fullRange: Bool
    public var colorPrimaries: String?
    public var transferFunction: String?
    public var yCbCrMatrix: String?
    public var rotationDegrees: Int
    public var audioTrackCount: Int

    public var currentBitrate: Double { durationSeconds > 0 ? Double(fileSize) * 8 / durationSeconds : 0 }
    public var isHDR: Bool {
        transferFunction == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
            || transferFunction == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }
}

/// Controllo del bitrate: qualità costante (default, SPEC §7.2) o bitrate medio (spike/fallback).
public enum RateControl: Equatable, Codable {
    case quality(Double)      // 0…1, kVTCompressionPropertyKey_Quality
    case averageBitrate(Int)  // bit/s
}

public enum TranscodeError: Error, CustomStringConvertible {
    case noVideoTrack
    case readerFailed(Error?)
    case writerFailed(Error?)
    case cannotAddInput(String)

    public var description: String {
        switch self {
        case .noVideoTrack: return "nessuna traccia video"
        case .readerFailed(let e): return "lettura fallita: \(e?.localizedDescription ?? "?")"
        case .writerFailed(let e): return "scrittura fallita: \(e?.localizedDescription ?? "?")"
        case .cannotAddInput(let s): return "impossibile aggiungere input \(s)"
        }
    }
}

/// Ricompressione HEVC con l'encoder hardware (VideoToolbox) via AVAssetReader/AVAssetWriter.
/// Preserva (SPEC RF-8): timestamp originali (VFR), rotazione (matrice), HDR/10 bit, colore,
/// audio senza ricodifica, metadati QuickTime (data con fuso, GPS, make/model).
public enum VideoTranscoder {

    public static func probe(url: URL) async throws -> SourceVideoInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw TranscodeError.noVideoTrack }
        let (size, fps, transform, formats) = try await track.load(.naturalSize, .nominalFrameRate, .preferredTransform, .formatDescriptions)
        let duration = try await asset.load(.duration).seconds
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0

        var info = SourceVideoInfo(
            width: Int(size.width), height: Int(size.height), nominalFPS: Double(fps),
            durationSeconds: duration, fileSize: fileSize ?? 0, codec: "?",
            tenBit: false, fullRange: false, colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil,
            rotationDegrees: Int(round(atan2(transform.b, transform.a) * 180 / .pi)),
            audioTrackCount: audio.count)

        if let fd = formats.first {
            let sub = CMFormatDescriptionGetMediaSubType(fd)
            info.codec = fourCC(sub)
            let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] ?? [:]
            info.colorPrimaries = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
            info.transferFunction = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            info.yCbCrMatrix = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
            info.fullRange = (ext[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool) ?? false
            let bpc = ext[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int
            info.tenBit = (bpc ?? 8) > 8 || info.isHDR
        }
        return info
    }

    /// Compatibilità con lo spike: bitrate medio.
    public static func transcode(
        source: URL, destination: URL, bitrate: Int,
        extraMetadata: [AVMetadataItem] = [], progress: ((Double) -> Void)? = nil
    ) async throws {
        try await transcode(source: source, destination: destination, rate: .averageBitrate(bitrate),
                            extraMetadata: extraMetadata, progress: progress)
    }

    /// Ricomprime `source` in `destination` (HEVC, .mov).
    /// - Parameters:
    ///   - rate: qualità costante o bitrate medio
    ///   - timeRange: se presente, codifica solo questo tratto (campioni per la ricerca della qualità).
    ///     I timestamp restano quelli dell'originale.
    ///   - includeAudio: falso per i campioni
    ///   - extraMetadata: metadati QuickTime aggiuntivi (es. marcatura "elaborato da").
    public static func transcode(
        source: URL,
        destination: URL,
        rate: RateControl,
        timeRange: CMTimeRange? = nil,
        includeAudio: Bool = true,
        extraMetadata: [AVMetadataItem] = [],
        progress: ((Double) -> Void)? = nil
    ) async throws {
        let info = try await probe(url: source)
        let asset = AVURLAsset(url: source)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else { throw TranscodeError.noVideoTrack }
        let aTracks = includeAudio ? try await asset.loadTracks(withMediaType: .audio) : []
        let transform = try await vTrack.load(.preferredTransform)
        let duration = try await asset.load(.duration)

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let reader = try AVAssetReader(asset: asset)
        if let timeRange { reader.timeRange = timeRange }
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true

        // --- video: decodifica in pixel buffer nel formato nativo (8/10 bit, full/video range)
        let pixelFormat: OSType = switch (info.tenBit, info.fullRange) {
        case (true, true): kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        case (true, false): kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case (false, true): kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case (false, false): kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        }
        let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
        ])
        vOut.alwaysCopiesSampleData = false
        guard reader.canAdd(vOut) else { throw TranscodeError.cannotAddInput("video reader") }
        reader.add(vOut)

        // Nota: AVAssetWriter accetta solo un sottoinsieme delle chiavi VideoToolbox (DataRateLimits non è tra queste).
        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: max(1, Int(info.nominalFPS.rounded())),
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
            AVVideoAllowFrameReorderingKey: true,
            AVVideoProfileLevelKey: info.tenBit
                ? (kVTProfileLevel_HEVC_Main10_AutoLevel as String)
                : (kVTProfileLevel_HEVC_Main_AutoLevel as String),
        ]
        switch rate {
        case .quality(let q): compression[AVVideoQualityKey] = max(0, min(1, q))
        case .averageBitrate(let b): compression[AVVideoAverageBitRateKey] = b
        }
        if info.isHDR {
            compression[kVTCompressionPropertyKey_HDRMetadataInsertionMode as String] = kVTHDRMetadataInsertionMode_Auto as String
        }
        var vSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: info.width,
            AVVideoHeightKey: info.height,
            AVVideoCompressionPropertiesKey: compression,
        ]
        if let p = info.colorPrimaries, let t = info.transferFunction, let m = info.yCbCrMatrix {
            vSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: p, AVVideoTransferFunctionKey: t, AVVideoYCbCrMatrixKey: m,
            ]
        }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.expectsMediaDataInRealTime = false
        vIn.transform = transform            // rotazione come matrice, mai applicata ai pixel
        // stessa scala dei tempi del sorgente: con quella predefinita (600) gli istanti si arrotondano
        // a 1/600 s e un video a 6000 o 90000 tick al secondo sposta fotogrammi di 1–2 ms
        let srcScale = try await vTrack.load(.naturalTimeScale)
        if srcScale > 0 {
            vIn.mediaTimeScale = srcScale
            writer.movieTimeScale = srcScale   // anche le edit list senza arrotondamenti
        }
        vIn.metadata = try await vTrack.load(.metadata)   // obiettivo, focale, apertura…
        vIn.marksOutputTrackAsEnabled = try await vTrack.load(.isEnabled)
        if let lang = try await vTrack.load(.languageCode) { vIn.languageCode = lang }
        if let tag = try await vTrack.load(.extendedLanguageTag) { vIn.extendedLanguageTag = tag }
        guard writer.canAdd(vIn) else { throw TranscodeError.cannotAddInput("video writer") }
        writer.add(vIn)

        // --- audio: passthrough di tutte le tracce
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []   // audio e metadati: passthrough
        var inputs: [CMPersistentTrackID: AVAssetWriterInput] = [vTrack.trackID: vIn]
        for at in aTracks {
            let out = AVAssetReaderTrackOutput(track: at, outputSettings: nil)
            out.alwaysCopiesSampleData = false
            let hint = try await at.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            // una traccia di commento disabilitata deve restare disabilitata, con la sua lingua
            input.marksOutputTrackAsEnabled = try await at.load(.isEnabled)
            input.metadata = try await at.load(.metadata)
            if let lang = try await at.load(.languageCode) { input.languageCode = lang }
            if let tag = try await at.load(.extendedLanguageTag) { input.extendedLanguageTag = tag }
            if reader.canAdd(out), writer.canAdd(input) {
                reader.add(out); writer.add(input); audioPairs.append((out, input))
                inputs[at.trackID] = input
            }
        }

        // --- metadati temporizzati (orientamento, volti rilevati, Live Photo…): passthrough con i loro legami
        if includeAudio {
            let mTracks = try await asset.loadTracks(withMediaType: .metadata)
            for mt in mTracks {
                guard let hint = try await mt.load(.formatDescriptions).first else { throw TranscodeError.cannotAddInput("metadati temporizzati") }
                let out = AVAssetReaderTrackOutput(track: mt, outputSettings: nil)
                out.alwaysCopiesSampleData = false
                let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: hint)
                input.expectsMediaDataInRealTime = false
                input.marksOutputTrackAsEnabled = try await mt.load(.isEnabled)
                input.metadata = try await mt.load(.metadata)
                guard reader.canAdd(out), writer.canAdd(input) else { throw TranscodeError.cannotAddInput("metadati temporizzati") }
                reader.add(out); writer.add(input); audioPairs.append((out, input))
                inputs[mt.trackID] = input
            }
        }

        // --- legami tra tracce, per tutte: "cdsc" (i metadati descrivono la traccia video), "fall" (l'audio
        // spaziale APAC ripiega sull'AAC dove non è supportato)… Nella copia completa ogni legame deve esserci.
        for t in try await asset.load(.tracks) {
            guard let input = inputs[t.trackID] else { continue }
            for type in try await t.load(.availableTrackAssociationTypes) {
                for ref in try await t.loadAssociatedTracks(ofType: type) {
                    guard let target = inputs[ref.trackID] else {
                        if includeAudio { throw TranscodeError.cannotAddInput("legame \(type.rawValue)") }
                        continue   // campione per la ricerca della qualità: solo video
                    }
                    guard input.canAddTrackAssociation(withTrackOf: target, type: type.rawValue) else {
                        throw TranscodeError.cannotAddInput("legame \(type.rawValue)")
                    }
                    input.addTrackAssociation(withTrackOf: target, type: type.rawValue)
                }
            }
        }

        // --- metadati del contenitore: tutti quelli QuickTime dell'originale + extra
        let sourceMetadata = try await asset.load(.metadata)
        writer.metadata = sourceMetadata + extraMetadata

        guard writer.startWriting() else { throw TranscodeError.writerFailed(writer.error) }
        guard reader.startReading() else { throw TranscodeError.readerFailed(reader.error) }
        writer.startSession(atSourceTime: timeRange?.start ?? .zero)

        let total = (timeRange?.duration ?? duration).seconds
        let origin = timeRange?.start.seconds ?? 0
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await pump(output: vOut, input: vIn, queue: DispatchQueue(label: "transcode.video")) { pts in
                    if total > 0 { progress?(min(1, (pts.seconds - origin) / total)) }
                }
            }
            for (i, pair) in audioPairs.enumerated() {
                group.addTask {
                    await pump(output: pair.0, input: pair.1, queue: DispatchQueue(label: "transcode.audio.\(i)"), onSample: nil)
                }
            }
        }

        if reader.status == .failed {
            writer.cancelWriting()
            throw TranscodeError.readerFailed(reader.error)
        }
        // la sessione finisce dove finisce l'originale: senza, la edit list arriva alla fine dell'ultimo
        // campione e l'ultimo fotogramma (che l'originale taglia) dura qualche millisecondo in più
        writer.endSession(atSourceTime: timeRange?.end ?? duration)
        await writer.finishWriting()
        if writer.status != .completed { throw TranscodeError.writerFailed(writer.error) }

        // date di creazione di filmato, tracce e media = originale (AVAssetWriter mette l'ora della compressione)
        try ContainerDates.copy(from: ContainerDates.read(source), to: destination)

        // data di modifica del file = originale (utile per il Finder; Foto usa i metadati QuickTime)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: source.path),
           let mdate = attrs[.modificationDate] as? Date {
            try? FileManager.default.setAttributes([.modificationDate: mdate], ofItemAtPath: destination.path)
        }
    }

    /// Copia i campioni da un output a un input. I timestamp NON vengono toccati (frame rate variabile preservato).
    private static func pump(
        output: AVAssetReaderOutput,
        input: AVAssetWriterInput,
        queue: DispatchQueue,
        onSample: ((CMTime) -> Void)?
    ) async {
        final class Once: @unchecked Sendable { var done = false }
        let once = Once()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                guard !once.done else { return }
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer() else {
                        input.markAsFinished(); once.done = true; cont.resume(); return
                    }
                    onSample?(CMSampleBufferGetPresentationTimeStamp(sample))
                    if !input.append(sample) {
                        input.markAsFinished(); once.done = true; cont.resume(); return
                    }
                }
            }
        }
    }

    /// Metadato QuickTime generico (chiave in spazio mdta).
    public static func metadataItem(key: String, value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = key as NSString
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    public static func metadataItem(identifier: AVMetadataIdentifier, value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    private static func fourCC(_ v: FourCharCode) -> String {
        let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? "\(v)"
    }
}
