import AVFoundation
import Foundation
import VideoToolbox

/// Characteristics of the source video relevant to re-compression.
public struct SourceVideoInfo: Codable {
    public var width: Int            // dimensions of the encoded frames (before rotation)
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
    /// Non-square pixels: [horizontal, vertical] as in the original; nil if 1:1.
    public var pixelAspect: [Int]? = nil
    /// Clean aperture (area to show): width, height and offsets; nil if absent.
    public var cleanAperture: [String: Double]? = nil

    public var currentBitrate: Double { durationSeconds > 0 ? Double(fileSize) * 8 / durationSeconds : 0 }
    public var isHDR: Bool {
        transferFunction == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
            || transferFunction == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }
}

/// Bitrate control: constant quality (default, SPEC §7.2) or average bitrate (spike/fallback).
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

/// HEVC re-compression with the hardware encoder (VideoToolbox) through AVAssetReader/AVAssetWriter.
/// Preserves (SPEC FR-8): original timestamps (VFR), rotation (matrix), HDR/10 bit, colour,
/// audio without re-encoding, QuickTime metadata (date with time zone, GPS, make/model).
public enum VideoTranscoder {

    public static func probe(url: URL) async throws -> SourceVideoInfo {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw TranscodeError.noVideoTrack }
        let (size, fps, transform, formats) = try await track.load(.naturalSize, .nominalFrameRate, .preferredTransform, .formatDescriptions)
        let duration = try await asset.load(.duration).seconds
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0

        var info = SourceVideoInfo(
            // fallback only: `naturalSize` is already corrected for non-square pixels (640 → 639), below
            // the encoded dimensions are taken from the format
            width: Int(size.width), height: Int(size.height), nominalFPS: Double(fps),
            durationSeconds: duration, fileSize: fileSize ?? 0, codec: "?",
            tenBit: false, fullRange: false, colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil,
            rotationDegrees: Int(round(atan2(transform.b, transform.a) * 180 / .pi)),
            audioTrackCount: audio.count)

