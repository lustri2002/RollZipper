# Photo HEIC Implementation Plan

> For agentic workers, execute the tasks in order using executing-plans. Verify the tests at each boundary.

**Goal** Convert selected JPEG and PNG originals in Photos to smaller HEIC assets and collect verified originals for manual review.

**Architecture** An Image I/O encoder produces a verified file and its digest. An independent photo registry records imports before calling PhotoKit and verifies the exact imported resource. A Photos section exposes selection, progress, results and review.

**Tech stack** Swift 5, macOS 14+, Image I/O, CryptoKit, PhotoKit, SwiftUI and XCTest.

**Spec** `docs/superpowers/specs/2026-12-10-photo-heic-design.md`

## Global constraints

Use public Apple APIs for the photo feature. Offer verified outputs at least 15% smaller. Use separate photo jobs and an album owned by RollZipper. Original deletion is manual in Photos.

## Review focus

- A transparent PNG must keep the original alpha plane and retain its orientation.
- An output without the minimum byte savings stays out of Photos.
- An interruption before the copy identifier is recorded must block another import of the same original.
- Bytes changed during import must block verification and remain recoverable for re-verification of the same copy.
- A re-edited or missing copy must remove the corresponding original from the review album on refresh.

## Task 1 — Encode and verify files

- [x] Add XCTest fixtures for an oriented JPEG with capture metadata, a transparent PNG, a visually different copy and an output with inadequate savings.
- [x] Add `PhotoHEIC.encode(_:to:)` and `PhotoHEIC.inspect(_:against:)` in `Sources/Core/PhotoHEIC.swift` to validate the input, encode using Image I/O and compare the decoded color, alpha and metadata. Return original bytes, copy bytes, PSNR and the HEIC digest.
- [x] Run the file tests with XCTest and verify that HEIC contents can be decoded on macOS.

## Task 2 — Verify imports and prepare original review

- [x] Add fake Photos tests for durable intent, interrupted imports, mismatched contents, retries, cancellation and refreshed album membership.
- [x] Add `PhotoCompressionStore` and `PhotoCompression` in `Sources/Core/PhotoCompression.swift` to process photo batches, recover imports by identifier and review only unchanged verified pairs. Provide `run(_:progress:)` and `prepareReview()`.
- [x] Add `PhotoLibraryAccess.live` in `Sources/Core/PhotoLibraryAccess.swift`. Reuse the resource downloader and asset writer. Scan only original JPEG/PNG photo resources. Verify the imported resource digest and Photos properties. Reconcile only the dedicated review album.
- [x] Run the fake Photos tests with XCTest.

## Task 3 — Connect the Photos workflow

- [x] Add `PhotoCompressionSection` for selection, batch progress, cancellation, outcome and review action. Route it from `Sidebar` and `SectionDetail`. Coordinate active photo and video mutations in `AppModel`.
- [x] Add English and Italian text and generate the Xcode project with XcodeGen 2.49.0.
- [x] Build RollZipper and PhotoKitSpike and run XCTest. Inspect the final diff and keep the branch local.

The Release app and PhotoKitSpike built. The full XCTest suite executed 132 tests with zero failures, including the existing video integration fixtures. The live Photos fixture remained pending because the Mac was locked and the probe build required Photo Library authorization.
