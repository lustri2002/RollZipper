# New interface (sidebar, Liquid Glass, comparison) — implementation plan

> **For the implementer:** REQUIRED SKILL: superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans, one task at a time. Steps use checkboxes (`- [ ]`) to keep track.

**Goal:** rebuild the app's interface as a window with a sidebar, glass (Liquid Glass from macOS 26),
the icon's colours, video thumbnails and an in-app original/copy comparison.

**Architecture:** the logic that can be verified without Photos and without windows (batch counts, rebuilding
the test run, comparison geometry and compositor) goes in `Sources/Core`, which is also compiled into the test
target. SwiftUI views go in `Sources/App/Views/`, on top of `AppModel` and a compatibility layer for glass.
The comparison uses a single `AVPlayer` on an `AVMutableComposition` with a custom Core Image compositor.

**Technologies:** SwiftUI (macOS 14+), PhotoKit (`PHCachingImageManager`), AVFoundation (`AVVideoCompositing`),
Core Image, XcodeGen, XCTest.

**Design document:** `docs/superpowers/specs/2026-12-08-liquid-glass-interface-design.md`: the implementer
reads both that and this plan.

> Historical note: at the time the project was called OSxPhotoCompressor and the interface was in Italian, so the
> project names, quoted strings and commit messages below are those of that time. Since 0.2.0-beta.2 the app is
> called RollZipper and is in English and Italian.

## Global constraints

- Minimum version **macOS 14.0** unchanged (`project.yml`). Build SDK: macOS 27.
- The glass APIs (`glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`)
  are called **only** inside `Sources/App/Views/Glass.swift`, always behind `if #available(macOS 26, *)`.
- Interface texts in Italian; today's safety warnings stay **word for word identical**
  (copied from `OSxPhotoCompressorApp.swift`, not rewritten).
- No changes to pipeline, verification, registry and deletion. In Core only new types and functions are
  **added**; the only addition inside an existing type is `OriginalsCleaner.reviewAlbumCount()`.
- Thumbnails never download from iCloud: `PHImageRequestOptions.isNetworkAccessAllowed = false`.
- Files added → `xcodegen generate` before building.
- Tests: `xcodebuild test -project OSxPhotoCompressor.xcodeproj -scheme OSxPhotoCompressor -derivedDataPath build/test -destination 'platform=macOS' CODE_SIGN_IDENTITY=-`.
  Today's 65 tests must keep passing.
- Building the app: `xcodebuild build -project OSxPhotoCompressor.xcodeproj -scheme OSxPhotoCompressor -configuration Debug -derivedDataPath build/check CODE_SIGN_IDENTITY=-`.
- Test runs in the app stay **local** (`AppModel.localTests = true`): the Test section handles only the local
  test run; the "test album" branch of `FinishedView` is not carried over to the new views.
- Commits on the `fase2-beta` branch, one per task. No push.
- The Codex review is postponed at the user's request: it is not part of this plan.

## Points to check in review

1. **Libraries with thousands of videos:** the "To Compress" and "Excluded" grids must scroll smoothly;
   thumbnails load only for visible cells and sorted lists are not recomputed on every draw →
   checked by hand in Task 7, step 6.
2. **Test files gone or half there** (folder emptied, a file deleted by hand, "Compare" opened after the folder
   was emptied): the item leaves the Test section and the comparison shows a message, without the app quitting →
   tests `testLastLocalTestSkipsJobsWithMissingFiles` (Task 1) and `testMissingFileThrows` (Task 3).
3. **Rotated videos (iPhone portrait) and videos whose original is one frame longer than the copy** in the
   comparison: upright image and the same instant in both panes → `testRotatedVideoIsShownUpright` and
   `testShorterCopyLimitsTheTimeline` (Task 3).
4. **Wipe dragged outside the video, zoom panned past the edge:** values clamped at the edges, never an empty
   pane → `CompareLayout` tests (Task 2).
5. **End of a job with automatic deletion and automatic analysis:** the analysis starts only after the deletion
   confirmation; the message about deleted originals stays visible; during the analysis the start buttons are
   disabled → checked by hand in Task 11, step 4 (depends on PhotoKit, not unit-testable).

---

### Task 1: Batch counts, rebuilt test run, completed jobs by batch (Core)

**Files:**
- Create: `Sources/Core/BatchViews.swift`
- Test: `Tests/InterfaceLogicTests.swift` (new)

**Interfaces:**
- Produces:
  - `extension JobState { public var isFinished: Bool }`: true for `verified`, `originalDeleted`, `skipped`,
    `failed`, `checkedLocally`.
  - `public struct BatchProgress: Equatable` with `public let total: Int, done: Int, compressed: Int, skipped: Int, failed: Int`,
    `public let savedBytes: Int64`, `public var fraction: Double` (0 when `total == 0`), `public init(jobs: [Job])`.
    `compressed` counts `verified` + `originalDeleted` + `checkedLocally`; `savedBytes` is the sum of `Job.savedBytes`.
  - `public enum LastLocalTest { public static func jobs(in all: [Job], fileExists: (String) -> Bool) -> [Job] }`
  - `public enum CompletedBatches { public static func groups(_ all: [Job]) -> [(batch: String, jobs: [Job])] }`

