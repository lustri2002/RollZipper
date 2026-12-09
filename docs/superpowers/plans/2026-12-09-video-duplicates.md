# Video duplicates — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** find videos in the Photos library that are the same whole recording (any codec, scale, rotation, metadata), propose which copy to keep, and after the user's confirmation carry favorite/hidden/albums to the keeper and delete the other copies with one Photos confirmation.

**Architecture:** the spec's per-asset cache invalidation is done with PhotoKit modification dates stored in each pair verdict (`PairKey`), which covers app restarts too, instead of a change observer. Pure logic (grouping, keeper choice, metadata merge, resolution rules, persistence) lives in `Sources/Core` and is unit-tested. Everything that touches PhotoKit goes through one struct of closures, `DuplicateLibrary`, so the finder and the resolver are tested with fakes; the real implementation is `DuplicateLibrary.photoKit`. Frame comparison (`FrameMatcher`) and thumbnail feature prints (`ThumbnailPrint`) are AVFoundation/Vision code with integration tests on synthetic clips. The app adds a **Duplicates** sidebar section on top of `AppModel`.

**Tech Stack:** Swift 5, SwiftUI (macOS 14+), PhotoKit, AVFoundation, Vision (`VNGenerateImageFeaturePrintRequest`), XCTest, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-12-09-video-duplicates-design.md` — read it with this plan.

## Global Constraints

- macOS 14.0 minimum (`project.yml`), public Apple APIs only, no third-party binaries (CONTRIBUTING).
- Repository text in English (code, comments, commit messages, docs). Registry notes stay Italian like today's (`SkipReason.label`); UI strings are English keys with Italian translations in `Sources/App/Localizable.xcstrings` (`testStringCatalogIsComplete` enforces it).
- Commit messages: **no** `Co-Authored-By` or any Claude attribution (owner's standing rule).
- Work on branch `video-duplicates` from `main`, one commit per task. No push.
- New files → `xcodegen generate` before building.
- Tests: `xcodebuild test -project RollZipper.xcodeproj -scheme RollZipper -derivedDataPath build/test -destination 'platform=macOS' CODE_SIGN_IDENTITY=-` (add `-only-testing:RollZipperTests/<Class>` for one class). All existing tests keep passing.
- Build: `xcodebuild build -project RollZipper.xcodeproj -scheme RollZipper -configuration Debug -derivedDataPath build/check CODE_SIGN_IDENTITY=-`.
- After each task, Codex review (owner's standing rule), in the background:
  `perl -e 'alarm 1800; exec @ARGV' /Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex exec -m gpt-6.2-sol -s read-only -C /Users/alessiolustri/Workspace/OSxPhotoCompressor "Review the last commit against docs/superpowers/specs/2026-12-09-video-duplicates-design.md and docs/superpowers/plans/2026-12-09-video-duplicates.md: real bugs only" </dev/null`. Weigh findings, fix the real ones, rerun tests.
- Thumbnails never download: `PHImageRequestOptions.isNetworkAccessAllowed = false`.
- Shared-album assets (`.typeCloudShared`) are never candidates, never deleted.
- Deletion only through one `PHAssetChangeRequest.deleteAssets` per resolve action, with the re-check **inside** the change block (as `OriginalsCleaner.deleteVerifiedOriginals` does).
- Starting thresholds (calibrated in Task 9, each defined once as a `static let` in `DuplicateThresholds`): duration tolerance `0.1` s, aspect tolerance `0.02` (on long/short ratio), feature-print distance `0.6`, frame PSNR `28` dB on 256-px-long-side luma, `8` sampled frames.

## Review Focus

1. **Two different clips of the same scene with the same length** (tripod, consecutive takes) must never be grouped → `testSameSceneDifferentMomentsDoNotMatch` (Task 4) and `testRejectedPairIsNotGrouped` (Task 6).
2. **A download that fails or stalls** (iCloud) must leave the pair unconfirmed and reported, not silently dropped forever nor guessed → `testDownloadFailureLeavesPairUnconfirmedAndIsRetriedNextRun` (Task 6).
3. **The library changes between finding and deleting** (a copy edited, moved to a shared album, the keeper deleted) → that group is not deleted → `testGroupWithEditedCopyIsNotDeleted`, `testGroupWithMissingKeeperIsNotTouched` (Task 7).
4. **Long videos and little disk space** (a 15-minute 2.6 GB pair) → the group is skipped with a note before downloading, and temporary files are removed after each group → `testSkipsGroupWhenDiskSpaceIsShort`, `testTemporaryFilesAreRemovedAfterEachGroup` (Task 6).
5. **The user cancels the macOS confirmation** → groups stay `proposed`, nothing is recorded as resolved, metadata already merged on the keeper stays → `testCancelledConfirmationLeavesGroupsProposed` (Task 7).

---

### Task 1: Domain types, grouping and keeper choice

**Files:**
- Create: `Sources/Core/DuplicateModel.swift`, `Sources/Core/DuplicateGrouping.swift`, `Sources/Core/KeeperChoice.swift`
- Test: `Tests/DuplicateLogicTests.swift`

**Interfaces:**
- Produces (all `public`, `Codable, Equatable, Sendable` where data):
  - `enum VideoKind: String { normal, slowMotion, timeLapse, cinematic }`
  - `struct DuplicateCandidate { id: String; filename: String; duration: Double; pixelWidth: Int; pixelHeight: Int; kind: VideoKind; isEdited: Bool }`
  - `struct DuplicateFacts { creationDate: Date?; hasTimeZone: Bool; hasLocation: Bool; hasNonStandardMetadata: Bool; fileSize: Int64; codec: String; shortSide: Int; longSide: Int; bitrate: Double; isFavorite: Bool; isHidden: Bool; albumIds: [String]; isEdited: Bool; madeByRollZipper: Bool }`
  - `struct DuplicateMember { id: String; filename: String; facts: DuplicateFacts }`
  - `enum DuplicateGroupState: String { proposed, ignored, resolved, failed }`
  - `struct DuplicateGroup: Identifiable { id: String /* UUID */; members: [DuplicateMember]; proposedKeeper: String? /* nil = app cannot resolve */; chosenKeeper: String?; state: DuplicateGroupState; note: String?; updatedAt: Date; var keeper: String? { chosenKeeper ?? proposedKeeper }; var memberIds: Set<String>; var recoverableBytes: Int64 /* sum of non-keeper sizes, 0 if keeper nil */ }`
  - `enum DuplicateThresholds { static let durationTolerance = 0.1, aspectTolerance = 0.02, featurePrintDistance: Float = 0.6, minFramePSNR = 28.0, sampledFrames = 8, compareLongSide = 256 }`
  - `enum DuplicateGrouping { static func buckets(_ c: [DuplicateCandidate]) -> [[DuplicateCandidate]]; static func components(ids: [String], links: [(String, String)]) -> [[String]] }`
  - `enum KeeperChoice { static func propose(_ members: [DuplicateMember]) -> String?; static func reason(keeper: DuplicateMember, others: [DuplicateMember]) -> KeeperReason }` with `enum KeeperReason: String, Codable { edited, completeMetadata, higherQuality, smallerFile }`
  - `struct MergedMetadata: Equatable { isFavorite: Bool; isHidden: Bool; albumIds: [String] /* sorted, union */; static func of(_ members: [DuplicateMember]) -> MergedMetadata }`

- [ ] **Step 1: Create the branch** — `git switch -c video-duplicates`.

- [ ] **Step 2: Write the failing tests** in `Tests/DuplicateLogicTests.swift` (`final class DuplicateLogicTests: XCTestCase`), with a helper `cand(_ id:, dur:, w:, h:, kind: .normal, edited: false)` and `member(_ id:, ...)` building facts with defaults:

```swift
func testBucketsIgnoreRotation() {   // IMG_5346: 1920×1080 vs 1080×1920, 886.6167 vs 886.6191 s
    let b = DuplicateGrouping.buckets([cand("A", dur: 886.6167, w: 1920, h: 1080), cand("B", dur: 886.6191, w: 1080, h: 1920)])
    XCTAssertEqual(b.map { Set($0.map(\.id)) }, [["A", "B"]])
}
func testBucketsSeparateDurationsBeyondTolerance() { /* 10.0 vs 10.15 → no bucket (singletons dropped) */ XCTAssertTrue(...isEmpty) }
func testBucketsSeparateAspectRatios() { /* 1920×1080 vs 1440×1080, same duration → [] */ }
func testBucketsNeverMixKinds() { /* .normal vs .slowMotion, same size/duration → [] */ }
func testBucketsChainNeighbours() { /* 10.00, 10.08, 10.16 → one bucket of 3 (chain within tolerance) */ }
func testComponentsMergeTransitiveLinks() {
    XCTAssertEqual(DuplicateGrouping.components(ids: ["a","b","c","d"], links: [("a","b"),("b","c")]), [["a","b","c"]])
}
func testKeeperPrefersCompleteMetadata() {
    // IMG_5346: A = RollZipper copy, time zone + location, 500 MB, 1080p; B = 9.3 Mbps HEVC, non-standard metadata, 1 GB
    let a = member("A", tz: true, loc: true, nonStd: false, size: 500_653_983, short: 1080, bitrate: 4.5e6, rz: true)
    let b = member("B", tz: true, loc: true, nonStd: true, size: 1_028_336_012, short: 1080, bitrate: 9.3e6)
    XCTAssertEqual(KeeperChoice.propose([b, a]), "A")
    XCTAssertEqual(KeeperChoice.reason(keeper: a, others: [b]), .completeMetadata)
}
func testKeeperThenPrefersHigherResolutionThenBitrate() { /* equal metadata: 2160 short side beats 1080; equal res: higher bitrate wins → .higherQuality */ }
func testKeeperThenPrefersSmallerFile() { /* all equal but size → smaller, .smallerFile */ }
func testEditedCopyIsAlwaysKept() { /* edited one with worse metadata wins, reason .edited */ }
func testTwoEditedCopiesCannotBeResolved() { XCTAssertNil(KeeperChoice.propose([editedA, editedB, plainC])) }
func testMergedMetadata() {
    // favorite if any, hidden only if all, union of albums
    let m = MergedMetadata.of([member("A", fav: false, hidden: true, albums: ["x"]), member("B", fav: true, hidden: false, albums: ["y","x"])])
    XCTAssertEqual(m, MergedMetadata(isFavorite: true, isHidden: false, albumIds: ["x","y"]))
}
func testRecoverableBytesCountsOnlyNonKeepers() { /* keeper A 500, B 1000 → 1000; proposedKeeper nil → 0 */ }
```

"Complete metadata" score = `creationDate != nil` + `hasTimeZone` + `hasLocation` + `!hasNonStandardMetadata`, compared as a count; higher wins.

- [ ] **Step 3: Run** `-only-testing:RollZipperTests/DuplicateLogicTests` → FAIL (types missing). Run `xcodegen generate` first.

- [ ] **Step 4: Implement** the three files. `buckets`: group by `kind`, sort by duration, cut a chain where the gap to the previous exceeds `durationTolerance`; inside each chain cluster by `max/min` side ratio within `aspectTolerance`; drop clusters of size 1. `components`: union-find, keep size ≥ 2, members sorted, groups sorted by first id.

- [ ] **Step 5: Run tests** → PASS (new and existing).

- [ ] **Step 6: Commit** — `git add Sources/Core/Duplicate*.swift Sources/Core/KeeperChoice.swift Tests/DuplicateLogicTests.swift RollZipper.xcodeproj && git commit -m "Add duplicate grouping and keeper choice"`.

---

### Task 2: Duplicate store and the "Duplicate" exclusion

**Files:**
- Create: `Sources/Core/DuplicateStore.swift`
- Modify: `Sources/Core/LibraryScanner.swift` (`SkipReason`, `rememberedReasons`)
- Test: `Tests/DuplicateLogicTests.swift` (new `final class DuplicateStoreTests`)

**Interfaces:**
- Consumes: `DuplicateGroup`, `DuplicateGroupState` (Task 1).
- Produces:
  - `SkipReason.duplicate` — `label` `"Duplicato"`, `displayLabel` `String(localized: "Duplicate")`; added to `LibraryScanner.rememberedReasons`.
  - `public actor DuplicateStore { init(url: URL); static func defaultURL() -> URL /* same folder as JobStore.defaultURL(), "duplicates.json" */; var loadError: String? { get }; func groups() -> [DuplicateGroup]; func merge(found: [DuplicateGroup]) throws; func setKeeper(_ id: String, group: String) throws; func ignore(group: String) throws; func update(group: String, _ change: (inout DuplicateGroup) -> Void) throws; func skips() -> [String: SkipReason]; func pairVerdict(_ a: PairKey) -> Bool?; func savePairVerdicts(_ v: [PairKey: Bool]) throws; func reconcile(exists: (String) -> Bool) throws }`
  - `public struct PairKey: Hashable, Codable { a: String; b: String /* a < b */; modA: Date?; modB: Date? ; init(_ x: String, _ y: String, modX: Date?, modY: Date?) /* orders by id */ }`
- File format: `{ "groups": [DuplicateGroup], "pairs": [{ "key": PairKey, "same": Bool }] }`, atomic write, written before the in-memory change (as `JobStore`). Unreadable file → moved aside as `duplicates.corrotto-<stamp>.json`, `loadError` set; if it cannot be moved, writes blocked.

- [ ] **Step 1: Write the failing tests** (temp directory per test):

```swift
func testMergeKeepsIgnoredGroupWithSameMembers()      // ignored {A,B}; merge(found: [{A,B}]) → still one group, state .ignored
func testMergeReproposesIgnoredGroupWhenMemberJoins()  // ignored {A,B}; found {A,B,C} → one .proposed group {A,B,C}, old one removed
func testMergeKeepsChosenKeeperOfSameGroup()           // proposed {A,B} chosen B; found {A,B} (new proposedKeeper A) → chosenKeeper still B
func testMergeDropsProposalsNotFoundAgain()            // proposed {A,B}; found [] → no proposed groups; resolved/failed history kept
func testSkipsExcludeNonKeepersOfProposedGroupsOnly()  // proposed {A,B} keeper A → ["B": .duplicate]; ignored/resolved/keeper-nil groups → none
func testSkipsFollowChosenKeeper()                     // setKeeper("B") → ["A": .duplicate]
func testPairVerdictInvalidatedByModification()        // saved (A,B,modA:t1) = true; lookup with modA:t2 → nil; with t1 → true; key order irrelevant
func testReconcileMarksGroupResolvedWhenOnlyKeeperRemains() // proposed {A,B} keeper A; exists: B false → .resolved
func testReconcileLeavesGroupWhenKeeperIsGone()        // exists: A false → stays .proposed, note set
func testUnreadableFileIsSetAside()                     // garbage file → loadError non-nil, file renamed, groups() empty, writes work
func testDuplicateIsARememberedReason() {
    let c = [VideoCandidate(/* id "B", skipReason nil */)]
    XCTAssertEqual(LibraryScanner.applyRememberedSkips(c, skips: ["B": .duplicate]).first?.skipReason, .duplicate)
}
```

- [ ] **Step 2: Run** `-only-testing:RollZipperTests/DuplicateStoreTests` → FAIL.
- [ ] **Step 3: Implement** `DuplicateStore` and the `SkipReason` case; add `"Duplicate"` (it: `"Duplicato"`) to `Localizable.xcstrings`.
- [ ] **Step 4: Run all tests** → PASS (`testStringCatalogIsComplete` included).
- [ ] **Step 5: Commit** — `"Add duplicate store and Duplicate exclusion"`.

---

### Task 3: Thumbnail feature print

**Files:**
- Create: `Sources/Core/ThumbnailPrint.swift`
- Test: `Tests/DuplicateIntegrationTests.swift` (new `final class DuplicateIntegrationTests`, also hosts Task 4's tests)

**Interfaces:**
- Produces: `public struct ThumbnailPrint { static func make(_ image: CGImage) throws -> ThumbnailPrint; func distance(to other: ThumbnailPrint) throws -> Float }` wrapping `VNFeaturePrintObservation` (`VNGenerateImageFeaturePrintRequest`, default revision). Images are already upright (PhotoKit returns display orientation); `make` does no rotation.

- [ ] **Step 1: Failing test** with a helper `pattern(width:height:seed:) -> CGImage` that draws a fixed scene (shapes and gradients from `seed`) scaled to the canvas:

```swift
func testFeaturePrintSameSceneIsCloserThanDifferentScene() throws {
    let a = try ThumbnailPrint.make(pattern(width: 512, height: 288, seed: 1))
    let aSmall = try ThumbnailPrint.make(jpegRoundTrip(pattern(width: 256, height: 144, seed: 1), quality: 0.4))
    let other = try ThumbnailPrint.make(pattern(width: 512, height: 288, seed: 2))
    XCTAssertLessThan(try a.distance(to: aSmall), DuplicateThresholds.featurePrintDistance)
    XCTAssertGreaterThan(try a.distance(to: other), DuplicateThresholds.featurePrintDistance)
}
```

- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** — `"Add thumbnail feature print"`.

---

### Task 4: Frame matcher and file facts

**Files:**
- Create: `Sources/Core/FrameMatcher.swift`
- Test: `Tests/DuplicateIntegrationTests.swift`

**Interfaces:**
- Produces:
  - `public struct FrameMatchResult: Equatable { psnrs: [Double]; var isMatch: Bool /* all ≥ minFramePSNR and count == sampledFrames */ }`
  - `public enum FrameMatcher { static func match(_ a: URL, _ b: URL, samples: Int = DuplicateThresholds.sampledFrames) async throws -> FrameMatchResult }` — samples at fractions `(i + 0.5) / samples` of **each** file's own duration, `AVAssetImageGenerator` with `appliesPreferredTrackTransform = true` and zero tolerance, both frames drawn to 8-bit gray with the long side `compareLongSide` (same aspect after transform; if the upright aspect ratios differ by more than `aspectTolerance` → `isMatch == false` without decoding), luma PSNR per pair (identical → 100).
  - `public enum VideoFileFacts { static func read(_ url: URL) async throws -> (hasTimeZone: Bool, hasNonStandardMetadata: Bool, codec: String, bitrate: Double) }` — `hasTimeZone`: `com.apple.quicktime.creationdate` string ends with a numeric offset (`[+-]\d{2}:?\d{2}$`); `hasNonStandardMetadata` = `CompressionPipeline.hasNonStandardMetadata(url)`; codec = FourCC of the first video track's format description; bitrate = `estimatedDataRate`.

- [ ] **Step 1: Failing tests.** Helper `synth(_ url:, size: CGSize, codec: AVVideoCodecType, fps: Int = 30, seconds: Double = 2, transform: .identity, scene: Int = 1, startFrame: Int = 0, bakeRotation: Bool = false)` writes frames whose content is a function of `(scene, frame index + startFrame)` drawn in normalized coordinates (moving shapes, so different moments differ), so different sizes show the same picture. `bakeRotation` writes portrait pixels with no transform (what ffmpeg did to `IMG_5346` B).

```swift
func testRotatedReencodeMatches()          // A: 640×360 H.264 + 90° transform; B: 360×640 HEVC baked → isMatch
func testRescaledLowBitrateCopyMatches()   // A: 1280×720; B: 480×270 HEVC with AVVideoAverageBitRateKey 300_000 → isMatch
func testDifferentFrameRateMatches()       // A: 60 fps; B: 30 fps, same scene and length → isMatch
func testSameSceneDifferentMomentsDoNotMatch() // A scene 1 startFrame 0; B scene 1 startFrame 45 → !isMatch
func testDifferentAspectDoesNotMatch()     // 640×360 vs 480×360 → !isMatch, psnrs empty
func testFileFactsReadTimeZoneAndCodec()   // writer metadata creationdate "2024-05-01T10:00:00+0200" → hasTimeZone true, codec "hvc1"; without it → false
```

- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** — `"Add frame matcher and video file facts"`.

---

### Task 5: PhotoKit seam

**Files:**
- Create: `Sources/Core/DuplicateLibrary.swift`
- Modify: `Sources/Core/CompressionPipeline.swift` (`OriginalsCleaner.albumNames`: new key)

**Interfaces:**
- Produces:
  - `public struct CurrentAsset: Equatable { isEdited: Bool; isShared: Bool; modificationDate: Date? }`
  - `public struct DuplicateLibrary { var candidates: () -> [DuplicateCandidate]; var thumbnailPrint: (String) async -> ThumbnailPrint?; var download: (String, URL) async throws -> URL; var facts: (String, URL) async throws -> DuplicateFacts; var current: (String) -> CurrentAsset? /* nil = gone */; var freeBytes: (URL) -> Int64; var applyMetadata: (String, MergedMetadata) async throws -> Void; var delete: ([String], _ recheck: @escaping (String) -> Bool) async throws -> [String] /* ids sent */; var collectForReview: ([String]) async throws -> Void; static func photoKit(excluding: Set<String>) -> DuplicateLibrary }`
  - `OriginalsCleaner.duplicatesAlbumTitle = "RollZipper — Duplicati da eliminare"`, `albumNames` entry with English `"RollZipper — Duplicates to Delete"`.
- `photoKit` details: `candidates` fetches videos like `LibraryScanner.scan` (same options), drops `.typeCloudShared` and ids in `JobStore` `archivedCopyIds`/test copies (passed in as `excluding`), maps subtypes to `VideoKind`, edited = `hardSkipReason == .edited`. `thumbnailPrint` uses `PHImageManager.requestImage` 512 px, `.highQualityFormat`, `isNetworkAccessAllowed = false`, `isSynchronous = false`; nil if no image. `download` = `OriginalDownloader.download`. `facts` combines `VideoFileFacts.read` with `AssetSnapshot.of` (date, location, favorite, hidden, `albumIds` minus `OriginalsCleaner.technicalAlbumIds()`), `madeByRollZipper` from `JobStore.producedIdentifiers()`. `applyMetadata` sets favorite/hidden and adds to albums in one `performChanges`. `delete` fetches, calls `recheck` per id **inside** `performChanges`, deletes the passing ones in one request, returns them. `collectForReview` adds to the technical album via `OriginalsCleaner.technicalAlbum(title:)`.

No unit test (PhotoKit); it is exercised through Tasks 6–8 fakes and the manual run in Task 9.

- [ ] **Step 1: Implement**, `xcodegen generate`, build → succeeds; run all tests → PASS.
- [ ] **Step 2: Commit** — `"Add PhotoKit seam for duplicates"`.

---

### Task 6: Duplicate finder

**Files:**
- Create: `Sources/Core/DuplicateFinder.swift`
- Test: `Tests/DuplicateLogicTests.swift` (new `final class DuplicateFinderTests`)

**Interfaces:**
- Consumes: Tasks 1–5.
- Produces:
  - `public enum DuplicateProgress: Equatable { case thumbnails(done: Int, total: Int); case confirming(done: Int, total: Int); case finished(groups: Int, unconfirmed: Int) }`
  - `public struct DuplicateFinder { init(library: DuplicateLibrary, store: DuplicateStore, workDir: URL, matcher: @escaping (URL, URL) async throws -> FrameMatchResult = { try await FrameMatcher.match($0, $1) }); func run(progress: @escaping (DuplicateProgress) -> Void) async throws -> DuplicateRunReport }`
  - `public struct DuplicateRunReport: Equatable { groups: Int; unconfirmed: [String: String] /* id → reason, e.g. download failed, not enough disk space */ }`
- Flow: `buckets(library.candidates())` → per bucket, prints; link pairs with distance ≤ threshold **or** a missing print → components → for each component: cached `pairVerdict` where available; else check `freeBytes(workDir)` ≥ sum of members' sizes + 1 GB margin (else every uncached member → `unconfirmed` "not enough disk space"), download members to `workDir/<uuid>/`, match each uncached pair, save verdicts, read `facts`, delete the folder; rebuild components from `true` verdicts; build `DuplicateGroup`s with `KeeperChoice.propose`; `store.merge(found:)`. A failed download → that member's pairs get no verdict (not saved), member listed in `unconfirmed`.

- [ ] **Step 1: Failing tests** with a `FakeLibrary` builder (in-memory candidates, prints by id, a download that writes a tiny file or throws, a matcher closure from a table of same/different pairs):

```swift
func testFindsConfirmedPairAndProposesKeeper()          // IMG_5346-like A,B → 1 group, proposedKeeper "A"
func testRejectedPairIsNotGrouped()                     // prints close, matcher says different → 0 groups, verdict false cached
func testMissingThumbnailStillGetsConfirmed()           // print nil for B → matcher called for (A,B)
func testFarThumbnailsAreNeverDownloaded()              // distance > threshold → download never called
func testCachedVerdictSkipsDownload()                   // second run, same modification dates → download not called, same group
func testDownloadFailureLeavesPairUnconfirmedAndIsRetriedNextRun() // run 1: download B throws → 0 groups, unconfirmed["B"]; run 2 ok → 1 group
func testSkipsGroupWhenDiskSpaceIsShort()               // freeBytes small → no download, unconfirmed has both with disk note
func testTemporaryFilesAreRemovedAfterEachGroup()       // after run, workDir has no subfolders
func testThreeCopiesFormOneGroup()                      // A,B,C all same → 1 group of 3
```

- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** — `"Add duplicate finder"`.

---

### Task 7: Duplicate resolver

**Files:**
- Create: `Sources/Core/DuplicateResolver.swift`
- Modify: `Sources/Core/Diagnostics.swift` (`DiagnosticReport.make` gains `duplicates: [DuplicateGroup] = []`, adds one line `Duplicates: <n> groups resolved, <x> GB recovered`, no ids or names)
- Test: `Tests/DuplicateLogicTests.swift` (new `final class DuplicateResolverTests`)

**Interfaces:**
- Produces:
  - `public enum DuplicateResolver { static func plan(_ g: DuplicateGroup, current: (String) -> CurrentAsset?) -> GroupPlan; static func resolve(_ groupIds: [String], mode: DeleteMode, library: DuplicateLibrary, store: DuplicateStore) async throws -> ResolveOutcome }`
  - `public enum GroupPlan: Equatable { case delete(keeper: String, others: [String]); case skip(note: String) }` — `skip` when keeper is nil or gone, when any other is now edited or shared, or when no other still exists; others already gone are dropped from `others`.
  - `public struct ResolveOutcome: Equatable { deleted: [String]; collected: [String]; skipped: [String: String] /* group id → note */ }`
- `resolve`: plan each group; `applyMetadata(keeper, MergedMetadata.of(members))` per planned group; then **one** `library.delete(allOthers, recheck:)` where `recheck` = `plan` still `.delete` and the id is in its `others` (automatic) — or `collectForReview(allOthers)` (manual review); record `.resolved` for groups whose others were all sent (or collected), `.failed` + note for partial, `.proposed` + note for skipped. If `delete` throws (user cancelled), groups stay `.proposed` and the error is rethrown.

- [ ] **Step 1: Failing tests:**

```swift
func testPlanDeletesOthersAndDropsGoneOnes()            // B exists, C gone → .delete(keeper: "A", others: ["B"])
func testGroupWithEditedCopyIsNotDeleted()              // B now edited → .skip
func testGroupWithSharedCopyIsNotDeleted()              // B now shared → .skip
func testGroupWithMissingKeeperIsNotTouched()           // A gone → .skip
func testUnresolvableGroupIsSkipped()                   // keeper nil → .skip
func testResolveAppliesMetadataThenDeletesInOneRequest() // fake records calls: applyMetadata(A, merged) before a single delete([B, D]) for two groups; both .resolved
func testCancelledConfirmationLeavesGroupsProposed()    // delete throws → store groups still .proposed, applyMetadata was called
func testRecheckRejectionMarksGroupFailed()             // delete returns [] for B (recheck failed) → group .failed with note
func testManualReviewCollectsInsteadOfDeleting()        // mode .manualReview → collectForReview([B]), delete never called, .resolved
func testDiagnosticsReportCountsDuplicatesWithoutNames() // report contains "Duplicates: 1 groups resolved", not the filename
```

- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run all** → PASS.
- [ ] **Step 5: Commit** — `"Add duplicate resolver"`.

---

### Task 8: App: Duplicates section

**Files:**
- Create: `Sources/App/Views/DuplicatesSection.swift`
- Modify: `Sources/App/AppModel.swift`, `Sources/App/Views/Sidebar.swift`, `Sources/App/Views/RootView.swift`, `Sources/App/Localizable.xcstrings`

**Interfaces:**
- Consumes: `DuplicateStore`, `DuplicateFinder`, `DuplicateResolver`, `DuplicateLibrary.photoKit(excluding:)`, `SkipReason.duplicate`.
- Produces in `AppModel`: `SidebarSection.duplicates`; `@Published private(set) var duplicateGroups: [DuplicateGroup]`; `@Published private(set) var duplicateProgress: DuplicateProgress?`; `@Published private(set) var duplicateReport: DuplicateRunReport?`; `func findDuplicates() async`; `func setKeeper(_ id: String, group: String) async`; `func ignoreGroup(_ id: String) async`; `func resolveDuplicates(_ groupIds: [String]) async`.
- Behaviour:
  - `scan()` also calls `duplicateStore.reconcile(exists:)` and loads groups; the remembered skips become `Job.rememberedSkips(...).merging(await duplicateStore.skips()) { job, _ in job }` both in `scan()` and `applyRememberedSkips()` (so changing the keeper updates *To Compress* immediately).
  - `findDuplicates` and `resolveDuplicates` are disabled while a compression job runs (`isWorking`) and vice versa; work folder: a `duplicates` subfolder of the pipeline's work root, emptied at start.
  - Resolve uses `settings.deleteMode`; after it, `scan()` runs again.
- View: header with count of proposed groups and `recoverableBytes` total; **Find duplicates** button with progress (`thumbnails`/`confirming` counts) and, after a run, the unconfirmed count with reasons; one card per proposed group: thumbnails side by side (reuse `ThumbnailLoader`), per copy size, codec, resolution, date, "time zone" and "location" yes/no, albums count, favorite; the keeper marked with the `KeeperReason` text and selectable by click; groups with `proposedKeeper == nil` show "Several edited copies: resolve this group in Photos." and no controls; per group a checkbox (default on), **Ignore**; footer button **Delete Selected Copies** (manual review: **Collect Selected Copies**), the existing `SpaceWarning()` and the note "Titles, captions and keywords typed in Photos are not carried over to the copy you keep." Sidebar row "Duplicates" (`square.on.square`) under *Library* with the proposed-group count.
- Every new string in `Localizable.xcstrings` with Italian.

- [ ] **Step 1: Implement**, `xcodegen generate`, build → succeeds; all tests → PASS.
- [ ] **Step 2: Manual check:** launch the Debug build, grant Photos access if asked (ad-hoc builds may need it again: check within two minutes), open Duplicates, run **Find duplicates**; confirm progress moves, the `IMG_5346` group appears with A proposed, choosing B moves A into *Excluded → Duplicate* and back. Do **not** delete anything in this step.
- [ ] **Step 3: Commit** — `"Add Duplicates section"`.

---

### Task 9: Calibration on the owner's library

**Files:**
- Modify: `Sources/Core/DuplicateModel.swift` (`DuplicateThresholds` values if needed), `docs/superpowers/specs/2026-12-09-video-duplicates-design.md` (a "Calibration" section)

- [ ] **Step 1:** Add a debug-only argument `--duplicate-report` to `AppModel` that, after `findDuplicates`, writes to the scratch folder (`FileManager.default.temporaryDirectory/rollzipper-duplicates.tsv`) one row per compared pair: feature-print distance, frame PSNRs (min/mean), verdict, and the two file names (local file only, never in the diagnostic report).
- [ ] **Step 2:** Run it on the library. Expected: groups for `IMG_5346`, `IMG_1225`, `IMG_6737`, `IMG_7177` with min PSNR well above 28; same-name pairs with different durations absent. Look for false positives among confirmed pairs and near-misses (PSNR 20–28) by eye in Photos, with the owner.
- [ ] **Step 3:** Adjust thresholds only if the data shows a reason; write the observed ranges and the margins chosen in the spec's new "Calibration" section.
- [ ] **Step 4:** All tests → PASS. **Commit** — `"Calibrate duplicate thresholds"`.

---

### Task 10: First real resolution and docs

**Files:**
- Modify: `README.md` (what the app does: one paragraph on duplicates, the limits: whole recordings only, titles/captions not carried over), `CHANGELOG.md` (unreleased entry), `SPEC.md` (scope line pointing to the design doc)

- [ ] **Step 1:** With the owner, resolve the `IMG_5346` group from the app (automatic mode): one macOS confirmation; check in Photos that B is in *Recently Deleted*, A has B's albums/favorite, and the group shows as resolved; rescan → group gone, A still eligible/excluded as before.
- [ ] **Step 2:** Update the docs. All tests → PASS.
- [ ] **Step 3: Commit** — `"Document video duplicates"`.
