import Foundation

struct PhotoSavingsEstimate: Equatable, Sendable {
    var originalBytes: Int64 = 0
    var outputBytes: Int64 = 0
    var estimatedSourceCount = 0
    var unmeasuredCount = 0

    var savedBytes: Int64 { originalBytes - outputBytes }
}

enum PhotoExclusionReason: CaseIterable, Hashable, Sendable {
    case heif, raw, otherFormat, livePhoto, burst, unsupportedResources, externalSource, verifiedCopy
}

struct PhotoLibraryScan: Sendable {
    var candidates: [PhotoCandidate] = []
    var exclusions: [PhotoExclusionReason: Int] = [:]
}

/// The same JPEG and PNG originals that are available in the Photos area.
struct PhotoOverviewSummary {
    let count: Int
    let estimate: PhotoSavingsEstimate
    let exclusions: [PhotoExclusionReason: Int]
    let verifiedIDs: Set<String>

    var excludedCount: Int { exclusions.values.reduce(0, +) }
    var analyzedCount: Int { count + excludedCount }

    init(library: PhotoLibraryIndex, jobs: [PhotoJob]) {
        let verified = Set(jobs.lazy.filter { $0.status == .verified }.map(\.id))
        let available = library.bySize.filter { !verified.contains($0.id) }
        count = available.count
        estimate = library.estimate(for: available)
        verifiedIDs = verified

        var reasons = library.exclusions
        let withVerifiedCopy = library.bySize.count - available.count
        if withVerifiedCopy > 0 { reasons[.verifiedCopy, default: 0] += withVerifiedCopy }
        exclusions = reasons
    }

    var estimatedSavings: Int64? {
        if count > 0, count == estimate.unmeasuredCount { return nil }
        return estimate.savedBytes
    }
}

/// Build once per Photos scan so changing the selection never needs a PhotoKit request or a sort.
struct PhotoLibraryIndex: Sendable {
    let bySize: [PhotoCandidate]
    let byDate: [PhotoCandidate]
    let exclusions: [PhotoExclusionReason: Int]
    private let bytesPerPixel: [PhotoCandidate.Format: Double]

    init(_ photos: [PhotoCandidate], exclusions: [PhotoExclusionReason: Int] = [:]) {
        self.exclusions = exclusions
        var samples: [PhotoCandidate.Format: [Double]] = [:]
        for photo in photos {
            let pixels = Self.pixels(photo)
            if let bytes = photo.originalBytes, bytes > 0, pixels > 0 {
                samples[photo.format, default: []].append(Double(bytes) / pixels)
            }
        }
        let densities = samples.mapValues { values in
            let sorted = values.sorted()
            let midpoint = sorted.count / 2
            return sorted.count.isMultiple(of: 2)
                ? (sorted[midpoint - 1] + sorted[midpoint]) / 2
                : sorted[midpoint]
        }
        bytesPerPixel = densities
        let withBytes = photos.map { (photo: $0, bytes: Self.sourceBytes(for: $0, densities: densities) ?? 0) }
        bySize = withBytes.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return Self.filenameOrder($0.photo, $1.photo)
        }.map(\.photo)
        byDate = photos.sorted {
            let first = $0.creationDate ?? .distantPast, second = $1.creationDate ?? .distantPast
            if first != second { return first > second }
            return Self.filenameOrder($0, $1)
        }
    }

    func sourceBytes(for photo: PhotoCandidate) -> Int64? {
        Self.sourceBytes(for: photo, densities: bytesPerPixel)
    }

    func estimate(for selection: [PhotoCandidate]) -> PhotoSavingsEstimate {
        var estimate = PhotoSavingsEstimate()
        for photo in selection {
            guard let source = sourceBytes(for: photo) else {
                estimate.unmeasuredCount += 1
                continue
            }
            if (photo.originalBytes ?? 0) <= 0 { estimate.estimatedSourceCount += 1 }
            estimate.originalBytes += source
            estimate.outputBytes += Self.projectedBytes(for: photo, source: source)
        }
        return estimate
    }

    private static func sourceBytes(for photo: PhotoCandidate, densities: [PhotoCandidate.Format: Double]) -> Int64? {
        if let source = photo.originalBytes, source > 0 { return source }
        let area = pixels(photo)
        guard area > 0 else { return nil }
        // Format-specific fallback densities for scans where Photos supplies no original sizes.
        let density = densities[photo.format] ?? (photo.format == .jpeg ? 0.20 : 0.55)
        let estimate = (area * density).rounded()
        return Int64(min(max(estimate, 1), Double(PhotoCompression.maximumFileBytes + 1)))
    }

    private static func projectedBytes(for photo: PhotoCandidate, source: Int64) -> Int64 {
        let area = pixels(photo)
        guard source <= PhotoCompression.maximumFileBytes, area <= Double(PhotoHEIC.maximumPixels) else { return source }
        // An indicative forecast before encoding. The pixel floor leaves already compact originals at full size.
        let ratio = photo.format == .jpeg ? 0.70 : 0.75
        let expected = Int64(max(16_384, area * 0.12, Double(source) * ratio).rounded())
        return PhotoHEIC.savesEnough(source, expected) ? expected : source
    }

    private static func pixels(_ photo: PhotoCandidate) -> Double {
        Double(max(0, photo.width)) * Double(max(0, photo.height))
    }

    private static func filenameOrder(_ a: PhotoCandidate, _ b: PhotoCandidate) -> Bool {
        (a.filename, a.id) < (b.filename, b.id)
    }
}