- [ ] **Step 1: write the failing tests**

```swift
final class InterfaceLogicTests: XCTestCase {
    private func job(_ id: String, _ s: JobState, batch: String, bytes: Int64 = 100, new: Int64? = 40,
                     copy: String? = nil, orig: String? = nil, at t: TimeInterval = 0) -> Job {
        var j = Job(originalId: id, filename: "\(id).MOV", originalBytes: bytes, batch: batch)
        j.state = s; j.newBytes = new; j.localCopyPath = copy; j.localOriginalPath = orig
        j.updatedAt = Date(timeIntervalSince1970: t); return j
    }

    func testProgressCountsLocalTestCopies() {
        let p = BatchProgress(jobs: [job("a", .checkedLocally, batch: "b"), job("b", .checkedLocally, batch: "b"),
                                     job("c", .skipped, batch: "b", new: nil), job("d", .failed, batch: "b", new: nil),
                                     job("e", .pending, batch: "b", new: nil), job("f", .running, batch: "b", new: nil)])
        XCTAssertEqual(p.total, 6); XCTAssertEqual(p.done, 4); XCTAssertEqual(p.compressed, 2)
        XCTAssertEqual(p.skipped, 1); XCTAssertEqual(p.failed, 1); XCTAssertEqual(p.savedBytes, 120)
        XCTAssertEqual(p.fraction, 4.0 / 6.0, accuracy: 1e-9)
        XCTAssertEqual(BatchProgress(jobs: []).fraction, 0)
    }

    func testLastLocalTestIsTheNewestBatchWithFiles() {
        let all = [job("old", .checkedLocally, batch: "B1", copy: "/x/old-c", orig: "/x/old-o", at: 10),
                   job("n1", .checkedLocally, batch: "B2", copy: "/x/n1-c", orig: "/x/n1-o", at: 20),
                   job("n2", .skipped, batch: "B2", new: nil, at: 21),
                   job("n3", .failed, batch: "B2", new: nil, at: 22),
                   job("def", .verified, batch: "B3", at: 30)]
        let present: Set = ["/x/n1-c", "/x/n1-o"]
        let r = LastLocalTest.jobs(in: all, fileExists: present.contains)
        XCTAssertEqual(r.map(\.originalId), ["n1", "n2", "n3"])   // ordered by file name
    }

    func testLastLocalTestSkipsJobsWithMissingFiles() {
        let all = [job("a", .checkedLocally, batch: "B", copy: "/x/a-c", orig: "/x/a-o"),
                   job("b", .checkedLocally, batch: "B", copy: "/x/b-c", orig: "/x/b-o")]
        XCTAssertEqual(LastLocalTest.jobs(in: all, fileExists: ["/x/a-c", "/x/a-o", "/x/b-c"].contains).map(\.originalId), ["a"])
        XCTAssertTrue(LastLocalTest.jobs(in: all, fileExists: { _ in false }).isEmpty)
    }

    func testCompletedGroupsNewestBatchFirst() {
        let all = [job("a", .verified, batch: "B1", at: 10), job("b", .originalDeleted, batch: "B2", at: 50),
                   job("c", .verified, batch: "B2", at: 40), job("d", .checkedLocally, batch: "B3", at: 99),
                   job("e", .skipped, batch: "B1", new: nil, at: 11)]
        let g = CompletedBatches.groups(all)
        XCTAssertEqual(g.map(\.batch), ["B2", "B1"])
        XCTAssertEqual(g[0].jobs.map(\.originalId), ["b", "c"])  // most recent first
        XCTAssertEqual(g[1].jobs.map(\.originalId), ["a"])
    }
}
```

- [ ] **Step 2:** `xcodegen generate`, then the test command with `-only-testing:OSxPhotoCompressorTests/InterfaceLogicTests`.
  Expected: build error (`BatchProgress` does not exist).
- [ ] **Step 3: implement in `Sources/Core/BatchViews.swift`.**
  - `LastLocalTest.jobs`: among the `checkedLocally` jobs whose **two** paths exist, take the one with the most
    recent `updatedAt` and its `batch`. Return that batch's jobs, minus the `checkedLocally` ones without both
    files, sorted by `filename`. If there is none, `[]`.
  - `CompletedBatches.groups`: only `verified` and `originalDeleted` with a non-nil `batch`. Batches sorted by
    their maximum `updatedAt`, descending; within each batch, `updatedAt` descending.
- [ ] **Step 4:** rerun the same tests. Expected: PASS.
- [ ] **Step 5:** commit `Conteggi del lotto, prova ricostruita dal registro, completati per lotto`.

### Task 2: Comparison geometry (Core)

**Files:**
- Create: `Sources/Core/CompareLayout.swift`
- Test: `Tests/InterfaceLogicTests.swift`

