# Video duplicates — design

Date: 9 December 2026. Status: draft for approval.

## Intent

Free iCloud space by finding videos in the Photos library that are **the same recording stored more than once**, even when the files differ (codec, resolution, rotation, bitrate, metadata), and removing the extra copies after the user confirms.

Why now: running the video compressor on the owner's library (~3000 videos, registry with 2871 entries) left known duplicates in view. `IMG_5346.MOV` exists twice:

| | Codec | Size | Mbps | Registry state |
|---|---|---|---|---|
| A | H.264 → compressed by RollZipper | 1920×1080 | 23.6 (source) | `originalDeleted`, copy 500 MB |
| B | HEVC | 1080×1920 (rotated) | 9.3 | `skipped`, "non-standard metadata", 1 GB |

Same duration (886.617 s vs 886.619 s). `IMG_1225`, `IMG_6737` and `IMG_7177` show the same pattern: an original plus an HEVC re-encode with rotated dimensions and non-standard metadata, most likely leftovers of the ffmpeg prototype (`prototype/compress.py`) re-imported into Photos. The owner expects other kinds of duplicates too (imported twice, saved from messaging apps, re-imported from iCloud downloads), so detection must be content-based across the whole library. The file name alone is useless: 64 other repeated names in the registry are different videos.

## Goals

- Find groups of videos that show the same whole recording, regardless of encoding, scale, rotation and metadata.
- Show each group side by side with a proposed copy to keep; the user confirms or changes it.
- On confirmation, carry favorite, hidden flag and album membership over to the kept copy, then delete the other copies with a single Photos confirmation (they go to *Recently Deleted*).
- Keep copies that are going to be deleted out of compression until their group is resolved.
- Record every decision in the registry.

## Non-goals (v1)

- Photo duplicates: they come with the photo compressor, which will read every photo anyway.
- Clips trimmed out of a longer video (partial overlap): far more expensive to detect, higher false-positive risk.
- Merging titles, captions, keywords or people: PhotoKit has no public setters (or getters) for them on macOS (SPEC R2), so the app cannot tell which copy has them; the UI states the limitation in general terms (see UI).

## Anti-goals

- Deleting a video that is not a duplicate. Every deletion needs both the frame confirmation and the user's confirmation; any doubt → the group is not offered for deletion.
- Deleting anything without the user's explicit confirmation of the group (no automatic mode).
- Touching videos in shared albums (deleting them removes them for every participant). Shared Library videos cannot be told apart with public APIs (SPEC R11): duplicates inherit the same warning and *manual review* advice as compression, and whatever signal the R11 spike finds applies here too.
- Downloading the whole library.

## Constraints

- Public APIs only (PhotoKit, AVFoundation, Vision); same rules as the rest of the app (SPEC §8).
- Deletion goes through `PHAssetChangeRequest.deleteAssets`, which always shows the system confirmation: one confirmation for all the groups confirmed in a run (as FR-15 does for compression).
- `FrameComparator` compares only same-size, unrotated frames by index: it cannot compare A and B above. A new comparison is needed.
- Repository language: English (docs, comments, commits, source strings); UI localized as the rest of the app.

## Approaches considered

1. **Metadata + local thumbnail only.** Group by duration and orientation-free aspect ratio, compare the poster thumbnail Photos keeps locally (Vision feature print). No downloads, minutes for 3000 videos. A single frame leaves false positives (two clips shot from the same spot with the same length) for the user to catch.
2. **As 1, plus frame confirmation.** Only for suspect groups, download the videos not already on the Mac and compare 8–10 frames spread across the whole duration, after undoing rotation and scaling to a common size. False positives become practically impossible; costs downloading the suspects (tens of videos, not thousands).
3. **Full fingerprint of every video** (frames + audio). The only way to catch trims, which are out of scope, and needs the whole library downloaded.

