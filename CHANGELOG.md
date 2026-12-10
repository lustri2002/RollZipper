# Changelog

## Unreleased

## 0.2.0-beta.3

### Photo compression

- Convert selected JPEG and PNG originals in Apple Photos to HEIC. RollZipper verifies each imported copy and keeps the original for manual review in Photos.
- Compare the current size of selected photos with their estimated size after compression. Inspect verified copies in **Activity → Photo Results** and use **Review Originals in Photos** to prepare the review album.

### Library analysis and navigation

- RollZipper analyzes photos and videos automatically at launch, with a progress bar for each stage. The analysis reads library metadata without downloading originals.
- **Overview** shows the estimated space recoverable across photos and videos. Both media sections show the number analyzed, the number available to compress, and counts by exclusion reason.
- **Photos**, **Videos**, and **Activity** have consistent navigation. The media controls sit in their respective sections, while Activity brings together progress, results, tests, and original review and recovery.

### Video and localization fixes

- Videos with metadata in a non-standard format (rewritten by ffmpeg or similar tools, such as many videos downloaded from the web) no longer come back to the to-compress list on every run: they stay in Excluded with this reason, with any preset. Before, they were downloaded from iCloud and rejected again on every job.
- The sample ranges used to choose and check the quality start and end exactly on a frame. A range starting a fraction of a microsecond before a frame (videos with a 1/1,000,000 s timescale, e.g. from ffmpeg) or in the gap before the first frame (some .mp4 files) paired the frames wrongly, and the video failed with "frames not aligned".
- An iPhone timed metadata track with no samples and no metadata of its own (for example the video-orientation track when the orientation never changes) is left out of the copy: it carries nothing and AVAssetWriter can't write it. Before, the verification rejected these videos ("metadata tracks 3 vs 2"). Track ends and dates are now paired without empty tracks, so each copied track keeps its own end.
- The verification step shown during compression follows the app's language (it always read "Verifica"). In Italian, counts of one original now read in the singular.
- The repository is now in English: documentation, code comments, commit messages and tools. English is the app's source language, with Italian as a translation. The options of `tools/compare-metadata.py` are now `--registry`, `--values`, `--library` and `--all`.

## 0.2.0-beta.2