**Interfaces:**
- Produces:
  - `public enum CompareMode: String, CaseIterable, Sendable { case sideBySide, wipe }`
  - `public enum CompareLayout`, with:
    - `public static let maxRenderDimension: CGFloat = 4096`
    - `public static func renderSize(source: CGSize, mode: CompareMode) -> CGSize`: `source` is the already
      rotated size. Side by side it is (2·w, h), with the wipe (w, h). If the longer side exceeds 4096 it is scaled
      down proportionally; sizes are rounded to the nearest even number.
    - `public static func viewport(source: CGSize, zoom: CGFloat, center: CGPoint) -> CGRect`: the area of
      `source` to show, in coordinates **with the origin at the top left**. `center` is normalized (0…1) and the
      area is clamped inside the image.
    - `public static func clampedCenter(_ c: CGPoint, zoom: CGFloat) -> CGPoint`: each coordinate in [1/(2z), 1−1/(2z)].
    - `public static func pannedCenter(from c: CGPoint, drag: CGSize, paneSize: CGSize, zoom: CGFloat) -> CGPoint`:
      `c − drag / (paneSize · zoom)`, then `clampedCenter`.
    - `public static func displayedRect(content: CGSize, in bounds: CGRect) -> CGRect`: `AVMakeRect` (aspect fit).
    - `public static func wipeFraction(x: CGFloat, in displayed: CGRect) -> CGFloat`: (x − minX) / width,
      clamped to 0…1.

- [ ] **Step 1: write the failing tests** (`testRenderSize`, `testViewport`, `testPanAndWipeAreClamped`)

```swift
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 1920, height: 1080), mode: .sideBySide), .init(width: 3840, height: 1080))
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 3840, height: 2160), mode: .sideBySide), .init(width: 4096, height: 1152))
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 3840, height: 2160), mode: .wipe), .init(width: 3840, height: 2160))
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 1080, height: 1920), mode: .sideBySide), .init(width: 2160, height: 1920))
let s = CGSize(width: 1920, height: 1080)
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 1, center: .init(x: 0.5, y: 0.5)), CGRect(x: 0, y: 0, width: 1920, height: 1080))
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 2, center: .init(x: 0.5, y: 0.5)), CGRect(x: 480, y: 270, width: 960, height: 540))
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 4, center: .zero), CGRect(x: 0, y: 0, width: 480, height: 270))
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 2, center: .init(x: 1, y: 1)), CGRect(x: 960, y: 540, width: 960, height: 540))
XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.5, y: 0.5), drag: .init(width: 300, height: 0), paneSize: .init(width: 1000, height: 500), zoom: 1), .init(x: 0.5, y: 0.5))
XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.5, y: 0.5), drag: .init(width: 100, height: 0), paneSize: .init(width: 1000, height: 500), zoom: 2).x, 0.45, accuracy: 1e-9)
XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.3, y: 0.5), drag: .init(width: 5000, height: 0), paneSize: .init(width: 1000, height: 500), zoom: 2).x, 0.25, accuracy: 1e-9)
let d = CGRect(x: 100, y: 0, width: 800, height: 450)
XCTAssertEqual(CompareLayout.wipeFraction(x: 50, in: d), 0)
XCTAssertEqual(CompareLayout.wipeFraction(x: 500, in: d), 0.5)
XCTAssertEqual(CompareLayout.wipeFraction(x: 2000, in: d), 1)
```

- [ ] **Step 2:** run the tests. Expected: build error.
- [ ] **Step 3:** implement `CompareLayout` with the signatures above.
- [ ] **Step 4:** run the tests. Expected: PASS.
- [ ] **Step 5:** commit `Geometria del confronto: dimensioni, zoom, tendina`.

### Task 3: Comparison compositor and composition (Core)

**Files:**
- Create: `Sources/Core/ComparisonCompositor.swift` (settings, instruction, compositor)
- Create: `Sources/Core/ComparisonComposition.swift` (construction)
- Test: `Tests/ComparisonIntegrationTests.swift` (new)

**Interfaces:**
- Uses: `CompareMode`, `CompareLayout` (Task 2); `VideoTranscoder.probe(url:)` for colour and HDR (`isHDR`,
  `colorPrimaries`, `transferFunction`, `yCbCrMatrix`).
- Produces:
  - `public final class ComparisonSettings: @unchecked Sendable`, with state protected by `OSAllocatedUnfairLock`:
    `mode: CompareMode = .sideBySide`, `wipe: CGFloat = 0.5`, `zoom: CGFloat = 1`, `center: CGPoint = (0.5, 0.5)`,
    read and written with `public func update(_ body: (inout Snapshot) -> Void)` and `public var snapshot: Snapshot`
    (`public struct Snapshot: Sendable` with the same four fields).
  - `public final class ComparisonCompositor: NSObject, AVVideoCompositing`
  - `public enum ComparisonError: Error, CustomStringConvertible { case missingFile(String), noVideoTrack(String) }`
  - `public final class ComparisonComposition`, with:
    - `public static func make(original: URL, copy: URL, settings: ComparisonSettings) async throws -> ComparisonComposition`
    - `public let asset: AVComposition`, `public let isHDR: Bool`, `public let orientedSize: CGSize`
    - `public func videoComposition() -> AVVideoComposition`: creates a **new** one on every call, with
      `renderSize` from the current mode. Assigning it again to the `AVPlayerItem` redraws the paused frame.

