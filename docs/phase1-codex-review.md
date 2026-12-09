# Phase 1: Codex review and fixes (6 December 2026)

Static review of every phase 1 change (diff from `d7d3aa8`), run with Codex CLI, model `gpt-6.2-sol`, read-only. Every point was checked against the code before fixing it.

## Fixed

| # | Problem | Fix |
|---|---|---|
| C1 | Cleanup acted on **every** verified job, including earlier jobs' | Every job has a batch (`Job.batch`); deletion, collection, progress and resume act only on the current batch |
| C2 | Deletion based on a stale verification (copy deleted by the user, original changed after the analysis) | `OriginalsCleaner` re-checks right before: copy still present and original still replaceable; the others go back to "failed" with the reason. Exclusions (edited, slow motion, shared…) are also re-checked at the start of every video. Only the assets actually sent to PhotoKit are marked as deleted |
| C3 | Lenient metadata verification | Date present in the original and missing in the copy = error; albums compared by identifier (not by title); comparison of **all** container metadata (date with time zone, ISO 6709 GPS, make/model, software…) |
| C5 | Final check: PSNR mean only, 100 dB with zero frames, shortened audio not detected | Mean **and** 5th percentile; zero frames = error; duration and start of **every** track; colour depth, range and primaries |
| I1 | Pause led to "completed" and could ask for deletion | `run()` tells pause from completion; new pause screen; no deletion while paused; the interrupted batch resumes at launch |
| I2 | Copy created but not recorded (crash or failed verification) → duplicate on the next try | The copy's id is recorded right after import; a new try re-verifies that copy instead of creating another |
| I3 | Registry diverging from disk; unreadable registry overwritten | Changes enter memory only after a successful save; an unreadable registry is set aside (`jobs.corrotto-….json`) and reported |
| I4 | The same video started twice | The phase changes before the first `await`; atomic `pending → running` transition (`JobStore.claim`) |
| I5 | Duplicate test albums; videos verified in a test could not be adopted by the real job | Album resolved once per job; videos verified in a test are adopted by the real batch without re-encoding |
| I6 | Comparison with misaligned frames or different formats | A single pixel format for both files; timestamp check on every pair; identical dimensions required |
| I7 | The search skipped the floor and the last try; no second encode | Steps limited to floor and ceiling; start from the floor; if the quality check fails, a second encode at q + 0.06 (FR-9) |
| I8 | The estimate from samples discarded worthwhile videos | Pre-discard only if the estimate exceeds the original; the 85 % threshold applies to the real file |
| I9 | 10-bit full range read as video range | Pixel format chosen by depth **and** range |
| I11 (part) | Download failed on the first error | Three tries with increasing waits |
| I12 (part) | Hidden videos excluded; selection threshold 0.85 instead of 1.25× | `includeHiddenAssets` in the analysis and the re-reads; selection at 1.25× (§6.2) |
| m1, m2 | Wrong progress and savings | Counts on the batch; "potential savings" while the originals exist |

Tests: 27 (unit + integration on real videos), all green.

## Open (after phase 1)

| # | Problem | Where |
|---|---|---|
| C4 | iCloud Shared Photo Library not detectable with public APIs | SPEC §11 R11 |
| C3 (part) | Title/caption/keywords entered only in Photos | SPEC §11 R12 |
| I10 | The calibration (`calibrate_vt.py`) averages PSNR in dB and uses the minimum; the app averages in MSE and uses the 5th percentile. Thresholds must be recomputed with the same aggregation and at native resolution | docs/codec-research.md §Calibration |
| I12 | Estimate for 60 fps and HDR in the analysis (PhotoKit does not expose them without downloading) | FR-3 |
| I13 | Plan filters, side-by-side comparison, Undo | §5.3–6, FR-16 |
| m3 | Automatic pause on battery below 20 % | FR-18 |

## Second review (checking the fixes)

Codex confirmed I4, I11 (part) and m1, and found remaining or new problems, fixed as follows:

| # | Problem | Fix |
|---|---|---|
| C1 | A video verified by a real job (e.g. manual review) was adopted by the next job and deleted | Only copies verified **in a test** are adopted, and only by a real job |
| C2 | Albums added to the original or changes to the copy after verification | Right before deletion the current state is compared: albums (by id), favourite, hidden, duration, copy not edited |
| C3 | Metadata with the same identifier in several languages | Multisets of identifier + language + value are compared |
| C5 | Audio track starting earlier and ending earlier | The end of every track is compared too |
| P1 | A disabled commentary track becoming enabled | Enabled flag and language copied from the source and verified |
| P1 | Resume used the on-screen settings (e.g. automatic deletion instead of manual review) | Settings saved per batch (`batches.json`) and used on resume |
| P1 | Two windows → cleanup on the wrong batch | A single window; non-reentrant analysis; cleanup uses the batch of the run that just ended |
| P2 | Batch declared finished with a video still "running" | Finished only if every video is in a final state |
| P2 | Half-written registry after deletion | Deletion result saved in a single write |
| I1 | Pause clicked before the pipeline existed | The pause request is recorded at once and applied at start |
| I2 | Copy reused without a quality check | Quality is recorded with the copy's id; reuse requires it to meet the current preset |
| I3 | Unreadable registry that cannot be moved | Writes blocked and an explicit message |
| I5 | Test album not resolved → duplicate albums | Without the album the job does not start |
| I6 | Sample off by one frame; pairs without an image | Expected offset = start of the interval (within half a frame); pair without an image = error |
| I7 | Second encode impossible at q = 0.90 | The second try can go up to 1.0 |
| I8 | Pre-discard too strict | Discarded before encoding only if the estimate exceeds the original by 15 % |
| I9 | The comparator ignored full range | Same depth and range choice as the transcoder |
| I12 | Equality at 1.25× accepted | Strict comparison |
| m2 | Original removed by the user counted as potential savings | Marked as removed outside the app |

