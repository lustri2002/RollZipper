import ImageIO
import UniformTypeIdentifiers
import XCTest

final class PhotoHEICTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testTransparentPNGCanBeEncodedAndInspected() throws {
        let input = try fixture(.png, alpha: true)
        let copy = folder.appendingPathComponent("photo.heic")
        let result = try PhotoHEIC.encode(input, to: copy)
        XCTAssertLessThanOrEqual(Double(result.copyBytes), Double(result.originalBytes) * 0.85)
        XCTAssertGreaterThanOrEqual(result.psnr, 40)
        XCTAssertEqual(try PhotoHEIC.inspect(input, against: copy), result)
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(copy as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(image) as String?, UTType.heic.identifier)
        let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any]
        XCTAssertEqual(props?[kCGImagePropertyHasAlpha as String] as? Bool, true)
    }

    func testJPEGKeepsItsOrientationAndCaptureMetadata() throws {
        let exif = [kCGImagePropertyExifDateTimeOriginal as String: "2025:11:03 11:15:40",
                    kCGImagePropertyExifOffsetTimeOriginal as String: "+02:00"]
        let input = try fixture(.jpeg, alpha: false, extra: [
            kCGImageDestinationLossyCompressionQuality as String: 1.0,
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyExifDictionary as String: exif
        ])
        let copy = folder.appendingPathComponent("photo.heic")
        _ = try PhotoHEIC.encode(input, to: copy)
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(copy as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any])
        XCTAssertEqual(props[kCGImagePropertyOrientation as String] as? Int, 6)
        let outputExif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        XCTAssertEqual(outputExif?[kCGImagePropertyExifOffsetTimeOriginal as String] as? String, "+02:00")
        XCTAssertEqual(outputExif?[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2025:11:03 11:15:40")
    }

    func testVisiblyDifferentHEICFailsVerification() throws {
        let input = try fixture(.png, alpha: false)
        let other = try fixture(.heic, alpha: false, inverted: true)
        XCTAssertThrowsError(try PhotoHEIC.inspect(input, against: other)) {
            XCTAssertEqual($0 as? PhotoHEICError, .quality)
        }
    }

    func testWideGamutPhotosKeepTheDecodedDisplayP3Profile() throws {
        let input = try fixture(.png, alpha: false, colorSpace: CGColorSpace.displayP3)
        let copy = folder.appendingPathComponent("wide.heic")
        _ = try PhotoHEIC.encode(input, to: copy)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(copy as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.displayP3)
    }

    func testPhotoshopHeadlineIsRequiredInTheCopy() throws {
        let metadata = CGImageMetadataCreateMutable()
        XCTAssertTrue(CGImageMetadataRegisterNamespaceForPrefix(metadata,
            "http://ns.adobe.com/photoshop/1.0/" as CFString, "photoshop" as CFString, nil))
        XCTAssertTrue(CGImageMetadataSetValueWithPath(metadata, nil,
            "photoshop:Headline" as CFString, "Fixture headline" as CFString))
        let input = try fixture(.jpeg, alpha: false, extra: [kCGImageDestinationLossyCompressionQuality as String: 1.0],
                                metadata: metadata)
        let profile = try XCTUnwrap(CGImageSourceCreateWithURL(input as CFURL, nil))
        let tags = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(profile, 0, nil))
        XCTAssertEqual(CGImageMetadataCopyStringValueWithPath(tags, nil, "photoshop:Headline" as CFString) as String?,
                       "Fixture headline")
        let missingHeadline = try fixture(.heic, alpha: false)
        XCTAssertThrowsError(try PhotoHEIC.inspect(input, against: missingHeadline)) {
            XCTAssertEqual($0 as? PhotoHEICError, .metadata)
        }
    }

    func testTooSmallToSaveIsLeftAlone() throws {
        let input = try fixture(.png, alpha: false, side: 16)
        let copy = folder.appendingPathComponent("photo.heic")
        XCTAssertThrowsError(try PhotoHEIC.encode(input, to: copy)) {
            XCTAssertEqual($0 as? PhotoHEICError, .savings)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    private func fixture(_ type: UTType, alpha: Bool, side: Int = 512, inverted: Bool = false,
                         colorSpace: CFString = CGColorSpace.sRGB, extra: [String: Any] = [:],
                         metadata: CGImageMetadata? = nil) throws -> URL {
        let space = try XCTUnwrap(CGColorSpace(name: colorSpace))
        let bitmap = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        let image = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space, bitmapInfo: bitmap.rawValue))
        // Smooth shaded tiles compress better than the full-quality JPEG and PNG fixtures.
        for y in 0..<side {
            for x in 0..<side {
                let v = CGFloat((x + y) % 512) / 512
                let color = inverted ? 1 - v : v
                image.setFillColor(red: color, green: color, blue: color, alpha: alpha && x < side / 4 ? 0 : 1)
                image.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let url = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(type.preferredFilenameExtension!)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let raster = try XCTUnwrap(image.makeImage())
        if let metadata {
            CGImageDestinationAddImageAndMetadata(destination, raster, metadata, extra as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, raster, extra as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}