**Decisions already taken:**
- In the composition, the original's first video track and the copy's both start at `.zero`. The duration is
  the shorter of the two tracks. Audio tracks come only from the original.
- The instruction (`ComparisonInstruction: NSObject, AVVideoCompositionInstructionProtocol`, internal) carries the
  IDs of the two tracks, their `preferredTransform` and the reference to `ComparisonSettings`. It has
  `containsTweening = true`.
- The compositor uses a single `CIContext` (created once). For every frame:
  1. straighten both images with the orientation derived from the transform: 90° → `.right`, 180° → `.down`,
     270° → `.left`;
  2. crop the same `CompareLayout.viewport` on both (converted to Core Image coordinates, with the origin at the
     bottom left);
  3. scale to the pane size;
  4. **side by side**: original at x = 0, copy at x = pane width. **Wipe**: the full copy, with the original on
     top cropped to x < `wipe` · width.
  The gold line is **not** part of the frame: the view draws it.
- Pixel format and colour:
  - **HDR:** `kCVPixelFormatType_64RGBAHalf` for the source images and for the output; the `AVVideoComposition`
    takes `colorPrimaries`, `colorTransferFunction` and `colorYCbCrMatrix` from the source;
    `supportsHDRSourceFrames` and `supportsWideColorSourceFrames` are `true`; drawing happens in the
    `CGColorSpace.itur_2100_HLG` colour space (or `.itur_2100_PQ`, depending on the source).
  - **SDR:** `kCVPixelFormatType_32BGRA` and `CGColorSpace.itur_709`. If the source has no colour tags, the
    composition does not set them.

- [ ] **Step 1: write the failing tests.** A helper in the test file generates synthetic videos:
  `func synthVideo(_ url: URL, size: CGSize = .init(width: 320, height: 180), frames: Int = 30, fps: Int32 = 30, background: (UInt8, UInt8, UInt8), transform: CGAffineTransform = .identity) async throws`.
  It uses H.264 and BGRA. In every frame `i`, the 40×40 square at the top left has grey `i*8`, so that a
  misaligned frame shows. A second helper, `func frame(_ asset: AVAsset, _ vc: AVVideoComposition?, at: Double) async throws -> CGImage`,
  uses `AVAssetImageGenerator` with zero tolerance and `appliesPreferredTrackTransform = true`. A third,
  `meanAbsDiff(_ a: CGImage, _ b: CGImage, region: CGRect...) -> Double`, compares on a 0–255 scale after scaling
  the images down to 64 px wide.
  The original is red (200, 30, 30) and the copy blue (30, 30, 200). Every comparison is at time 0.5 s.
  - `testSideBySideShowsBothAtSameInstant`: the left half of the composed frame is compared with the original's
    frame, the right half with the copy's. Difference < 6 for both, and the left half compared with the copy > 40.
  - `testWipeSplitsAtFraction`: with `wipe = 0.25`, the 0–20 % band equal to the original and the 30–100 % band
    equal to the copy (< 6).
  - `testZoomShowsSameRegionInBothPanes`: with `zoom = 2` and `center = (0.25, 0.25)`, the left pane is compared
    with the magnified top-left quarter of the original, the right one with the same quarter of the copy (< 8).
  - `testRotatedVideoIsShownUpright`: 90° transform on both. `orientedSize` = 180×320, side-by-side `renderSize`
    = 360×320, and the left pane equal to the straightened original frame (< 6).
  - `testShorterCopyLimitsTheTimeline`: original of 30 frames, copy of 29. The composition's duration is 29/30 s,
    and at the last available instant the grey of both panes matches.
  - `testMissingFileThrows`: `make` with a copy that does not exist throws `ComparisonError.missingFile`.
  - `testHDRCompositionKeepsHLG`: uses the `hdr-4k60-hlg` sample video with the existing tests' rule (`XCTSkip`
    if missing), as both original and copy. `isHDR` is true, `colorTransferFunction` is
    `AVVideoTransferFunction_ITU_R_2100_HLG`, and a frame at 5 s is generated without errors.
- [ ] **Step 2:** run the tests (`-only-testing:OSxPhotoCompressorTests/ComparisonIntegrationTests`).
  Expected: build error.
- [ ] **Step 3:** implement compositor and composition with the decisions above.
- [ ] **Step 4:** run the tests. Expected: PASS, apart from the HDR skip if the sample video is missing.
- [ ] **Step 5:** run the full suite. Expected: the 65 earlier tests plus the new ones pass.
- [ ] **Step 6:** commit `Compositore del confronto: stesso fotogramma, affiancati, tendina, zoom, HDR`.

### Task 4: Palette and glass layer (App)

**Files:**
- Create: `Sources/App/Assets.xcassets/AccentColor.colorset`, `Gold.colorset`, `BackgroundTop.colorset`,
  `BackgroundBottom.colorset` (each with light and dark variants)