Tests: 32, all green.

## End-to-end test (6 December 2026, Balanced preset, no deletion)

| Video | Original | Copy | q | Mean PSNR / p5 | Outcome |
|---|---|---|---|---|---|
| Video D (4K HDR) | 500.3 MB | 220.9 MB (44 %) | 0.40 | 36.7 / 34.3 dB | verified |
| Video E (HDR) | 728.0 MB | 79.5 MB (11 %) | 0.40 | 41.6 / 39.2 dB | verified |
| Video F (SDR) | 5.9 MB | 1.5 MB (25 %) | 0.58 | 41.9 / 39.5 dB | verified |
| Video G (SDR) | 343.3 MB | 54.3 MB (16 %) | 0.58 | 45.2 / 43.7 dB | verified |
| Video H (iPhone 13, Dolby Vision) | 389.7 MB | 51.5 MB (13 %) | 0.40 | 42.3 dB | first **wrongly rejected** ("frames 2704 vs 2697"), verified after the fix |

Total of the 5 verified: 1,967 MB → 407 MB (−79 %). Metadata (date, location, name, favourite, hidden, albums) verified from Photos.

**Cause of the rejection:** the passthrough reader returns *media* times, before the edit list. The iPhone stores ~0.5 s of pre-roll (8 frames at "negative" timestamps plus marker buffers) and excludes them with the edit list; the decoder shows 2697 frames. Now `displayedFrameTimes` applies the track's segments and compares the **instants** of the visible frames (same count, offset ≤ 1 ms): on the real video 2697 = 2697. Dedicated integration test.

## Third review

Fixed: re-validation of date and location before deletion as well, a last check that the copies exist right before the request; a test copy is adopted only if it meets the real job's preset (otherwise it is compressed again); double "Resume" and a last-moment pause; the app's technical albums excluded from the comparison, albums compared for equality; language and extended language tag copied and verified on the video track too; metadata compared with value type and normalized language; unreadable `batches.json` blocks writes; at launch, reconciliation of verified jobs whose original is gone; reused copy added to the test album; buffers without an image rejected even with stride; inclusive 115 % threshold.

Tests: 34, all green.

## Fourth review

Fixed:
- **Deletion:** the full check (albums, date, location, favourite, hidden, duration, copy not edited) is repeated **inside** the PhotoKit request, on the state at commit time; whatever no longer passes is not deleted.
- **Technical albums** identified by id (saved at creation), not by title: a personal album with the same name counts as a user album. After import, albums are compared for equality.
- **Reusing a copy:** same rule as adoption (`JobStore.meets`: the preset's quality floor and PSNR thresholds); the copy must exist and actually be added to the test album.
- **Frames:** presentation instant **and duration** are compared (a gap between frames does not pass); boundaries in exact `CMTime`; `DoNotDisplay` samples excluded; edit lists with several segments or speed ≠ 1 read by decoding, which applies the edit list as playback does.
- **Binary metadata** compared byte by byte, with the declared type.
- **Replaced test copies** kept in `archivedCopyIds` and excluded from the scan.
- **Pending cleanup** (last-moment pause) saved in the batch and resumed after a restart.
- **Photos library change:** reconciliation leaves the jobs alone if the copy is missing too.

Tests: 36, all green.

## Closed in phase 2

| # | Problem | Solution |
|---|---|---|
| I11 | Stalled downloads and full disk | The download uses `requestData` with a stall check: stopped for 180 s, it is cancelled and retried (up to 3 times). `DiskBudget` reserves, for every video, space for the original and the copy plus a 2 GB margin; if it is missing it waits for another job to free its own, otherwise the video fails with "spazio su disco insufficiente" (not enough disk space). |
| I2 | Crash between the commit in Photos and the registry write | `ImportJournal`: the copy's id is noted with a synchronous write **inside** the Photos request, before the commit. At scan time `recoverImports` reattaches to the job the copies that exist in Photos (to be re-verified, without re-encoding) and discards the entries whose commit never happened. |