        if let fd = formats.first {
            let sub = CMFormatDescriptionGetMediaSubType(fd)
            info.codec = fourCC(sub)
            let dim = CMVideoFormatDescriptionGetDimensions(fd)
            if dim.width > 0, dim.height > 0 { info.width = Int(dim.width); info.height = Int(dim.height) }
            let ext = CMFormatDescriptionGetExtensions(fd) as? [String: Any] ?? [:]
            if let par = ext[kCMFormatDescriptionExtension_PixelAspectRatio as String] as? [String: Any],
               let h = (par[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? NSNumber)?.intValue,
               let v = (par[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? NSNumber)?.intValue,
               h > 0, v > 0, h != v {
                info.pixelAspect = [h, v]
            }
            if let clap = ext[kCMFormatDescriptionExtension_CleanAperture as String] as? [String: Any] {
                var c: [String: Double] = [:]
                for k in [kCMFormatDescriptionKey_CleanApertureWidth, kCMFormatDescriptionKey_CleanApertureHeight,
                          kCMFormatDescriptionKey_CleanApertureHorizontalOffset, kCMFormatDescriptionKey_CleanApertureVerticalOffset] {
                    if let n = clap[k as String] as? NSNumber { c[k as String] = n.doubleValue }
                }
                info.cleanAperture = c
            }
            info.colorPrimaries = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
            info.transferFunction = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            info.yCbCrMatrix = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
            info.fullRange = (ext[kCMFormatDescriptionExtension_FullRangeVideo as String] as? Bool) ?? false
            let bpc = ext[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int
            info.tenBit = (bpc ?? 8) > 8 || info.isHDR
        }
        return info
    }

    /// Clean aperture that matters: none if absent or if it covers the whole frame without moving it
    /// (some files declare one wider than the picture, e.g. 607 on 606: players show everything).
    static func effectiveCleanAperture(_ i: SourceVideoInfo) -> [String: Double]? {
        guard let c = i.cleanAperture else { return nil }
        let w = c[kCMFormatDescriptionKey_CleanApertureWidth as String] ?? 0
        let h = c[kCMFormatDescriptionKey_CleanApertureHeight as String] ?? 0
        let x = c[kCMFormatDescriptionKey_CleanApertureHorizontalOffset as String] ?? 0
        let y = c[kCMFormatDescriptionKey_CleanApertureVerticalOffset as String] ?? 0
        if w >= Double(i.width), h >= Double(i.height), x == 0, y == 0 { return nil }
        return c
    }

    /// The aperture (centred, with an offset from the centre) fits inside the encoded frame.
    static func cleanApertureFits(_ c: [String: Double], width: Int, height: Int) -> Bool {
        guard let w = c[kCMFormatDescriptionKey_CleanApertureWidth as String],
              let h = c[kCMFormatDescriptionKey_CleanApertureHeight as String], w > 0, h > 0 else { return false }
        let x = c[kCMFormatDescriptionKey_CleanApertureHorizontalOffset as String] ?? 0
        let y = c[kCMFormatDescriptionKey_CleanApertureVerticalOffset as String] ?? 0
        return abs(x) + w / 2 <= Double(width) / 2 && abs(y) + h / 2 <= Double(height) / 2
    }

    /// Compatibility with the spike: average bitrate.
    public static func transcode(
        source: URL, destination: URL, bitrate: Int,
        extraMetadata: [AVMetadataItem] = [], progress: ((Double) -> Void)? = nil
    ) async throws {
        try await transcode(source: source, destination: destination, rate: .averageBitrate(bitrate),
                            extraMetadata: extraMetadata, progress: progress)
    }

    /// Re-compresses `source` into `destination` (HEVC, .mov).
    /// - Parameters:
    ///   - rate: constant quality or average bitrate
    ///   - timeRange: if present, encodes only this stretch (samples for the quality search).
    ///     Timestamps stay the original's.
    ///   - includeAudio: false for samples
    ///   - extraMetadata: additional QuickTime metadata (e.g. the "processed by" marker).
    ///   - allowFrameReordering: B-frames. Without them, the last frame shown is also the last decoded and the
    ///     encoder keeps its duration (with reordering it sometimes recomputes it).
    public static func transcode(
        source: URL,
        destination: URL,
        rate: RateControl,
        timeRange: CMTimeRange? = nil,
        includeAudio: Bool = true,
        extraMetadata: [AVMetadataItem] = [],
        allowFrameReordering: Bool = true,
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

        // --- video: decoded into pixel buffers in the native format (8/10 bit, full/video range)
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

        // Note: AVAssetWriter accepts only a subset of the VideoToolbox keys (DataRateLimits is not among them).
        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: max(1, Int(info.nominalFPS.rounded())),
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
            AVVideoAllowFrameReorderingKey: allowFrameReordering,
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
        // geometry as in the original: same encoded pixels, same pixel aspect ratio and same visible area
        if let par = info.pixelAspect {
            vSettings[AVVideoPixelAspectRatioKey] = [
                AVVideoPixelAspectRatioHorizontalSpacingKey: par[0], AVVideoPixelAspectRatioVerticalSpacingKey: par[1],
            ]
        }
        // an aperture out of bounds would make AVAssetWriterInput throw an exception (the app quits);
        // fractional values cannot be expressed here: in both cases the copy goes without it and verification
        // rejects it, leaving the video untouched
        if let c = Self.effectiveCleanAperture(info), Self.cleanApertureFits(c, width: info.width, height: info.height),
           let w = c[kCMFormatDescriptionKey_CleanApertureWidth as String],
           let h = c[kCMFormatDescriptionKey_CleanApertureHeight as String] {
            let x = c[kCMFormatDescriptionKey_CleanApertureHorizontalOffset as String] ?? 0
            let y = c[kCMFormatDescriptionKey_CleanApertureVerticalOffset as String] ?? 0
            if [w, h, x, y].allSatisfy({ $0 == $0.rounded() }) {
                vSettings[AVVideoCleanApertureKey] = [
                    AVVideoCleanApertureWidthKey: Int(w), AVVideoCleanApertureHeightKey: Int(h),
                    AVVideoCleanApertureHorizontalOffsetKey: Int(x), AVVideoCleanApertureVerticalOffsetKey: Int(y),
                ]
            }
        }
        if let p = info.colorPrimaries, let t = info.transferFunction, let m = info.yCbCrMatrix {
            vSettings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: p, AVVideoTransferFunctionKey: t, AVVideoYCbCrMatrixKey: m,
            ]
        }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        vIn.expectsMediaDataInRealTime = false
        vIn.transform = transform            // rotation as a matrix, never applied to the pixels
        // same timescale as the source: with the default one (600) instants are rounded
        // to 1/600 s and a video at 6000 or 90000 ticks per second moves frames by 1–2 ms
        let srcScale = try await vTrack.load(.naturalTimeScale)
        if srcScale > 0 {
            vIn.mediaTimeScale = srcScale
            writer.movieTimeScale = srcScale   // edit lists too, without rounding
        }
        vIn.metadata = try await vTrack.load(.metadata)   // lens, focal length, aperture…
        vIn.marksOutputTrackAsEnabled = try await vTrack.load(.isEnabled)
        if let lang = try await vTrack.load(.languageCode) { vIn.languageCode = lang }
        if let tag = try await vTrack.load(.extendedLanguageTag) { vIn.extendedLanguageTag = tag }
        guard writer.canAdd(vIn) else { throw TranscodeError.cannotAddInput("video writer") }
        writer.add(vIn)

        // --- audio: passthrough of every track
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []   // audio and metadata: passthrough
        var inputs: [CMPersistentTrackID: AVAssetWriterInput] = [vTrack.trackID: vIn]
        for at in aTracks {
            let out = AVAssetReaderTrackOutput(track: at, outputSettings: nil)
            out.alwaysCopiesSampleData = false
            let hint = try await at.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            // a disabled commentary track must stay disabled, with its language
            input.marksOutputTrackAsEnabled = try await at.load(.isEnabled)
            input.metadata = try await at.load(.metadata)
            if let lang = try await at.load(.languageCode) { input.languageCode = lang }
            if let tag = try await at.load(.extendedLanguageTag) { input.extendedLanguageTag = tag }
            if reader.canAdd(out), writer.canAdd(input) {
                reader.add(out); writer.add(input); audioPairs.append((out, input))
                inputs[at.trackID] = input
            }
        }

        // --- timed metadata (orientation, detected faces, Live Photo…): passthrough with their links
        let emptyMetadata = includeAudio ? try await Self.emptyTimedMetadataTrackIDs(in: asset) : []
        if includeAudio {
            let mTracks = try await asset.loadTracks(withMediaType: .metadata)
            for mt in mTracks where !emptyMetadata.contains(mt.trackID) {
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

        // --- links between tracks, for all of them: "cdsc" (the metadata describes the video track), "fall" (APAC
        // spatial audio falls back to AAC where it is not supported)… In the full copy every link must be there.
        for t in try await asset.load(.tracks) {
            guard let input = inputs[t.trackID] else { continue }
            for type in try await t.load(.availableTrackAssociationTypes) {
                for ref in try await t.loadAssociatedTracks(ofType: type) {
                    guard let target = inputs[ref.trackID] else {
                        // a link to an empty metadata track goes with it
                        if includeAudio, !emptyMetadata.contains(ref.trackID) {
                            throw TranscodeError.cannotAddInput("legame \(type.rawValue)")
                        }
                        continue   // sample for the quality search: video only
                    }
                    guard input.canAddTrackAssociation(withTrackOf: target, type: type.rawValue) else {
                        throw TranscodeError.cannotAddInput("legame \(type.rawValue)")
                    }
                    input.addTrackAssociation(withTrackOf: target, type: type.rawValue)
                }
            }
        }

        // --- container metadata: all the original's QuickTime ones + extras
        let sourceMetadata = try await Self.portableMetadata(asset.load(.metadata))
        writer.metadata = sourceMetadata + extraMetadata

        guard writer.startWriting() else { throw TranscodeError.writerFailed(writer.error) }
        guard reader.startReading() else { throw TranscodeError.readerFailed(reader.error) }
        writer.startSession(atSourceTime: timeRange?.start ?? .zero)

        // decoded frames arrive without a duration: for the last one the encoder would make one up
        // (the previous interval or the nominal frame rate). It gets the real one: up to the end of the track.
        let lastFrameEnd: CMTime? = timeRange == nil ? try await vTrack.load(.timeRange).end : nil
        let total = (timeRange?.duration ?? duration).seconds
        let origin = timeRange?.start.seconds ?? 0
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await pump(output: vOut, input: vIn, queue: DispatchQueue(label: "transcode.video"),
                           lastSampleEnd: lastFrameEnd) { pts in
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
        // the session ends where the original ends: without this, the edit list reaches the end of the last
        // sample and the last frame (which the original trims) lasts a few milliseconds longer
        writer.endSession(atSourceTime: timeRange?.end ?? duration)
        await writer.finishWriting()
        if writer.status != .completed { throw TranscodeError.writerFailed(writer.error) }

        // every track ends where it ends in the original (AVAssetWriter closes them all together, rounding)
        if timeRange == nil { try TrackEnds.copy(from: source, to: destination) }
        // creation dates of movie, tracks and media = original (AVAssetWriter puts the compression time)
        try ContainerDates.copy(from: ContainerDates.read(source), to: destination)

        // file modification date = original (useful for the Finder; Photos uses the QuickTime metadata)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: source.path),
           let mdate = attrs[.modificationDate] as? Date {
            try? FileManager.default.setAttributes([.modificationDate: mdate], ofItemAtPath: destination.path)
        }
    }

    /// Copies samples from an output to an input. Timestamps are NOT touched (variable frame rate preserved).
    /// With `lastSampleEnd` the last frame gets the duration that takes it to that instant: one frame is
    /// always held back to know which one is the last.
    private static func pump(
        output: AVAssetReaderOutput,
        input: AVAssetWriterInput,
        queue: DispatchQueue,
        lastSampleEnd: CMTime? = nil,
        onSample: ((CMTime) -> Void)?
    ) async {
        final class State: @unchecked Sendable { var done = false; var hold = HoldLastFrame<CMSampleBuffer>() }
        let state = State()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                guard !state.done else { return }
                func finish() { input.markAsFinished(); state.done = true; cont.resume() }
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer() else {
                        if let last = state.hold.finish(), !input.append(lastSampleEnd.map { withEnd(last, $0) } ?? last) {
                            return finish()
                        }
                        return finish()
                    }
                    onSample?(CMSampleBufferGetPresentationTimeStamp(sample))
                    let ready = lastSampleEnd == nil ? [sample]
                        : state.hold.push(sample, isFrame: CMSampleBufferGetNumSamples(sample) > 0)
                    for s in ready where !input.append(s) { return finish() }
                }
            }
        }
    }

    /// The same frame with the duration that makes it end at `end` (unchanged if not possible, or if the buffer
    /// has its own output times or trims: the copy with new times would lose them or apply them to the new duration).
    private static func withEnd(_ sample: CMSampleBuffer, _ end: CMTime) -> CMSampleBuffer {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isNumeric, end.isNumeric, CMTimeCompare(end, pts) > 0,
              CMTimeCompare(CMSampleBufferGetOutputPresentationTimeStamp(sample), pts) == 0,
              CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart, attachmentModeOut: nil) == nil,
              CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd, attachmentModeOut: nil) == nil,
              CMGetAttachment(sample, key: kCMSampleBufferAttachmentKey_SpeedMultiplier, attachmentModeOut: nil) == nil
        else { return sample }
        var timing = CMSampleTimingInfo(duration: CMTimeSubtract(end, pts), presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1,
                                                    sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr,
              let copy else { return sample }
        return copy
    }