- Create: `Sources/App/Views/Glass.swift`
- Modify: `project.yml`, in the `OSxPhotoCompressor` target settings:
  `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME: AccentColor`

**Interfaces:**
- Produces:
  - `enum Palette { static let crimson = Color.accentColor; static let gold = Color("Gold"); static var background: LinearGradient }`
    (`background`: from `BackgroundTop` to `BackgroundBottom`, from top left to bottom right)
  - `extension View { func glassSurface(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View; func glassCapsule(tint: Color? = nil) -> some View; func glassButton(prominent: Bool = false) -> some View }`
  - `struct GlassGroup<Content: View>: View`, with `init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content)`:
    on macOS 26 it wraps `GlassEffectContainer`, below it returns the content as is.

**Colours:**

| Colour | Light | Dark |
|---|---|---|
| AccentColor | `#9E1B2A` | `#D8394B` |
| Gold | `#E0A526` | `#F0C25A` |
| BackgroundTop | `#F3E6D3` | `#3A1C21` |
| BackgroundBottom | `#E8CFB3` | `#1A0E10` |

**Compatibility layer:**
- **From macOS 26:**
  - `glassSurface`: `.glassEffect(.regular.tint(tint?.opacity(0.12)), in: .rect(cornerRadius:))`;
  - `glassButton`: `.buttonStyle(.glass)`, or `.glassProminent` with `prominent: true`.
- **On macOS 14 and 15:**
  - `glassSurface`: `.background(.regularMaterial, in: RoundedRectangle(cornerRadius:, style: .continuous))`
    plus a `.white.opacity(0.35)` border 0.5 wide;
  - `glassButton`: `.bordered`, or `.borderedProminent` with `prominent: true`.

- [ ] **Step 1:** create the colorsets and `Glass.swift`, then `xcodegen generate` and build the app.
  Expected: `BUILD SUCCEEDED`, with no new availability warnings.
- [ ] **Step 2:** `grep -rn "glassEffect\|GlassEffectContainer\|\.glass" Sources/App | grep -v Views/Glass.swift`.
  Expected: no results.
- [ ] **Step 3:** commit `Palette dell'icona e strato di vetro compatibile con macOS 14`.

### Task 5: Window state in AppModel

**Files:**
- Modify: `Sources/App/AppModel.swift`
- Modify: `Sources/Core/CompressionPipeline.swift` (only `OriginalsCleaner.reviewAlbumCount()`)

**Interfaces:**
- Uses: `BatchProgress`, `LastLocalTest`, `CompletedBatches` (Task 1).
- Produces:
  - `enum SidebarSection: Hashable, CaseIterable { case overview, toCompress, excluded, test, running, completed, review }`
  - in `AppModel`:
    - `@Published var section: SidebarSection = .overview`
    - `var isFirstScan: Bool`: phase `.scanning` and `summary == nil`
    - `var inlineScanProgress: Double?`: the progress if the phase is `.scanning` and `summary != nil`, otherwise nil
    - `var isWorking: Bool`: `.running` or `.paused`
    - `var canStart: Bool`: `phase == .ready && !cleaning`
    - `var progress: BatchProgress { BatchProgress(jobs: batchJobs) }`
    - `@Published private(set) var lastTestJobs: [Job]`: recomputed in the `didSet` of `jobs` with
      `LastLocalTest.jobs(in:fileExists: FileManager.default.fileExists(atPath:))`
    - `var completedGroups: [(batch: String, jobs: [Job])]`
    - `@Published private(set) var reviewAlbumCount = 0`
    - `private(set) var candidatesById: [String: VideoCandidate]`: recomputed in the `didSet` of `candidates`
    - `private(set) var eligibleBySize: [VideoCandidate]` and `excludedByReason: [(SkipReason, [VideoCandidate])]`:
      recomputed in the `didSet` of `candidates`, so grids do not re-sort on every draw
  - `public static func reviewAlbumCount() -> Int` in `OriginalsCleaner`: the videos in the replaced originals
    album, 0 if the album does not exist.

**Behaviour:**
- `start()`: right after `phase = .running`, set `section = .running`.
- `run()`, only for a **completed** job:
  1. `phase = .finished`;
  2. deletion or collection of the originals, as today;
  3. `section = isTest ? .test : .completed`;
  4. `await scan()`.
  With a pause nothing changes from today.
- `scan()`, at the end:
  1. `reviewAlbumCount = OriginalsCleaner.reviewAlbumCount()`;
  2. if `section == .running` and `!isWorking`, set `section = .overview`.
  It does not touch `lastDeletedCount` or `message`.

- [ ] **Step 1:** implement the above, then build the app and the test suite. Expected:
  `BUILD SUCCEEDED`, all tests pass. The old views still compile: this task does not touch them.
- [ ] **Step 2:** commit `AppModel: sezione scelta, analisi dentro la finestra e a fine lavoro, avanzamento che conta la prova locale`.

### Task 6: Thumbnails and shared components (App)

**Files:**
- Create: `Sources/App/ThumbnailLoader.swift`
- Create: `Sources/App/Views/Components.swift`

