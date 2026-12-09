# Specification — macOS app to compress the videos in the Photos / iCloud library

> Name: **RollZipper** (since 8 December 2026; previous working name: OSxPhotoCompressor)
> Document version: 0.1 — 6 December 2026
> Origin: prototype tested on a real library (34,680 items, 144 GB on iCloud, 4,684 videos = 94.7 GB)

---

## 1. Problem

iCloud Photos libraries fill up with videos recorded in H.264 or HEVC at a high bitrate (iPhone 1080p60 ≈ 20–25 Mbps, 4K60 ≈ 50+ Mbps). iCloud storage costs money, and videos are usually 60–70% of the space used.

Existing apps (e.g. Zippy on iPhone) work only on iPhone and have heavy limits, such as **20 videos and 500 photos per session**. With thousands of videos they are unusable.

## 2. Goal

A **Mac** app that:

1. **analyzes** the whole Photos library and shows how much space can be recovered;
2. **compresses in bulk** with no limit on quantity, using the Mac's hardware encoder;
3. **keeps every metadata field that matters**: capture date and time with time zone, GPS location, albums, favourites, title, caption, keywords, original file name;
4. is **fully automatic**, deletion of the originals included. Originals are deleted only after the compressed copy has passed every check, and they go to "Recently Deleted" (recoverable for 30 days). The user intervenes at most with one click on the system confirmation (§6.6);
5. works **entirely locally**: no file or metadata leaves the Mac.

### Expected results (from the prototype)

| Metric | Measured value |
|---|---|
| Savings on compressible videos | ~60% (83 GB → ~32 GB estimated; 3.36 GB → 1.39 GB on the test videos) |
| "Already light" videos excluded automatically | ~40% of videos (1,940 of 4,684) |
| Quality (SSIM on aligned frames) | 0.95–0.98 |
| Compression speed (M-series, VideoToolbox) | ~4× real time on 1080p60; a 15-min video in 3 min 22 s |
| Bottleneck | downloading the originals from iCloud, not compression |

## 3. Target users

- **Primary:** people with a nearly full 200 GB / 2 TB iCloud+ plan and a library with thousands of iPhone videos.
- **Secondary:** people who want to move to a smaller iCloud plan (e.g. from 2 TB to 200 GB) and save every month.
- Non-technical: the app must be usable without knowing what a codec is.

## 4. Non-goals (v1)

- Compressing **photos** (JPEG → HEIC): smaller savings (~15–20 GB of 45 GB) and higher risk; postponed to v2 (§12).
- iPhone/iPad app.
- Libraries other than Apple Photos (Google Photos, folders on disk).
- Editing videos.

---

## 5. User flow

```
Launch → Permissions → Analysis → Plan → Test → Compression → Review → Cleanup
```

1. **Permissions.** A guided screen to grant access to the Photos library (PhotoKit, "Full Access"). It must explain why it is needed and that the data stays on the Mac.
2. **Analysis (read-only).** Summary with:
   - total space, photos and videos;
   - chart of space by year, resolution and frame rate;
   - list of the heaviest videos;
   - **estimate of the recoverable space** and of the time needed.
3. **Plan.** The user chooses:
   - quality preset: *Maximum* / *Balanced* (default) / *Savings*;
   - filters: period, album, minimum size, only non-favourite videos, etc.;
   - what to do with the originals:
     - **Automatic** (default): deleted automatically after verification (§6.6);
     - *Manual review*: collected in an album, you delete them yourself.
4. **Test (recommended, on by default).** The app compresses 3–5 representative videos (the longest, one 4K/HDR, one 30 fps, one with GPS) and puts them in a "Test" album. It shows a **side-by-side comparison** with a before/after slider and the sizes.
5. **Compression.** Background work in batches, with a progress bar, space saved in real time and estimated time. The user can pause and resume, and the work resumes even after a restart or a crash.
6. **Review.** List of the replaced videos with thumbnails, sizes before/after and any errors or skipped videos with the reason.
7. **Cleanup (automatic).** In Automatic mode verified originals are deleted with no further steps (details and the single system click in §6.6). At the end the app shows the summary and explains that on iCloud items in "Recently Deleted" no longer count towards the quota (see docs/codec-research.md §7), while local space is freed by emptying "Recently Deleted" (or by itself after 30 days). A button opens Photos.

---

## 6. Functional requirements

### 6.1 Analysis

- **FR-1:** list every asset in the library with type, original size, duration, resolution, fps, codec, HDR, GPS presence, albums, state (local or iCloud only) and any edits.
- **FR-2:** analysis must not require downloading originals and must finish in under 60 s on 50,000 items.
- **FR-3:** savings estimate based on the current bitrate versus the target bitrate (§7.2).

