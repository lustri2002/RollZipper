import XCTest

final class PhotoCompressionTests: XCTestCase {
    private var folder: URL!
    private let candidate = PhotoCandidate(id: "original", filename: "image.jpg", format: .jpeg, width: 100, height: 100)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testImportVerifiesCopyBeforeAddingOriginalToReview() async throws {
        let library = FakeLibrary()
        let pipeline = pipeline(library)
        try await pipeline.run([candidate]) { _, _ in }
        let jobs = try await pipeline.jobs()
        XCTAssertEqual(jobs.first?.status, .verified)
        let before = await library.reviewed
        XCTAssertTrue(before.isEmpty)
        let review = try await pipeline.prepareReview()
        XCTAssertEqual(review.count, 1)
        let reviewed = await library.reviewed
        XCTAssertEqual(reviewed, ["original"])
    }

    func testWrongCopyBytesAreRecheckedWithoutNewImport() async throws {
        let library = FakeLibrary()
        await library.mismatch(true)
        let pipeline = pipeline(library)
        try await pipeline.run([candidate]) { _, _ in }
        let first = try await pipeline.jobs()
        XCTAssertEqual(first.first?.status, .imported)
        let review = try await pipeline.prepareReview()
        XCTAssertEqual(review.count, 0)
        await library.mismatch(false)
        try await self.pipeline(library).run([candidate]) { _, _ in }
        let jobs = try await pipeline.jobs()
        XCTAssertEqual(jobs.first?.status, .verified)
        let imports = await library.imports
        XCTAssertEqual(imports, 1)
    }

    func testAmbiguousImportWithoutPlaceholderBlocksNewCopies() async throws {
        let library = FakeLibrary()
        await library.interruptBeforePlaceholder()
        try await pipeline(library).run([candidate]) { _, _ in }
        try await pipeline(library).run([candidate]) { _, _ in }
        let result = try await pipeline(library).jobs()
        XCTAssertEqual(result.first?.status, .prepared)
        let imports = await library.imports
        XCTAssertEqual(imports, 1)
    }

    func testImportInterruptedAfterPlaceholderRecoversTheExactCopy() async throws {
        let library = FakeLibrary()
        await library.interruptAfterPlaceholder()
        try await pipeline(library).run([candidate]) { _, _ in }
        try await pipeline(library).run([candidate]) { _, _ in }
        let result = try await pipeline(library).jobs()
        XCTAssertEqual(result.first?.status, .verified)
        let imports = await library.imports
        XCTAssertEqual(imports, 1)
    }

    func testRegistryFailureStopsBeforeImport() async throws {
        let library = FakeLibrary()
        let store = folder.appendingPathComponent("jobs")
        try Data().write(to: store)
        do {
            try await pipeline(library).run([candidate]) { _, _ in }
            XCTFail("An unwritable registry must stop the batch.")
        } catch { }
        let imports = await library.imports
        XCTAssertEqual(imports, 0)
    }

    func testChangedCopyIsRemovedFromReviewOnRefresh() async throws {
        let library = FakeLibrary()
        let pipeline = pipeline(library)
        try await pipeline.run([candidate]) { _, _ in }
        let before = try await pipeline.prepareReview()
        XCTAssertEqual(before.count, 1)
        await library.editCopy()
        let after = try await pipeline.prepareReview()
        XCTAssertEqual(after.count, 0)
        let reviewed = await library.reviewed
        XCTAssertTrue(reviewed.isEmpty)
    }

    func testCancellingAnImportInFlightKeepsItsIdentifierForRetry() async throws {
        let library = FakeLibrary()
        await library.pauseNextImport()
        let pipeline = pipeline(library)
        let selected = candidate
        let running = Task { try await pipeline.run([selected]) { _, _ in } }
        await library.waitForImport()
        running.cancel()
        await library.finishImport()
        do {
            try await running.value
            XCTFail("The batch should stop after the in-flight import.")
        } catch is CancellationError { }
        let stopped = try await pipeline.jobs()
        XCTAssertEqual(stopped.first?.status, .imported)
        XCTAssertEqual(stopped.first?.copyID, "copy")
        try await self.pipeline(library).run([candidate]) { _, _ in }
        let imports = await library.imports
        XCTAssertEqual(imports, 1)
    }

    func testSecondPipelineCannotStartWhileImportIsInFlight() async throws {
        let library = FakeLibrary()
        await library.pauseNextImport()
        let pipeline = pipeline(library)
        let selected = candidate
        let running = Task { try await pipeline.run([selected]) { _, _ in } }
        await library.waitForImport()
        do {
            try await self.pipeline(library).run([candidate]) { _, _ in }
            XCTFail("The second pipeline must leave the registry and Photos untouched.")
        } catch PhotoCompressionError.busy { }
        catch {
            await library.finishImport()
            throw error
        }
        await library.finishImport()
        try await running.value
        let imports = await library.imports
        XCTAssertEqual(imports, 1)
    }