**Interfaces:**
- Produces:
  - `@MainActor final class ThumbnailLoader { static let shared; func image(for localIdentifier: String) async -> NSImage? }`
    - uses `PHCachingImageManager`, with `targetSize` 360×360 px and `.aspectFill`;
    - options: `isNetworkAccessAllowed = false`, `deliveryMode = .highQualityFormat`, `resizeMode = .fast`;
    - an `NSCache` (500 images) and a dictionary keeping the `PHAsset`s already found;
    - if the `Task` is cancelled, it cancels the request with `cancelImageRequest`
      (`withTaskCancellationHandler`);
    - a nil result is not cached.
  - `struct VideoThumbnail: View`, with `init(id: String, duration: Double?, dimmed: Bool = false)`:
    - square, 10 pt corners;
    - loads with `.task(id: id)`;
    - without an image it shows a neutral tile with `video`;
    - the `m:ss` duration sits at the bottom right, on a dark capsule.
  - `struct VideoGrid<Item: Identifiable, Cell: View>: View`, with `init(_ items: [Item], @ViewBuilder cell: @escaping (Item) -> Cell)`:
    a `LazyVGrid` with `GridItem(.adaptive(minimum: 130, maximum: 180), spacing: 8)`.
  - `struct StatTile: View`, with `init(title:value:detail:highlight:)`: as today, on `glassSurface`; with
    `highlight` the value is in `Palette.crimson`.
  - `struct BannerBar: View`, with `init(systemImage: String, text: String, actions: [(String, () -> Void)])`:
    a glass bar for the warnings at the bottom.
  - `struct RecoverOriginalsBanner: View`: today's red warning about originals to recover, with the same text and
    the scrolling list.
  - `struct SafetyWarnings: View`, with `init(expanded: Bool)`: today's two warnings (iCloud Shared Library;
    titles, captions and keywords), identical text.
  - `struct SpaceWarning: View`: today's warning about full iCloud storage, identical text.
  - `struct JobBadge: View`, with `init(job: Job, live: AppModel.LiveItem?)`, the mark over the thumbnail:
    - `isFinished` compressed: green ✓ and `−NN %`;
    - in progress (`live`): `Palette.gold` ring with `live.progress` and the phase name;
    - `skipped`: grey mark and the short note;
    - `failed`: orange mark;
    - `pending`: no mark (the cell is faded).

- [ ] **Step 1:** write the two files, then `xcodegen generate` and build. Expected: `BUILD SUCCEEDED`.
- [ ] **Step 2:** `grep -n "isNetworkAccessAllowed" Sources/App/ThumbnailLoader.swift`. Expected: one line with `= false`.
- [ ] **Step 3:** commit `Miniature da Foto senza download e componenti condivisi`.

### Task 7: Window with sidebar and library sections (App)

**Files:**
- Create: `Sources/App/Views/RootView.swift`, `Sources/App/Views/WelcomeCards.swift`,
  `Sources/App/Views/Sidebar.swift`, `Sources/App/Views/LibrarySections.swift`
- Modify: `Sources/App/OSxPhotoCompressorApp.swift`. Only `OSxPhotoCompressorApp`, `UpdateToggle` and Settings
  remain; `RootView`, `PermissionView`, `DeniedView`, `ScanningView`, `AnalysisView`, `StatTile`, `RunView`,
  `PausedView` and `FinishedView` are removed from here. The safety texts are first copied into the Task 6
  components.