### 6.2 Selection: what NOT to compress (automatic exclusions)

| Case | Reason |
|---|---|
| Current bitrate ≤ 1.25 × target | negligible savings |
| Videos **edited** in Photos (trims, filters) | the edits or the unedited original would be lost |
| **Slow-motion**, **time-lapse**, **cinematic** | special playback metadata, to be handled in v2 |
| Video component of **Live Photos** | not a standalone video asset |
| Videos in the **iCloud Shared Library** or in shared albums | they also belong to others |
| Videos already produced by the app (marked, see FR-12) | avoids repeated compression |
| Original **not downloadable** from iCloud | to be logged and shown to the user, without blocking the batch |

### 6.3 Download

- **FR-4:** download the original through `PHAssetResourceManager` with `isNetworkAccessAllowed = true` and show progress.
- **FR-5:** timeout and retry with backoff; after N failures the video goes to "skipped" with the reason.
- **FR-6:** disk space management: work in batches so that temporary files never exceed a configurable threshold (default 20 GB or 10% of free disk), and delete temporary files at the end of each batch.

### 6.4 Compression

- **FR-7:** **hardware HEVC** encoder (VideoToolbox) through `AVAssetReader`/`AVAssetWriter`, at **constant quality** with a value searched per video (§7.2). Apple frameworks only: no ffmpeg, x265 or other dependencies (decided on 6 December 2026, see [docs/codec-research.md](docs/codec-research.md)).
- **FR-8:** preserve:
  - **variable frame rate**: the original frame timestamps, never forced to a constant frame rate (otherwise audio drifts in long videos);
  - **orientation**: the rotation matrix, or rotated frames with an identity matrix, never applying the rotation twice;
  - **HDR**: 10 bit, HLG/BT.2020, colour and transfer function;
  - **colour range** (full/limited);
  - **audio**: copied without re-encoding, every track.
- **FR-9:** automatic quality check for every video:
  - video and audio duration equal to the original within 50 ms;
  - same number of frames;
  - quality measured **by aligning frames by index**, never by timestamp: comparing by time pairs mismatched frames and gives false negatives (a lesson from the benchmark). The metric is per-frame PSNR/MSE, computed by the encoder itself (`kVTCompressionPropertyKey_CalculateMeanSquaredError`) or with Accelerate/Metal, with thresholds calibrated offline against VMAF (§7.2);
  - if the check fails, retry at a higher quality; after the second failure the video is left as it is.
- **FR-10:** if the compressed file is not at least 15% smaller, discard it and keep the original.

### 6.5 Metadata (critical requirement)

- **FR-11:** the new asset must have, verified after creation:

| Metadata | How | Check |
|---|---|---|
| Capture date/time (absolute instant) | `PHAssetCreationRequest.creationDate` + `com.apple.quicktime.creationdate` in the file | equal within 1 s |
| **Time zone** (local time shown) | QuickTime metadata with offset (see §11, risk R1) | same offset as the original |
| GPS location | `creationRequest.location` + `com.apple.quicktime.location.ISO6709` | equal within 1e-4° |
| Original file name | `PHAssetResourceCreationOptions.originalFilename` | equal |
| Favourite, hidden | `isFavorite`, `isHidden` | equal |
| Albums (also in folders) | `PHAssetCollectionChangeRequest.addAssets` | same set of albums |
| Title, caption, keywords | available APIs or metadata in the file (see R2) | equal |
| Make/model (Make/Model/Software) | QuickTime metadata in the file | present |

- **FR-12:** mark the compressed file (e.g. a QuickTime tag `com.<app>.processed = <original uuid>`) to recognise it and never compress it again.
- **Accepted losses, to be disclosed to the user:**
  - faces/people recognised in videos, which Photos recomputes by itself;
  - the date the item was added to the library;
  - Dolby Vision metadata, so the video stays HDR HLG;
  - comments and likes in shared albums (excluded anyway).

### 6.6 Replacement and cleanup