    func testLibraryIndexReportsExaminedFilesEvenWhenNoneAreCompressible() async throws {
        let partial = expectation(description: "Some photos examined")
        let finished = expectation(description: "All photos examined")

        let index = try await pipeline(FakeLibrary()).libraryIndex { examined, total in
            XCTAssertEqual(total, 3)
            if examined == 2 { partial.fulfill() }
            if examined == 3 { finished.fulfill() }
        }

        await fulfillment(of: [partial, finished], timeout: 1, enforceOrder: true)
        XCTAssertTrue(index.bySize.isEmpty)
        XCTAssertEqual(index.exclusions, [.heif: 2, .livePhoto: 1])
    }

    private func pipeline(_ library: FakeLibrary) -> PhotoCompression {
        PhotoCompression(library: library, store: PhotoCompressionStore(directory: folder.appendingPathComponent("jobs")),
                         workRoot: folder.appendingPathComponent("work"), encode: { _, output in
            try Data("heic".utf8).write(to: output)
            return try PhotoFileCheck(originalBytes: 1000, copyBytes: 4, psnr: 45, digest: PhotoHEIC.digest(output))
        })
    }

    private actor FakeLibrary: PhotoLibraryAccess {
        private enum Interruption { case before, after }
        private var interruption: Interruption?
        private var wrongCopy = false
        private var changedCopy = false
        private var pauseImport = false
        private var importContinuation: CheckedContinuation<Void, Never>?
        private var startContinuation: CheckedContinuation<Void, Never>?
        private(set) var imports = 0
        private(set) var reviewed: Set<String> = []

        func scan(progress: @escaping @Sendable (Int, Int) -> Void) -> PhotoLibraryScan {
            progress(2, 3)
            progress(3, 3)
            return PhotoLibraryScan(exclusions: [.heif: 2, .livePhoto: 1])
        }
        func mismatch(_ enabled: Bool) { wrongCopy = enabled }
        func interruptBeforePlaceholder() { interruption = .before }
        func interruptAfterPlaceholder() { interruption = .after }
        func editCopy() { changedCopy = true }
        func pauseNextImport() { pauseImport = true }

        func waitForImport() async {
            if importContinuation != nil { return }
            await withCheckedContinuation { startContinuation = $0 }
        }

        func finishImport() {
            importContinuation?.resume()
            importContinuation = nil
        }

        func snapshot(_ id: String, reviewAlbum: String?) -> PhotoAssetSnapshot? {
            guard id == "original" || id == "copy" && imports > 0 else { return nil }
            let copy = id == "copy"
            return PhotoAssetSnapshot(id: id, modified: Date(timeIntervalSince1970: copy && changedCopy ? 2 : 1),
                                      filename: copy ? "image.heic" : "image.jpg", type: copy ? "public.heic" : "public.jpeg",
                                      width: 100, height: 100, created: nil, location: nil,
                                      favorite: false, hidden: false, albums: [])
        }

        func download(_ id: String, into folder: URL, maxBytes: Int64) throws -> URL {
            let url = folder.appendingPathComponent(id)
            let data = id == "copy" && !wrongCopy ? Data("heic".utf8) : Data(repeating: 3, count: 1000)
            try data.write(to: url)
            return url
        }

        func importCopy(_ file: URL, named filename: String, from original: PhotoAssetSnapshot, reviewAlbum: String?,
                        record: @escaping @Sendable (String) throws -> Void) async throws -> String {
            imports += 1
            if interruption == .before { throw CocoaError(.fileWriteUnknown) }
            try record("copy")
            if pauseImport {
                pauseImport = false
                await withCheckedContinuation {
                    importContinuation = $0
                    startContinuation?.resume()
                    startContinuation = nil
                }
            }
            if interruption == .after { throw CocoaError(.fileWriteUnknown) }
            return "copy"
        }

        func createReviewAlbum() -> String { "album" }

        func refreshReview(_ id: String, pairs: [PhotoReviewPair]) -> PhotoReview? {
            reviewed = Set(pairs.filter {
                snapshot($0.original.id, reviewAlbum: id) == $0.original && snapshot($0.copy.id, reviewAlbum: id) == $0.copy
            }.map { $0.original.id })
            return PhotoReview(title: "Test review", originalIDs: reviewed)
        }
    }
}