**Interfaces:**
- Uses: AppModel (Task 5), components and glass (Tasks 4 and 6).
- Produces:
  - `struct RootView: View`. With `.needsPermission`, `.denied` or `isFirstScan` it shows the full-window cards:
    `PermissionCard`, `DeniedCard`, `FirstScanCard`. In every other case it shows `MainSplitView`.
    The red warning (`RecoverOriginalsBanner`) stays above both.
  - `struct MainSplitView: View`: `NavigationSplitView` with `Sidebar` and `SectionDetail(section:)`.
    - The toolbar contains:
      - the quality `Picker`, segmented, disabled if `!canStart`;
      - the analysis progress, if `inlineScanProgress` is not nil;
      - "Rianalizza", enabled in `ready`, `paused` and `finished` if `!cleaning`;
      - "Prova" (`glassButton`);
      - "Comprimi…" (`glassButton(prominent: true)`): opens the Task 8 sheet; for now a disabled placeholder;
      - "Pausa" if the phase is `running`, "Riprendi" if it is `paused`.
    - At the bottom of the content there are `BannerBar`s for `model.update` and `model.message`.
    - The detail background is `Palette.background`.
  - `struct Sidebar: View`: two sections, "Libreria" and "Lavori", with the document's counts. "In corso" appears
    only if `isWorking` and shows `"\(progress.done)/\(progress.total)"`. "Prova" shows the number of compressed
    `lastTestJobs`.
  - `struct OverviewSection`, top to bottom:
    - a glass "Riprendi" bar if `resumable` is not nil (today's text);
    - three `StatTile`s: videos in the library, to compress, recoverable space in crimson;
    - "I più pesanti" (`topVideos`) with thumbnail, name and size → estimated size;
    - the "Avvertenze" tile, i.e. `SafetyWarnings`, collapsed with the titles and expanded with a click.
  - `ToCompressSection`: sorted by size or by date, with a `Picker`.
  - `ExcludedSection`: `excludedByReason`, with the reason as the header.

- [ ] **Step 1:** write the views; for Prova, In corso, Completati and Originali da rivedere, `SectionDetail`
  shows a placeholder `Text` for now. Then `xcodegen generate`, build and test suite. Expected: all green.
- [ ] **Step 2:** launch the app (`open build/check/Build/Products/Debug/OSxPhotoCompressor.app`). After a rebuild
  Photos may ask for the permission again: check the screen at once and, if needed, ask the user to grant it.
- [ ] **Step 3:** screenshots of Overview, To Compress and Excluded, in light and dark appearance (switch the
  system appearance). Check that glass, colours and thumbnails are there.
- [ ] **Step 4:** "Rianalizza": the window keeps the sidebar and the progress appears in the toolbar.
- [ ] **Step 5:** check that no download started in the Photos log: in Overview the thumbnails of iCloud-only
  videos stay placeholders.
- [ ] **Step 6:** scroll "Da comprimere" (hundreds of videos) from start to end: scrolling is smooth and the CPU
  goes back to idle as soon as scrolling stops.
- [ ] **Step 7:** commit `Finestra con barra laterale, schede iniziali e sezioni della libreria`.

### Task 8: "Comprimi…" sheet (App)

**Files:**
- Create: `Sources/App/Views/CompressSheet.swift`
- Modify: `Sources/App/Views/RootView.swift` (hooks up the toolbar button)

**Interfaces:**
- Produces: `struct CompressSheet: View`, opened with `.sheet(isPresented:)` from "Comprimi…". It contains:
  - the title `"Comprimere \(n) video?"`;
  - the estimated size before → after (`eligibleBytes` → `eligibleBytes − estimatedSavings`) and the quality name;
  - the `.radioGroup` `Picker` on `model.settings.deleteMode`, with the same two labels as today;
  - right below, `SpaceWarning` and `SafetyWarnings(expanded: true)`;
  - "Annulla" (`.cancelAction`) and "Comprimi" (prominent, **without** the Return shortcut), which closes the
    sheet and calls `startAll()`.
  "Comprimi" is disabled if `!canStart` or if there is no eligible video.

- [ ] **Step 1:** write the sheet and hook it up, then build. Expected: `BUILD SUCCEEDED`.
- [ ] **Step 2:** open the sheet in the app and take a screenshot: check that the three warnings are visible
  together with the originals choice. Close with Annulla, **without starting** the real job.
- [ ] **Step 3:** commit `Foglio di conferma con la scelta degli originali e tutti gli avvisi`.

### Task 9: Job sections (App)

**Files:**
- Create: `Sources/App/Views/JobSections.swift`
- Modify: `Sources/App/Views/RootView.swift` (removes the placeholders)

**Interfaces:**
- Produces:
  - **`RunningSection`:**
    - at the top: title, `"\(done) di \(total) · risparmiati finora …"`, "Pausa" (or "Riprendi" while paused) and
      a gold-tinted `ProgressView(value: progress.fraction)`;
    - the grid of `batchJobs` in queue order, with `VideoThumbnail(id:, duration: candidatesById[id]?.durationSeconds, dimmed: state == .pending)`
      and `JobBadge(job:, live: model.live[id])`;
    - click on a cell: a popover with size before/after, quality, PSNR (`"%.1f dB"`) and the note.
  - **`TestSection`:**
    - at the top: "Mostra nel Finder" on `AppModel.localTestFolder` and the line
      "La cartella si svuota alla prova successiva.";
    - the grid of `lastTestJobs` with size before → after and percentage; skipped and failed ones with the note;
    - "Confronta" on every `checkedLocally` item, which opens the comparison with
      `openWindow(id: "compare", value: job.originalId)`;
    - if `lastTestJobs` is empty, a text explaining how to run a test.
  - **`CompletedSection`:**
    - one section for each of `completedGroups`;
    - for the `currentBatch` batch, if it is not a test:
      - "Elimina \(n) originali verificati…" if `verifiedJobs` is not empty (disabled if `cleaning`);
      - the "Spazio liberato" (`freedBytes`) or "Risparmio potenziale" (`potentialBytes`) tile;
      - today's text about `lastDeletedCount`, identical, with "Apri Foto";
    - at the bottom: "Copia rapporto diagnostico", "Segnala un problema…" and the version.
  - **`ReviewSection`:** `"\(reviewAlbumCount) originali nell'album \"\(OriginalsCleaner.reviewAlbumTitle)\""`,
    "Apri Foto" and today's text about the "Raccogli in un album" mode and about full iCloud storage.

- [ ] **Step 1:** write the sections, then build and test suite. Expected: all green.
- [ ] **Step 2:** start a local test run with the built app:
  `open build/check/Build/Products/Debug/OSxPhotoCompressor.app --args --autotest --wide-test 8`. The test folder
  is emptied automatically.
  - **During the job:** choose "In corso". The grid shows the gold rings and the counts go up with the local
    test run's videos (before they stayed at 0). One screenshot.
  - **When the job ends:** the selection moves to "Prova", the automatic analysis starts in the toolbar and the
    grid shows the videos with "Confronta". One screenshot.
- [ ] **Step 3:** commit `Sezioni In corso, Prova, Completati e Originali da rivedere`.

### Task 10: Comparison window (App)

**Files:**
- Create: `Sources/App/Views/Compare/CompareView.swift`, `ComparePlayerModel.swift`, `PlayerLayerView.swift`
- Modify: `Sources/App/OSxPhotoCompressorApp.swift`, adding
  `WindowGroup("Confronto", id: "compare", for: String.self) { $id in CompareView(jobId: id).environmentObject(model) }`

**Interfaces:**
- Uses: `ComparisonComposition`, `ComparisonSettings`, `CompareLayout` (Tasks 2 and 3).
- Produces:
  - `@MainActor final class ComparePlayerModel: ObservableObject`, with:
    - `init(original: URL, copy: URL)`; `func load() async` (errors go into `@Published var error: String?`);
    - `let player = AVPlayer()`;
    - `@Published` for `mode`, `wipe`, `zoom` (1, 2 or 4), `center`, `isPlaying`, `currentTime`, `duration`;
    - `func setMode(_:)`, `setWipe(_:)`, `setZoom(_:)`, `pan(by: CGSize, paneSize: CGSize)`,
      `togglePlay()`, `step(_ n: Int)` (with `player.currentItem?.step(byCount:)`), `seek(to: Double)`.
    Every change of mode, wipe, zoom or centre updates `ComparisonSettings` and reassigns
    `item.videoComposition = composition.videoComposition()`, so the frame is redrawn even while paused.
  - `struct PlayerLayerView: NSViewRepresentable`: an `NSView` with an `AVPlayerLayer` (`videoGravity = .resizeAspect`),
    without the system controls. The layer is exposed to the view to compute `videoRect`.
  - `struct CompareView: View`, with `init(jobId: String)`:
    - at the top: the name, `"A → B · −NN %"` and `"PSNR %.1f dB"` (from the job), in glass capsules;
    - in the centre: the player, with the "Originale"/"Copia" labels in glass capsules;
    - with the wipe: a 2 pt wide `Palette.gold` line with the ⇔ handle, draggable
      (`CompareLayout.wipeFraction`);
    - with zoom > 1: dragging on the video moves the centre;
    - at the bottom, a glass bar with ⏮ ⏯ ⏭, the timeline, the zoom selector and the
      Affiancati/Tendina selector;
    - keyboard: space = play/pause, ←/→ = one frame.
    The window is resizable, with a minimum size of 900×600.
    If the job is gone or the files are missing, a message instead of the player.

- [ ] **Step 1:** write the views, then `xcodegen generate` and build. Expected: `BUILD SUCCEEDED`.
- [ ] **Step 2:** from the Test section open "Confronta" on an SDR video and on an HDR one, if the test run has
  one. Check:
  - play and pause;
  - frame forward and back;
  - the wipe dragged while paused redraws at once;
  - 4× zoom with panning, on the same area in both panes;
  - a portrait video appears upright;
  - the HDR video, on the Mac's display, has highlights brighter than the interface's white (EDR), not dull like
    an SDR video.
  One screenshot per view.
- [ ] **Step 3:** with the next test run the folder is emptied: a comparison open on a file that is gone shows the
  message, and the app does not quit.
- [ ] **Step 4:** commit `Confronto originale/copia: affiancati, tendina, zoom, fotogramma per fotogramma`.

### Task 11: Final check and notes

**Files:**
- Modify: `CHANGELOG.md` (one entry: new interface, thumbnails, comparison, local test progress fixed)

- [ ] **Step 1:** full test suite. Expected: all green, including the earlier 65.
- [ ] **Step 2:** `grep -rn "glassEffect\|GlassEffectContainer\|\.glass\b\|\.glassProminent" Sources/App | grep -v Views/Glass.swift`.
  Expected: no results. Building with `MACOSX_DEPLOYMENT_TARGET` 14.0 gives no availability errors.
- [ ] **Step 3:** compare the warning texts with those of commit `0c8e8d5`:
  `git show 0c8e8d5:Sources/App/OSxPhotoCompressorApp.swift | grep -c "spazio iCloud è pieno"` and the same
  `grep` on `Sources/App/Views`. Expected: every earlier warning sentence is still present.
- [ ] **Step 4:** read `AppModel.run()` and check the order: deletion or collection, then section change, then
  `scan()`. That `scan()` does not reset `lastDeletedCount` or `message` is a check on the code, because real
  deletion is not tried during the beta.
- [ ] **Step 5:** the app cannot be launched on macOS 14/15 from here. Note it in the CHANGELOG as "to be tried",
  and check the `.regularMaterial` fallback by reading `Glass.swift`.
- [ ] **Step 6:** commit `Note della nuova interfaccia`.