- **FR-13:** **persistent registry** (SQLite) with: original uuid, new uuid, state, sizes before/after, check results, errors. It is the source of truth for resuming work and for cleanup.
- **FR-14:** in *Manual review* mode the replaced originals are added to the "<App> — Replaced Originals" album.
- **FR-15 — Automatic deletion (default):**
  - **What gets deleted:** an original can be deleted **only** if its compressed copy has passed every FR-9 (quality) and FR-11 (metadata read back from Photos) check and is recorded in the log as `verified`. With a failed check, nothing is deleted.
  - **How:** with `PHAssetChangeRequest.deleteAssets`, in **a single request for all verified originals**. Originals go to "Recently Deleted" and stay recoverable for 30 days.
  - **macOS constraint:** every `deleteAssets` shows a system confirmation that no app can skip (nor should it: it is a guarantee for the user). To make it automatic in practice:
    1. **one click per job:** verified originals accumulate and the confirmation appears **only once**, at the end of the job, with the total ("Delete 2,742 videos? They will be moved to Recently Deleted");
    2. **overnight work:** if the user is away from the Mac, the request waits without blocking anything; on their return they find a single dialog, with a notification to tell them;
    3. **safety batches:** optionally, one confirmation every N GB (e.g. 20 GB), so space is freed progressively;
    4. **R10 spike:** check whether the confirmation can be asked at the start, collecting consent before the work (it does not appear possible with public APIs).
  - **Emptying "Recently Deleted":** is **not** part of the automation. No public API allows it, and it is the user's last safety net. The app explains it and offers a button to open the view.
- **FR-16:** "Undo": for originals still present (or in Recently Deleted), delete the compressed copy and put the original back in its albums.

### 6.7 Concurrency and robustness

- **FR-17:** observe library changes (`PHPhotoLibraryChangeObserver`). If an original changes or disappears during the work (e.g. another compression app is running), skip it and report it.
- **FR-18:** prevent system sleep during the work (`ProcessInfo.beginActivity`) and pause automatically if the Mac is on battery below 20% (configurable).
- **FR-19:** the work must survive the app being closed, resuming from the registry on the next launch.

---

## 7. Technical details

### 7.1 Stack

| Component | Choice | Reason |
|---|---|---|
| Language/UI | Swift + SwiftUI, macOS 14+ | native, Apple Silicon |
| Library access | **PhotoKit** | public, stable API; allows creating assets, managing albums and deleting with confirmation |
| Encoder | **AVFoundation + VideoToolbox** (HW HEVC) | fast, zero external dependencies: the app is a single `.app` with no binaries to ship (ffmpeg/x265 would add weight and GPL licence constraints) |
| Quality metrics | SSIM implemented with Accelerate/Metal on sample frames | no external dependencies |
| Persistence | SQLite (GRDB) or SwiftData | job registry and resume |

> The prototype uses osxphotos + ffmpeg + exiftool + AppleScript. It is fine for validation, but **not suitable for the product**:
> - AppleScript cannot delete items;
> - downloading through AppleScript is slow and fails silently on large files;
> - ffmpeg with x265 has licensing problems;
> - osxphotos reads Photos' internal database, which is not a public API.

### 7.2 Quality control (VideoToolbox, constant quality)

Decision: **VideoToolbox only**. x265 would save another 13–30 % and AV1 another 30–50 %, but they need external dependencies (x265 is GPL) and AV1 does not play on every Apple device. Data in [docs/codec-research.md](docs/codec-research.md).

- **Mode:** constant quality (`kVTCompressionPropertyKey_Quality`, 0–1), never a fixed bitrate. Fixed bitrate turned out the worst: 40 % of the space for VMAF 91 on 1080p60, minimum 61 in difficult scenes.
- **Per-video search:** the `Quality` scale varies a lot between sources. The same value 0.55 gives VMAF 89.5 on 1080p60 H.264 and 97.3 on 1440p30; on 4K HDR 0.55 produces a file larger than the original. So:
  1. encode a sample (e.g. 3 stretches of 5 s) with a starting value per source class;
  2. measure the quality (FR-9) and adjust the value with a binary search, at most 4 passes (VideoToolbox runs at 4–6× real time, so the cost is low);
  3. encode the whole video with the value found.
