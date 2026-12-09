# Phase 0: results of the technical checks

**Date:** 6 December 2026
**Test app:** target `PhotoKitSpike` (code in `Sources/Spike`, shared logic in `Sources/Core`)
**Stack tried:** PhotoKit + AVAssetReader/AVAssetWriter (VideoToolbox HEVC). No ffmpeg, osxphotos or AppleScript.

## Outcome: every blocking risk overcome with public APIs ✅

| # | Risk | Outcome | Detail |
|---|---|---|---|
| R1 | Time zone | ✅ Solved | Local time and offset identical to the original (+02:00, +03:00, −04:00) in **both** variants: A (explicit `creationDate`) and B (read from the file). Copying the original's QuickTime metadata with `writer.metadata` is enough. The prototype's problem came from ffmpeg/exiftool. |
| R2 | Title/caption/keywords | ✅ Solved | Written into the file as `quickTimeMetadataTitle`/`Description`/`Keywords`; Photos reads them on import. |
| R3 | GPS | ✅ Solved | Correct both when set with `creationRequest.location` (A) and when read from the file (B). A is kept as a safety belt. |
| R4 | iCloud download | ✅ Improved | `PHAssetResourceManager` downloaded a 56 MB video that always failed through AppleScript. |
| — | File name, favourite, albums | ✅ | Identical in 6/6 imports. |
| — | Native encoder | ✅ | See below. |

## Native encoder: detail

| Video | Characteristics | Before → After | Time | Frames | Audio | SSIM (3 points) |
|---|---|---|---|---|---|---|
| Clip A | 1080p60 H.264, 15 min | 2,611 → 1,031 MB | 202 s (4.4× real time) | 53,144 = 53,144 | identical | 0.95–0.96 |
| Clip B | 1440p30 H.264, P3, full range | 133 → 46 MB | 7 s | 1,545 = 1,545 | identical | 0.95–0.97 |
| Clip D | 4K60 HEVC **HDR HLG 10 bit** | 500 → 240 MB | 65 s | 4,463 = 4,463 | identical | 0.82–0.93* |
| Clip C | 1080p30 HEVC | 120 → 75 MB | 22 s | 2,666 = 2,666 | identical | 0.94–0.95 |

**Preserved:**
- variable frame rate;
- rotation, as a matrix;
- 10-bit HDR HLG/BT.2020;
- full range;
- P3 colour space.

\* The low values come from the measuring method, not the quality. With `-ss`, ffmpeg seeks the original and the copy to different frames: the timestamps read start at 36.43 s in the original and at 37.06 s in the copy. A full-resolution visual comparison shows no difference in detail.
→ In the product, the SSIM check (FR-9) must be done **by frame index**, not by time.

## Consequences for the specification

- The §7.1 stack is confirmed.
- The "identical metadata" promise holds entirely with public APIs, with no disclosed losses on date, time zone, GPS and text.
- The asset's `fileSize` is read through undocumented KVC (`OriginalDownloader.fileSizeIfKnown`): it must be replaced before release, for example with the size of the downloaded file.
- Distribution on GitHub, not on the Mac App Store: the sandbox is not mandatory, and the spike, which runs without it, already represents the real environment.

## Cleanup

The spike created 6 test copies in the **"Spike PhotoKit A"** and **"Spike PhotoKit B"** albums, titled "Spike titolo". They must be deleted by hand.