    /// File metadata suitable for a .mov. AVAssetWriter does not write those in ISO format (`uiso/…`, from MP4 files
    /// written by other apps): the only one we know how to convert is the software that created the file
    /// (Instagram writes `swre`), which becomes the QuickTime software entry (©swr) with the same text and the
    /// same language. The others (dates, time codes) are excluded by `hasUnportableMetadata` before compression.
    static func portableMetadata(_ items: [AVMetadataItem]) async throws -> [AVMetadataItem] {
        var out: [AVMetadataItem] = []
        for item in items {
            guard isISOSoftware(item) else { out.append(item); continue }
            guard let text = try await item.load(.stringValue) else { continue }
            let m = AVMutableMetadataItem()
            m.identifier = .quickTimeUserDataSoftware
            m.value = text as NSString
            m.dataType = kCMMetadataBaseDataType_UTF8 as String
            m.extendedLanguageTag = item.extendedLanguageTag
            m.locale = item.locale
            out.append(m)
        }
        return out
    }

    /// Timed metadata tracks with no samples and no metadata of their own (e.g. an iPhone's video-orientation
    /// track when the orientation never changes): they carry nothing, and AVAssetWriter doesn't write a track
    /// without samples. The copy goes without them and the verification doesn't count them.
    static func emptyTimedMetadataTrackIDs(in asset: AVAsset) async throws -> Set<CMPersistentTrackID> {
        var ids: Set<CMPersistentTrackID> = []
        for t in try await asset.loadTracks(withMediaType: .metadata) {
            guard try await t.load(.metadata).isEmpty else { continue }
            let r = try AVAssetReader(asset: asset)
            let o = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
            r.add(o)
            guard r.startReading() else { throw TranscodeError.readerFailed(r.error) }
            var hasSamples = false
            while let sb = o.copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(sb) > 0 { hasSamples = true; break }
            }
            let failed = r.status == .failed
            r.cancelReading()
            if failed { throw TranscodeError.readerFailed(r.error) }
            if !hasSamples { ids.insert(t.trackID) }
        }
        return ids
    }

    static func isISOSoftware(_ item: AVMetadataItem) -> Bool { item.identifier?.rawValue == "uiso/swre" }

    /// File metadata a .mov copy would lose: unresolved numeric keys (`itsk/…`, files rewritten
    /// by ffmpeg or similar) and ISO keys (`uiso/…`) other than the software, which is converted.
    static func hasUnportableMetadata(_ items: [AVMetadataItem]) -> Bool {
        items.contains { item in
            let id = item.identifier?.rawValue ?? ""
            return id.hasPrefix("itsk/") || (id.hasPrefix("uiso/") && !isISOSoftware(item))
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

/// Holds back the last frame received, so its duration can be fixed at the end of the stream.
/// Frames come out one step late; an element that is not a frame (a marker) first releases
/// the held frame and then itself, so the order never changes.
struct HoldLastFrame<T> {
    private var held: T?

    /// Elements to write now, in order.
    mutating func push(_ x: T, isFrame: Bool) -> [T] {
        let out = held.map { [$0] } ?? []
        if isFrame { held = x; return out }
        held = nil
        return out + [x]
    }

    /// The last frame, if it is also the last element of the stream.
    mutating func finish() -> T? {
        defer { held = nil }
        return held
    }
}
