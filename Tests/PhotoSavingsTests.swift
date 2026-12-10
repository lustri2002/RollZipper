import XCTest

final class PhotoSavingsTests: XCTestCase {
    private func photo(_ id: String, _ format: PhotoCandidate.Format = .jpeg,
                       width: Int = 4000, height: Int = 3000, bytes: Int64? = nil,
                       date: Date? = nil) -> PhotoCandidate {
        PhotoCandidate(id: id, filename: "\(id).\(format.rawValue)", format: format,
                       width: width, height: height, originalBytes: bytes, creationDate: date)
    }

    func testSelectionUsesKnownBytesAndDoesNotIncludeUnselectedPhotos() {
        let a = photo("a", bytes: 3_000_000)
        let b = photo("b", .png, bytes: 4_000_000)
        let index = PhotoLibraryIndex([a, b])
        let first = index.estimate(for: [a])
        XCTAssertEqual(first.originalBytes, 3_000_000)
        XCTAssertEqual(first.savedBytes, 900_000)
        XCTAssertEqual(first.estimatedSourceCount, 0)
        let both = index.estimate(for: [a, b])
        XCTAssertEqual(both.originalBytes, 7_000_000)
        XCTAssertEqual(both.outputBytes, 5_100_000)
        XCTAssertEqual(both.savedBytes, 1_900_000)
    }

    func testUnknownSizeUsesTheMedianForThatFormatOnly() {
        let candidates = [photo("a", bytes: 1_200_000), photo("b", bytes: 2_400_000),
                          photo("c", bytes: 24_000_000), photo("d", .png, bytes: 1_000_000)]
        let index = PhotoLibraryIndex(candidates)
        let unknown = photo("unknown", width: 2000, height: 1500)
        let png = photo("screenshot", .png, width: 2000, height: 1500)
        XCTAssertEqual(index.sourceBytes(for: unknown), 600_000)
        XCTAssertEqual(index.sourceBytes(for: png), 250_000)
        XCTAssertEqual(index.estimate(for: [unknown, png]).estimatedSourceCount, 2)
    }

    func testAlreadyCompactAndUnsupportedPhotosDoNotContributeSavings() {
        let compact = photo("small", bytes: 1_500_000)
        let tooBig = photo("large", bytes: PhotoCompression.maximumFileBytes + 1)
        let unknown = photo("unknown", width: 0, height: 0)
        let index = PhotoLibraryIndex([compact, tooBig, unknown])
        let sum = index.estimate(for: [compact, tooBig, unknown])
        XCTAssertEqual(sum.savedBytes, 0)
        XCTAssertEqual(sum.unmeasuredCount, 1)
        XCTAssertEqual(sum.originalBytes, 1_500_000 + PhotoCompression.maximumFileBytes + 1)
        XCTAssertEqual(index.estimate(for: []).originalBytes, 0)
    }

    func testDateAndSizeOrderingAreIndependentAndNilDatesGoLast() {
        let before = Date(timeIntervalSince1970: 100)
        let after = Date(timeIntervalSince1970: 200)
        let index = PhotoLibraryIndex([
            photo("b", bytes: 3_000_000, date: after),
            photo("a", bytes: 4_000_000, date: before),
            photo("c", bytes: 4_000_000)
        ])
        XCTAssertEqual(index.bySize.map(\.id), ["a", "c", "b"])
        XCTAssertEqual(index.byDate.map(\.id), ["b", "a", "c"])
    }

    func testOverviewEstimatesOnlyPhotosThatStillNeedVerification() {
        let scanned = photo("scanned", bytes: 4_000_000)
        let verified = photo("verified", .png, bytes: 8_000_000)
        let finished = PhotoJob(candidate: verified, status: .verified)

        let summary = PhotoOverviewSummary(library: PhotoLibraryIndex([scanned, verified]), jobs: [finished])

        XCTAssertEqual(summary.count, 1)
        XCTAssertEqual(summary.estimate.originalBytes, 4_000_000)
        XCTAssertEqual(summary.estimatedSavings, 1_200_000)
    }

    func testOverviewTotalsReconcileWithScanExclusionsAndVerifiedOriginals() {
        let eligible = photo("eligible", bytes: 4_000_000)
        let verified = photo("verified", .png, bytes: 8_000_000)
        let missing = photo("missing")
        let scan = PhotoLibraryIndex([eligible, verified], exclusions: [.heif: 12, .livePhoto: 2, .otherFormat: 4])
        let jobs = [
            PhotoJob(candidate: verified, status: .verified),
            PhotoJob(candidate: missing, status: .verified),
            PhotoJob(candidate: eligible, status: .skipped),
        ]

        let summary = PhotoOverviewSummary(library: scan, jobs: jobs)

        XCTAssertEqual(summary.count, 1)
        XCTAssertEqual(summary.excludedCount, 19)
        XCTAssertEqual(summary.analyzedCount, 20)
        XCTAssertEqual(summary.exclusions, [.heif: 12, .livePhoto: 2, .otherFormat: 4, .verifiedCopy: 1])
        XCTAssertEqual(summary.estimatedSavings, 1_200_000)
    }

    func testOverviewDistinguishesUnavailableEstimateFromZeroSavings() {
        let unknown = photo("unknown", width: 0, height: 0)
        let compact = photo("compact", bytes: 1_000_000)

        let unavailable = PhotoOverviewSummary(library: PhotoLibraryIndex([unknown]), jobs: [])
        let measured = PhotoOverviewSummary(library: PhotoLibraryIndex([unknown, compact]), jobs: [])
        let empty = PhotoOverviewSummary(library: PhotoLibraryIndex([]), jobs: [])

        XCTAssertNil(unavailable.estimatedSavings)
        XCTAssertEqual(measured.estimatedSavings, 0)
        XCTAssertEqual(measured.estimate.unmeasuredCount, 1)
        XCTAssertEqual(empty.estimatedSavings, 0)
        XCTAssertEqual(empty.analyzedCount, 0)
        XCTAssertTrue(empty.exclusions.isEmpty)
    }

    func testOldRegistryCandidateDecodesWithoutTheNewMetadata() throws {
        let data = Data(#"{"id":"a","filename":"a.JPG","format":"JPEG","width":4000,"height":3000}"#.utf8)
        let candidate = try JSONDecoder().decode(PhotoCandidate.self, from: data)
        XCTAssertNil(candidate.originalBytes)
        XCTAssertNil(candidate.creationDate)
        XCTAssertEqual(candidate.id, "a")
    }
}
