import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PhotoHEICError: LocalizedError, Equatable {
    case unsupported, dimensions, encoding, orientation, color, alpha, metadata, quality, savings

    var errorDescription: String? {
        switch self {
        case .unsupported: return String(localized: "Unsupported photo format or image data.")
        case .dimensions: return String(localized: "The image dimensions could not be preserved.")
        case .encoding: return String(localized: "The HEIC file could not be created.")
        case .orientation: return String(localized: "The image orientation could not be preserved.")
        case .color: return String(localized: "The color profile could not be preserved.")
        case .alpha: return String(localized: "The transparency could not be preserved.")
        case .metadata: return String(localized: "The photo metadata could not be preserved.")
        case .quality: return String(localized: "The HEIC copy did not pass the quality check.")
        case .savings: return String(localized: "The HEIC copy saves less than 15%.")
        }
    }
}

struct PhotoFileCheck: Codable, Equatable, Sendable {
    let originalBytes: Int64
    let copyBytes: Int64
    let psnr: Double
    let digest: String
}

enum PhotoHEIC {
    private static let minimumPSNR = 40.0
    private static let minimumTilePSNR = 32.0
    private static let maximumPixels = 64_000_000

    static func encode(_ input: URL, to output: URL) throws -> PhotoFileCheck {
        let photo = try read(input, expected: [.jpeg, .png])
        let original = try Raster(photo.image, space: photo.comparisonSpace)
        let before = try bytes(input)
        var failure = PhotoHEICError.savings
        var succeeded = false
        defer {
            if !succeeded { try? FileManager.default.removeItem(at: output) }
        }
        for quality in [0.82, 0.90, 0.98] {
            try Task.checkCancellation()
            guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
                throw PhotoHEICError.encoding
            }
            let options = [kCGImageDestinationLossyCompressionQuality as String: quality] as CFDictionary
            CGImageDestinationAddImageFromSource(destination, photo.source, 0, options)
            guard CGImageDestinationFinalize(destination) else { throw PhotoHEICError.encoding }
            let after = try bytes(output)
            if !savesEnough(before, after) { continue }
            do {
                let psnr = try compare(photo, original: original, copy: read(output, expected: [.heic]))
                let check = PhotoFileCheck(originalBytes: before, copyBytes: after, psnr: psnr, digest: try digest(output))
                succeeded = true
                return check
            } catch PhotoHEICError.quality {
                failure = .quality
            } catch PhotoHEICError.alpha {
                failure = .alpha
            }
        }
        throw failure
    }

    static func inspect(_ input: URL, against output: URL) throws -> PhotoFileCheck {
        let photo = try read(input, expected: [.jpeg, .png])
        let psnr = try compare(photo, original: Raster(photo.image, space: photo.comparisonSpace), copy: read(output, expected: [.heic]))
        let before = try bytes(input), after = try bytes(output)
        guard savesEnough(before, after) else { throw PhotoHEICError.savings }
        return PhotoFileCheck(originalBytes: before, copyBytes: after, psnr: psnr, digest: try digest(output))
    }

    static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func bytes(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0 else { throw PhotoHEICError.encoding }
        return Int64(size)
    }

    private static func savesEnough(_ before: Int64, _ after: Int64) -> Bool {
        Double(after) <= Double(before) * 0.85
    }

    private struct Image {
        let source: CGImageSource
        let image: CGImage
        let properties: NSDictionary

        var orientation: Int { properties[kCGImagePropertyOrientation] as? Int ?? 1 }

        var comparisonSpace: CGColorSpace? {
            // Use the source RGB gamut so a wide-gamut image is not clipped to sRGB before scoring.
            if let space = image.colorSpace, space.model == .rgb { return space }
            return CGColorSpace(name: CGColorSpace.sRGB)
        }
    }

    private static func read(_ url: URL, expected: [UTType]) throws -> Image {
        let options = [kCGImageSourceShouldCache as String: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let identifier = CGImageSourceGetType(source) as String?,
              expected.contains(where: { $0.identifier == identifier }),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary? else {
            throw PhotoHEICError.unsupported
        }
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maximumPixels / height else { throw PhotoHEICError.dimensions }
        // Auxiliary layers need separate preservation. Leave these originals intact.
        for type in [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity,
                     kCGImageAuxiliaryDataTypePortraitEffectsMatte, kCGImageAuxiliaryDataTypeHDRGainMap] {
            if CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) != nil { throw PhotoHEICError.unsupported }
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options), image.bitsPerComponent <= 8 else {
            throw PhotoHEICError.unsupported
        }
        return Image(source: source, image: image, properties: properties)
    }

    private struct Raster {
        let context: CGContext
        let pixels: UnsafePointer<UInt8>

        init(_ image: CGImage, space: CGColorSpace?) throws {
            guard let space,
                  let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let data = context.data else { throw PhotoHEICError.encoding }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            self.context = context
            pixels = UnsafePointer(data.assumingMemoryBound(to: UInt8.self))
        }
    }

    private static func compare(_ input: Image, original: Raster, copy: Image) throws -> Double {
        let width = input.image.width, height = input.image.height
        guard width == copy.image.width, height == copy.image.height else { throw PhotoHEICError.dimensions }
        guard input.orientation == copy.orientation else { throw PhotoHEICError.orientation }
        guard let sourceProfile = input.image.colorSpace, let targetProfile = copy.image.colorSpace,
              sourceProfile == targetProfile || sameICCProfile(sourceProfile, targetProfile) else {
            throw PhotoHEICError.color
        }
        try verifyMetadata(input, copy)
        let target = try Raster(copy.image, space: input.comparisonSpace)
        return try withExtendedLifetime((original, target)) {
            var squaredError: Int64 = 0
            let side = 64
            for top in stride(from: 0, to: height, by: side) {
                try Task.checkCancellation()
                let bottom = min(top + side, height)
                for left in stride(from: 0, to: width, by: side) {
                    let right = min(left + side, width)
                    var tileError: Int64 = 0
                    for y in top..<bottom {
                        for x in left..<right {
                            let p = (y * width + x) * 4
                            guard original.pixels[p + 3] == target.pixels[p + 3] else { throw PhotoHEICError.alpha }
                            if original.pixels[p + 3] == 0 { continue }
                            for channel in 0..<3 {
                                let delta = Int(original.pixels[p + channel]) - Int(target.pixels[p + channel])
                                tileError += Int64(delta * delta)
                            }
                        }
                    }
                    guard psnr(tileError, pixels: (right - left) * (bottom - top)) >= minimumTilePSNR else {
                        throw PhotoHEICError.quality
                    }
                    squaredError += tileError
                }
            }
            let result = psnr(squaredError, pixels: width * height)
            guard result >= minimumPSNR else { throw PhotoHEICError.quality }
            return result
        }
    }

    private static func sameICCProfile(_ a: CGColorSpace, _ b: CGColorSpace) -> Bool {
        guard let profile = a.copyICCData() else { return false }
        return profile == b.copyICCData()
    }

    private static func psnr(_ error: Int64, pixels: Int) -> Double {
        error == 0 ? 100 : 10 * log10(65_025 * Double(pixels * 3) / Double(error))
    }

    private static func verifyMetadata(_ input: Image, _ copy: Image) throws {
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary,
                    kCGImagePropertyMakerAppleDictionary] {
            if let value = input.properties[key] as? NSDictionary,
               value != (copy.properties[key] as? NSDictionary) { throw PhotoHEICError.metadata }
        }

        // Encoding-specific fields are allowed to change. Compare the remaining EXIF and descriptive TIFF fields.
        let generated = Set(["ExifVersion", "FlashPixVersion", "ComponentsConfiguration",
                             "CompressedBitsPerPixel", "ColorSpace", "PixelXDimension", "PixelYDimension"])
        if let exif = input.properties[kCGImagePropertyExifDictionary] as? [String: NSObject] {
            let output = copy.properties[kCGImagePropertyExifDictionary] as? [String: NSObject] ?? [:]
            for (key, value) in exif where !generated.contains(key) && value != output[key] { throw PhotoHEICError.metadata }
        }
        if let tiff = input.properties[kCGImagePropertyTIFFDictionary] as? [String: NSObject] {
            let output = copy.properties[kCGImagePropertyTIFFDictionary] as? [String: NSObject] ?? [:]
            for key in ["DateTime", "Make", "Model", "Artist", "Copyright", "ImageDescription", "DocumentName", "Software"] {
                if let value = tiff[key], value != output[key] { throw PhotoHEICError.metadata }
            }
        }

        let originalTags = descriptiveTags(input.source)
        let copiedTags = descriptiveTags(copy.source)
        guard originalTags.allSatisfy({ copiedTags[$0.key] == $0.value }) else { throw PhotoHEICError.metadata }
    }

    private static func descriptiveTags(_ source: CGImageSource) -> [String: NSObject] {
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return [:] }
        let technicalPrefixes = Set(["tiff", "exif", "jfif", "png"])
        var tags: [String: NSObject] = [:]
        let options = [kCGImageMetadataEnumerateRecursively as String: true] as CFDictionary
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, options) { path, tag in
            if let prefix = CGImageMetadataTagCopyPrefix(tag) as String?, !technicalPrefixes.contains(prefix),
               let value = CGImageMetadataTagCopyValue(tag) as? NSObject {
                tags[path as String] = value
            }
            return true
        }
        return tags
    }
}