- **English interface.** The app follows your Mac's language: Italian or English (English for every other language). You can choose a language for RollZipper alone in System Settings → General → Language & Region → Applications.
- Video notes (skip reasons, check results) are stored in Italian in the job registry and shown in the app's language; the diagnostic report is always in English, for whoever reads the reports.
- The albums the app creates in Photos and the test folder in Movies are named in the app's language ("RollZipper — Replaced Originals", "RollZipper — Test"). Existing albums are renamed automatically when the language changes, found by identifier: an album you renamed yourself is left alone. On the next test run, the previous test folder is deleted if it has the other language's name (it contains only the app's files).
- Videos skipped for insufficient savings no longer come back to the to-compress list on every run: they stay in Excluded with this reason. Choosing a preset that compresses more than the one they were tried with (for example Savings after Balanced) puts them back in the to-compress list.

## 0.2.0-beta.1

First public beta (SPEC §12, phase 2).

- New macOS-style interface: sidebar with Overview, To Compress, Excluded, Test, In Progress, Completed and Originals to Review; the icon's colours and, on macOS 26, the Liquid Glass material (an equivalent translucent material on macOS 14 and 15).
- Video thumbnails as in Photos, read only from the local cache (no iCloud download). After the original is deleted, the copy's thumbnail is shown.
- In Progress: a grid of the batch's videos with each one's progress. Completed: jobs grouped by batch, with the videos that were not compressed and why.
- Original/copy comparison for test videos: side by side or with a wipe, zoom up to 4× with panning, frame by frame, colour and HDR as in the original.
- The copy's last frame keeps its duration. Before, the encoder made one up (the previous interval or the nominal frame rate) and verification rejected about one video in 200, mostly variable frame rate ones. If the duration still changes with B-frames, the video is encoded once more without frame reordering.
- Library analysis without downloads, savings estimate, automatic exclusions (edited videos, slow motion, time-lapse, Cinematic, Shared Albums).
- HEVC compression with VideoToolbox, quality chosen per video with a per-preset floor and PSNR thresholds calibrated on VMAF.
- Every copy is verified: tracks, displayed frames (including pre-roll in the edit list or a trimmed last frame), colour/HDR, file and track metadata (lens, focal length), iPhone timed metadata tracks (orientation, detected faces, Live Photo) with their links, quality; metadata read back from Photos.
- The copy uses the original's timescale and every track ends exactly where it ends in the original (even when the video is shorter than the movie or a track has a different timescale).
- Videos without colour tags (some saved from the web): the copy gets the tags players already assume, without converting pixels.
- Geometry as in the original: same encoded pixels, same pixel aspect ratio (non-square pixel videos were resampled and rejected by verification before) and same visible area (clean aperture). Verification checks all three. An aperture declared larger than the picture no longer makes the app quit.
- The software that created the file, when written in MP4 format (e.g. Instagram), is carried to the copy as a QuickTime software entry with the same text.
- The test run no longer imports anything into Photos (or iCloud): copies and originals stay in the "OSxPhotoCompressor — Prova" folder in Movies for comparison, and the folder is emptied on every new test run.
- Creation and modification dates of movie, tracks and media copied from the original (before they were the compression's: the order in Photos did not change, but other programs use them) and checked by verification.
- Track links copied for every track, including the spatial audio (APAC) fallback to AAC audio.
- `tools/compare-metadata.py`: independent comparison of all metadata with exiftool, for a pair of files or for every verified copy (tracks compared by type).
- Verified originals deleted with a single confirmation, re-checked at deletion time; manual review mode.
- Job registry with resume after interruption, pause, separate batches; copies imported into Photos shortly before a crash are found again and re-verified, without duplicates.
- iCloud downloads stalled for 3 minutes are stopped and retried; disk space reserved for each video (original and copy, plus a 2 GB margin), so the disk never fills up.
- Anonymous diagnostic report and link for reporting problems; update check on GitHub (can be turned off).

### Known limitations

- **macOS 14 and 15:** the interface has only been tried on macOS 27. If something does not look right, please report it.
- **iCloud Shared Photo Library:** macOS does not tell apps whether a video belongs to it; if you use one, choose manual review.
- **Titles, captions and keywords typed only in Photos** are not carried to the copy (PhotoKit exposes them since macOS 27: planned for a later version).
- **Deletion confirmation:** macOS applies the deletion after the confirmation without a new check by the app. If a copy disappears in the meantime, the app reports it and the original can be recovered from "Recently Deleted", unless iCloud storage is full (see below). A change to the original synced from iCloud in exactly that interval (date, place) is not detected.
- **iCloud storage full:** in this case Photos may delete items right away instead of keeping them for 30 days in "Recently Deleted". This also applies to originals you delete by hand after review: if your iCloud storage is full, free some up before deleting.
- **Videos rewritten by other ffmpeg-based programs** (about 0.7 % in a test library) **or with MP4 metadata other than the software** (e.g. a date in ISO format, about 0.1 %): a .mov copy could not keep them. The app recognises them before compressing and excludes them: the video stays as it is.
- **Videos with multiple or slowed-down edit lists** (rare, not produced by iPhone): frame verification uses a less precise decoded read.
- **"Replaced Originals" album:** the app re-checks it on every analysis and keeps only originals with a verified copy in it, but a copy deleted from another device while the album is being updated can slip through: before deleting the whole album, run one last analysis.
- **Multiple Photos libraries:** if you open another library with pending jobs, the app does not change the jobs it cannot find; do not resume a batch from a library other than the one it started in. The "Replaced Originals" album is only re-checked in the library where the app last created it.