- **Target:** "visually transparent" quality, equivalent to VMAF ≈ 93 (*Balanced* preset). *Maximum* corresponds to ≈ 96, *Savings* to ≈ 90.
- **Quality floor per preset (calibration of 6 December 2026):** PSNR alone does not track VMAF on every source (on a 1080p60, 38 dB means VMAF ~84), so the search starts from a floor (*Balanced*: SDR 0.58, HDR 0.40) and goes up only if PSNR is below threshold (SDR 38 dB, HDR 36.5 dB). Full table in [docs/codec-research.md](docs/codec-research.md#videotoolbox-psnr--vmaf-calibration-6122026).
- **Starting values per class** (from the benchmark, to be refined):

| Class | Starting `Quality` value |
|---|---|
| SDR 1080p/1440p, 30 or 60 fps | 0.58 |
| SDR ≤ 720p | 0.60 |
| HDR 10 bit (HLG / Dolby Vision) | 0.40 |

- **Output:**
  - Main10 profile + HLG + `HDRMetadataInsertionMode = Auto` for HDR sources, Main for SDR;
  - to try: `kVTCompressionPreset_ConsistentQuality` (macOS 27), which could replace the manual search.
- **Worthwhile threshold (FR-10):** if after the search the file is more than 85 % of the original, the original is kept.

### 7.3 Per-video pipeline

```
selection → download original → probe (fps, rotation, HDR, range)
  → HEVC encode (original timestamps) → copy QuickTime metadata
  → quality check (duration, frames, SSIM)
  → create new asset (date, GPS, name, favourite)
  → add to albums → verify metadata read from Photos
  → record in the log → add original to the "Replaced Originals" album
  → delete temporary files
```

- **Parallelism:** downloads and encodes on separate queues (e.g. 3 downloads, 2 encodes in parallel).

---

## 8. Non-functional requirements

- **Privacy.**
  - No telemetry on content; only optional anonymous analytics (opt-in), such as counts and GB saved.
  - No uploads, apart from the normal iCloud Photos sync.
  - A clear privacy policy.
- **Data safety.** Automatic does not mean without a safety net:
  - only what has been verified is deleted;
  - everything can be undone for 30 days ("Recently Deleted" + FR-16);
  - there is a complete log of every replacement.
- **Performance.**
  - Analysis in under 60 s on 50,000 items.
  - Compression ≥ 3× real time on 1080p60 with M1.
  - UI always responsive.
- **Accessibility.** VoiceOver, Dynamic Type, contrast.
- **Localization.** English and Italian at launch.

---

## 9. Distribution: open source on GitHub

The app does **not** go on the Mac App Store: it is an **open-source project published on GitHub**.

### Repository

- **Code:** public, **MIT** licence (to be confirmed, §13).
- **README:**
  - what it does and how much it saves, with the phase 0 numbers;
  - demo GIF;
  - metadata guarantees;
  - FAQ ("why full access to Photos is needed", "what happens if it is interrupted", "how to undo").
- **Issue template:** to report a skipped video or lost metadata, asking only for technical data (codec, resolution, fps, HDR), never the videos.
- **CONTRIBUTING** and **CHANGELOG**.

### Release

- **GitHub Releases:** a `.dmg` (or `.zip`) for every version, with release notes.
- **Automatic build:** GitHub Actions on macOS runners. It builds, runs the tests and attaches the artifact to the release when a `vX.Y.Z` tag is created.
- **Signing and notarization:**
  - **with a Developer ID** (Apple Developer Program, €99/year), *recommended*:
    - the app opens with a double click;
    - the Photos access permission stays valid across updates. macOS ties the permission to the signing identity; with ad-hoc signing every new version is "a different app" and the permission has to be granted again;
  - **without an account**, ad-hoc signing:
    - free, but Gatekeeper blocks the first launch (right-click → Open, or `xattr -dr com.apple.quarantine`);
    - the Photos permission has to be granted again on every update;
    - this must be explained clearly in the README.
- **Homebrew:** cask `brew install --cask rollzipper`, first in a personal tap and then, with enough users, in `homebrew/cask`.
- **Updates:** check for the latest release through the GitHub API at launch, with a "new version available" notice. Later we can move to Sparkle with an appcast generated by CI.

### Sustainability

- **Free**, with no limits and no Pro version.
- Possibly **GitHub Sponsors** or donations, mentioned in the README and on the final screen ("You recovered 51 GB").

### Promotion

- A GitHub Pages site with a savings estimate and a comparison with the alternatives.
- Posts on Reddit (r/macapps, r/iCloud), Hacker News (Show HN), Product Hunt.

---

## 10. Success metrics

| Metric | Target |
|---|---|
| Videos compressed without metadata errors | ≥ 99.9% (verified automatically) |
| Videos skipped because of errors | < 2% |
| "I lost data" issues | 0 |
| Release downloads / Homebrew installs | to be monitored (GitHub API) |
| GitHub stars | 500 in the first year (indicative) |

---

## 11. Risks and points to validate (technical spikes before development)

> **Update 6 December 2026 — phase 0 complete:** R1, R2, R3 solved and R4 improved with public APIs. Details in [docs/phase0-results.md](docs/phase0-results.md).

| # | Risk | Evidence from the prototype | Mitigation / spike |
|---|---|---|---|
| R1 | **Time zone**: Photos gave the imported video the Mac's time zone instead of the original one, even with an offset `CreationDate` in the file | observed; fixed with `osxphotos timewarp`, which writes to the internal DB | Spike: find which QuickTime metadata make PhotoKit read the right time zone (`com.apple.quicktime.creationdate` with offset, `location.ISO6709`, metadata order). If there is no solution with public APIs, the date stays correct as an instant (the order does not change) but the time shown may differ: this must be disclosed. |
| R2 | Title/caption/keywords have no public setters in PhotoKit on macOS | to be checked | Spike: write them into the file (XMP/QuickTime) before import and check that Photos reads them. |
| R3 | GPS not read by Photos right after import | observed (reapplied by script) | Always set `creationRequest.location` explicitly. |
| R4 | iCloud download slow or failing without an error | 2 of 5 videos not downloaded on the first try; 1 never | PhotoKit + retry + log of skipped videos; with many failures suggest turning on "Download Originals" in Photos. |
| R5 | Variable frame rate → audio out of sync | observed with default ffmpeg | Requirement FR-8; automatic test on long videos. |
| R6 | Other compression apps running at the same time | 2 videos added by another app observed during the test | FR-17. |
| R7 | Trust: an app downloaded from GitHub that asks for full access to Photos and deletes videos | — | Open, auditable code, reproducible CI builds, Developer ID signing and notarization, no network connection except the update check (disclosed), test mode. |
| R10 | "Fully automatic" deletion is impossible without any click: PhotoKit always shows the system confirmation; AppleScript cannot delete; writing to the Photos DB is out of the question | AppleScript does not delete (verified in the prototype) | A single aggregated confirmation at the end of the job (FR-15). Communicate it honestly as "one click at the end". |
| R8 | **Local** space does not drop right away (on iCloud the quota does drop: items in "Recently Deleted" do not count) | Apple documentation, docs/codec-research.md §7 | Explain it in the cleanup UI, with a button that opens Photos. |
| R11 | **iCloud Shared Photo Library**: PhotoKit does not expose through a public API whether an asset belongs to the Shared Library (`.typeCloudShared` only covers Shared Albums). Deleting a Shared Library video removes it for every participant | phase 1 Codex review | To be solved before release: spike on an account with a Shared Library to find a reliable signal; meanwhile an explicit warning in the UI and advice to filter "Personal Library" in Photos. |
| R12 | Title, caption and keywords entered **only in Photos** (not in the file) cannot be read or written with public APIs: the copy may lose them without the app noticing | phase 1 Codex review (related to R2) | Spike: check whether Photos exposes them in the exported file's metadata (`PHAssetResource`) or via AppleScript for reading; otherwise disclose it in the UI and documentation. |
| R9 | Very large library (100k+) or nearly full disk | — | Batches and a temporary-file threshold (FR-6); check free space before starting. |

---

## 12. Roadmap

| Phase | Content |
|---|---|
| **0 — Spike** (1–2 weeks) | R1, R2, R3 with PhotoKit; AVAssetWriter encoder with VFR, HDR and rotation |
| **1 — MVP** | analysis, test, compression, registry, automatic deletion of verified originals (single confirmation), manual review mode |
| **2 — Beta** (GitHub pre-release) | 20–50 users with real libraries; reports through issues; measure errors and skips |
| **3 — 1.0 launch** | signed and notarized GitHub release, Homebrew cask, README and GitHub Pages site, announcement |
| **v1.x** | slow-motion/time-lapse, edited videos (keeping the edit), overnight scheduling |
| **v2** | JPEG → HEIC photos, duplicate and similar photo detection, iPhone app as a "remote control" |

---

## 13. Open questions

1. ~~Final name~~: **RollZipper** (8 December 2026). The trademark still has to be checked.
2. Licence: MIT (maximum freedom) or GPL-3.0 (derived versions stay open)? With only Apple frameworks neither is imposed.
3. Join the Apple Developer Program (€99/year) for signing and notarization, or start with ad-hoc signing?
4. Personal repository or a dedicated GitHub organization?
5. Minimum requirement: macOS 14 or 15?

---

## Appendix A — Prototype

The prototype scripts are in the `prototype/` folder:

- `analyze.py`, `est.py`: library analysis and savings estimate (on the osxphotos JSON export);
- `compress.py`: VideoToolbox HEVC compression preserving VFR, HDR and metadata;
- `import_one.py`: import into Photos, reapplying metadata and checking date/GPS/time zone.

They are a **proof of concept** and must not be used as the basis for production code (see §7.1).