**Chosen: 2** (owner's decision). The thumbnail makes the free first cut; the frame check spares the user from reviewing pairs that are not duplicates. Since a file gets deleted, a few extra downloads are the right price.

## Decisions taken with the owner

- Scope: videos only, whole-recording duplicates, any cause.
- Flow: **propose and confirm** — the app proposes, the user confirms per group, then one Photos confirmation.
- Copy to keep, by default: **complete metadata first** (date with time zone, location, standard metadata), **then highest quality, then the lighter file**. For `IMG_5346` this keeps **A** (owner confirmed).
- Detection: approach 2.

## Design

### Detection pipeline

1. **Candidates.** All videos from the library scan (`LibraryScanner`), except: assets in shared albums (`.typeCloudShared`), and the app's own technical albums' test copies (`archivedCopyIds`, test copies). Copies made by RollZipper **are** included (A above is one).
2. **Coarse grouping (free).** Bucket by duration with a starting tolerance of ±0.1 s, to be calibrated (measured difference for the known pairs: 0.0024 s; messaging-app re-encodes may differ more) and by aspect ratio with the long and short side swapped as needed (1920×1080 ≡ 1080×1920). Singletons drop out.
3. **Thumbnail check (local).** For each bucket, request the poster image through `PHImageManager` without network access, normalize orientation, compute a Vision feature print, and link videos whose distance is under a threshold. Connected components form suspect groups. A video without a local thumbnail stays in the bucket and goes to step 4 (does not drop out silently).
4. **Frame confirmation (downloads).** For each suspect group, download originals not on the Mac (`OriginalDownloader`, temporary folder, deleted afterwards) and compare N = 8–10 frames at the same fractions of the duration: decode with the track's preferred transform applied, scale both to a common small size (e.g. 256 px on the long side), compare luma with a similarity measure that tolerates re-encoding (SSIM or PSNR on the downscaled frames). A pair is confirmed only if **every** sampled frame passes. Groups are rebuilt from confirmed pairs only.
5. **Facts for the proposal.** For each video in a confirmed group: creation date and whether the file carries a time zone (read from the downloaded file, as `ContainerDates` does: PhotoKit does not expose it), location, file size, codec, resolution, bitrate, favorite, hidden, albums, edited flag, whether RollZipper produced it (registry `newId`), and whether the file has non-standard metadata (`CompressionPipeline.hasNonStandardMetadata`, available because the file was downloaded in step 4).

Results are cached in a new `duplicates.json` next to `jobs.json` (group members, per-video facts, outcome), so a later run re-checks only new or changed videos. The cache is invalidated per asset when PhotoKit reports a change (FR-17 observer).

### Choosing the copy to keep

An edited copy always wins (see special cases). Otherwise, score in strict order (each step only breaks ties of the previous one):

1. Complete metadata: has creation date with time zone, has location, **no** non-standard metadata.
2. Highest quality: highest resolution (short side), then highest bitrate.
3. Lighter file.

### Special cases

- **Edited videos** (adjustment resources): an edit may be the user's work. An edited copy is never proposed for deletion; if a group contains one, it is the proposed keeper. If a group contains two or more edited copies, the group is shown but cannot be resolved by the app (the user handles it in Photos).
- **Slow motion, time-lapse, Cinematic**: a group may only contain videos of the same subtype; mixed subtypes are never grouped.
- **Live Photo video components** are not standalone video assets and are not scanned (as today).
- **Hidden**: the kept copy becomes hidden only if every copy in the group was hidden; favorite if any copy was favorite. Albums: union of the user albums of the group.

### Interaction with compression

- New `SkipReason.duplicate` ("Duplicate"): a video that the current proposal would delete is excluded from *To Compress* while its group is unresolved. The proposed keeper stays eligible, so compression of the keeper can happen before or after the group is resolved.
- If the user changes the keeper, the exclusion follows the change.
- If a duplicate-to-delete is already a compressed copy, nothing special: it is deleted like any other.

### Deletion flow

1. User confirms one or more groups.
2. For each confirmed group, in one `performChanges`: set favorite/hidden on the keeper, add the keeper to the union of albums.
3. Re-check each video to delete right before deleting (still exists, not edited since the check, not shared) — as the pipeline does today with `hardSkipReason`.
4. One `deleteAssets` request for all the copies of all confirmed groups → one system confirmation.
5. Read back the keeper (favorite, hidden, albums) and record the outcome in `duplicates.json`. If the user cancels the system confirmation, metadata carried over to the keeper stays (harmless) and the groups stay unresolved.

The *manual review* mode of the app applies here too: instead of deleting, the extra copies go to a "Duplicates to delete" album and the user deletes them in Photos.

### UI

- New sidebar entry **Duplicates** under *Library*, with the count of unresolved groups and the space they hold.
- A **Find duplicates** action runs steps 1–5 with progress (thumbnails, then downloads with count and size).
- Each group: the copies side by side (thumbnail with play-on-click, size, codec, resolution, date and time zone, location yes/no, albums, favorite), the proposed keeper marked, a control to pick another, a short reason for the proposal ("complete metadata", "higher quality"…), and the space recovered.
- A note in the flow: titles, captions and keywords typed in Photos are not carried over (same limitation as compression).
- **Delete selected copies** acts on confirmed groups; **Ignore** marks a group as "not duplicates / keep all" and remembers it.

### Registry

`duplicates.json` stores, per group: member identifiers, facts, proposed and chosen keeper, state (`proposed`, `ignored`, `resolved`, `failed`) and timestamps. Ignored groups are not proposed again unless a new member joins. Diagnostics (anonymous report) gain the count of groups and recovered bytes, never identifiers or file names.

## Left to the builder

- Exact thresholds (feature-print distance, frame similarity, number of frames), calibrated on the known pairs (`IMG_5346`, `IMG_1225`, `IMG_6737`, `IMG_7177`) plus negative cases (same-length clips shot in sequence), with margin documented.
- Concurrency and limits for downloads, temporary folder layout, retry policy (reuse `OriginalDownloader` and the pipeline's retry).
- How `duplicates.json` is versioned and written (follow `JobStore`: atomic writes, set aside if unreadable).
- Test structure: unit tests for grouping, scoring and special cases with fixtures; an integration test on generated clips (rotated, re-encoded, rescaled) for the frame confirmation.
