# Compress JPEG and PNG photos to HEIC

RollZipper helps people reduce the space their Apple Photos library uses. The owner selected the complete workflow in Apple Photos with a review step. The feature starts from the stable `main` branch so photo compression can ship independently of the paused video duplicate work.

## Approach

- **Convert and review in Apple Photos.** Scan, convert, import and verify smaller copies. The owner can inspect both assets in Photos before deciding to remove an original. This is the selected approach.
- **Convert a local test set first.** Useful for calibrating the encoder on real images, but it does not deliver the requested library workflow. Keep local fixtures as a verification method for the selected approach.

## In the app

Add a Photos compression section to the sidebar. It lists eligible JPEG and PNG assets with their source formats and sizes when known. The owner selects a batch and starts compression. Show progress, allow cancellation, and report original bytes, verified copy bytes, potential savings and per-item reasons for skipped or failed images. Completed batches show which originals are ready for review in a dedicated Photos album. Count potential savings separately from space actually reclaimed.

RollZipper imports a verified HEIC as a new asset and never deletes a photo original. Store the app-managed review album's local identifier. Recheck both assets and their recorded revisions inside the PhotoKit change block before adding originals. Refresh the album before opening it from RollZipper and remove entries that no longer pass the check. The owner still verifies each pair before removing an original in Photos. Keep photo and video registries and review albums separate.

## Eligibility and encoding

- Scan user-owned image assets using public PhotoKit APIs. Identify the original resource by its type identifier and verify the actual input format when downloaded. Accept single-image JPEG and PNG. Skip linked or adjusted assets such as Live Photos, edited photos, RAW pairs and animated PNG, plus shared or synced collections that cannot be handled safely.
- Retrieve original resources with the existing download and temporary-space protections. Encode on the Mac through Image I/O. Preserve pixel dimensions, orientation, color profile and any alpha channel. Lossy color encoding is intentional. Compare decoded images in a common color space at the original dimensions. Verify the alpha plane for transparent PNGs and compare visible image content. Calibrate the quality floor on representative photos, screenshots and transparent PNG fixtures.
- Offer a copy only when the verified output is at least 15% smaller, using RollZipper's existing minimum saving as the starting policy. Keep the original alone when the output is unverified, unsupported or too large.

## Photos import and recovery

- Preserve supported embedded EXIF, GPS, capture time and time zone, IPTC and XMP metadata. Compare their values after encoding. Skip the asset when a known value required for safe replacement cannot be preserved. In Photos, explicitly copy the capture date, location, favorite and hidden status, and membership of editable user albums. Re-read the imported `.photo` resource, confirm that it is HEIC, and verify the imported bytes or repeat the file checks on that resource. Verify the Photos fields and record the revisions of both assets before sending the source to review. A failed or indeterminate check keeps the original outside the review album.
- The filename retains its stem and uses `.heic`. Disclose that Photos-only titles, captions, keywords and People associations cannot all be transferred and verified through public PhotoKit APIs. The original remains available for manual review.
- Persist an import intent before calling PhotoKit and record the exact placeholder identifier for recovery. Distinguish an intended or unresolved import, an imported copy pending verification, and a verified copy. Save the copy identifier and the job state before clearing the journal. Recover or retry verification for the same copy. If the placeholder could not be saved or the import outcome is ambiguous, block automatic reimport of that source and report the condition. Cancellation stops new work and preserves the outcome of an import already in flight. Remove only app-owned temporary files.

## Acceptance checks

Use generated JPEG and PNG fixtures to verify decoded type, orientation, color, alpha, embedded metadata, a quality failure, and a result with insufficient savings. Use a fake PhotoKit boundary to test verification failure, concurrent or repeated starts, cancellation, journal write failures, restart after import, retry of an imported but unverified copy, and missing, changed or wrong-library assets at review. Check that refreshing the album removes stale references. Build the macOS app and run the existing video tests. Validate real PhotoKit import and review against a disposable test asset before any user library replacement.
