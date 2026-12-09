# New interface: sidebar, Liquid Glass, icon colours

Date: 2026-12-08 · Status: approved in conversation, awaiting review of the document

## Why

The app must look like a native app on recent Macs: a window with a sidebar like Photos and Music, the
Liquid Glass material, colours taken from the icon. During jobs the user wants to **see the videos** (thumbnails),
and after a test run wants to **judge the quality in the app**, comparing original and copy on the same frame.

## Goals

- A single window with `NavigationSplitView`: a glass sidebar and content on the right.
- Real Liquid Glass on macOS 26 and later, falling back to translucent materials on macOS 14–15. **Minimum version
  unchanged: macOS 14.**
- The icon's palette (crimson, gold, cream) with light and dark variants.
- Video thumbnails in every grid section, taken from Photos **without downloading anything from iCloud**.
- Original/copy comparison in the Test section, with two views (side by side and wipe) chosen by the user.

## Non-goals

- No change to the compression pipeline, verification, registry or deletion: the interface uses `AppModel` as it
  is, adding only the state the view needs (selected section, thumbnails, comparison).
- No change to the minimum macOS version.
- No new features beyond those listed here.

## To avoid (it would be a failure even if it works)

- Safety warnings hidden or made less visible than today: iCloud Shared Library, titles typed in Photos,
  iCloud storage full, originals to recover.
- A choice about what to do with the originals made without seeing the warning about full iCloud storage.
- Thumbnails that start downloads from iCloud.
- A slow interface with large libraries (thousands of videos): grids must load thumbnails only when they are
  visible.
- A comparison in which original and copy show different frames.

## Constraints

- SwiftUI, as today; project generated with XcodeGen (`project.yml`, regenerate with `xcodegen generate` when
  adding files). Current SDK: macOS 27.
- The Liquid Glass APIs (`glassEffect`, `GlassEffectContainer`, `.glass`/`.glassProminent` button styles) exist
  only since macOS 26: every use sits behind `if #available(macOS 26, *)`.
- Texts in Italian, as today.
- The existing tests (65) must keep passing.

## Approaches considered

**Graphics:** only one sensible path, SwiftUI with a small compatibility layer (real glass from macOS 26,
materials below). AppKit (`NSSplitViewController`, `NSGlassEffectView`) would give more control but would rewrite
an all-SwiftUI app, with no benefit to the user.

**Original/copy comparison** (the user's choice: **B**):

- A · Two `AVPlayer`s synchronized on the same clock, wipe as a mask. Quick to build, but during playback they
  can drift by a frame; frame stepping has to drive two players.
- **B · A single `AVPlayer`** on an `AVMutableComposition` with both video tracks on the same timeline, and a
  custom compositor (`AVVideoCompositing` + Core Image) that draws them side by side or split by the wipe, with
  zoom. Same frame by construction, during playback, paused and frame by frame. More code.
- C · Still frames only (`AVAssetImageGenerator`). Precise but without motion, where compression shows the most.

## How it works

### Window structure

The screens that come before the library stay full-window, as today: Photos permission, permission denied,
analysis in progress. They become a **centred glass card with the app icon**.

After the analysis the window is a `NavigationSplitView`:

**Sidebar** (with counts to the right of each item, where they make sense):

- *Library*: Overview · To Compress (n) · Excluded (n)
- *Jobs*: Test (n) · In Progress (n done/total, only while a job is running) · Completed · Originals to Review

**Toolbar:** on the left the quality (segmented: Balanced, Maximum, Savings); on the right "Test" and
"Compress…" (crimson, prominent). During a job the start buttons are disabled and there is "Pause".

When a job starts the selection moves to "In Progress"; when it ends, to "Test" (if it was a test run) or to
"Completed". The selected section must not break today's flows driven by `AppModel.phase` (`running`, `paused`,
`finished`): the phase decides what is possible, the sidebar only what is being looked at.

**Analyses after the first** *(the document author's choice)*: only the first analysis at launch uses the
full-window card. Later ones happen **inside the window with the sidebar**: the sections stay visible, a progress
indicator appears in the toolbar, the counts update at the end. They start from: "Re-analyze" (toolbar, always
available outside a job) and automatically at the end of every job, so Overview and "To Compress" never go stale.
This requires `AppModel` to tell the first analysis from later ones (for example a `hasLibrary` flag), without
changing what `scan()` does.

**Start buttons by phase:** enabled in `ready` and `finished` (from `finished` the app moves to `ready` with the
automatic end-of-job analysis, before it can start again); disabled in `running` and during an analysis; in
`paused` disabled, because there is "Resume" (starting over by re-queuing the videos is today's behaviour only
through the analysis, and stays that way: "Re-analyze" while paused goes back to `ready`).

**Warnings:** the red one about originals to recover (`originalsToRecover`) stays red and at the top of the
content, in every section. The others (new version, `model.message` messages) become glass bars at the bottom of
the content. A half-finished job (`resumable`) is a glass bar with "Resume" at the top of the Overview.

### Sections

- **Overview:** glass tiles (videos in the library, to compress, estimated recoverable space in crimson); "The
  heaviest" with thumbnails and estimated size before → after; an always-visible "Warnings" tile (iCloud Shared
  Library, titles/captions/keywords typed in Photos) that expands to today's full text.
- **To Compress:** a grid of thumbnails of the eligible videos, with size and estimated savings; sorted by size
  (default) or date.
- **Excluded:** a grid split by reason (`SkipReason`), with the reason's name as the header.
- **Test:** a grid of the last local test run, with size before → after and percentage. It is rebuilt from the
  registry, with no new data in Core *(the document author's choice)*: the `checkedLocally` jobs whose two files
  still exist (the folder is emptied on every test run, so only the last run's remain); their batch is "the last
  test run", and the skipped and failed ones are taken from there too. If a test video then ends up in a real
  job it leaves the Test section: that is fine; every thumbnail has "Compare". At the top, "Show in Finder" on
  the test folder and a line reminding that the folder is emptied on the next test run. Skipped or failed test
  videos are shown with the reason.
- **In Progress:** a progress bar (done/total, space saved so far) and a grid of the batch:
  - done: a green ✓ and the percentage saved;
  - in progress: a gold ring with the phase's progress and the phase name (from `model.live`);
  - queued: faded thumbnail;
  - skipped: a grey mark with the short reason; failed: an orange mark.
  Click on a thumbnail: a popover with details (size before/after, quality, PSNR, error or skip note).
  While paused the same section shows "Resume" instead of "Pause".
  **Note:** today's progress counts as done only verified/originalDeleted/skipped/failed and forgets
  `checkedLocally` (it shows 0 in a local test run): the new count must include it.
- **Completed:** a grid of the compressed and verified videos, the most recent batch at the top. For the finished
  batch there are today's actions: "Delete N verified originals…" (real job) and the summary of the space freed or
  that can be freed; text and warnings about deletion identical to today.
- **Originals to Review:** how many originals are in the "Replaced Originals" album and an "Open in Photos"
  button, with today's explanation.

### Starting a job

"Compress…" opens a **confirmation sheet**: how many videos, estimated size before → after, the chosen quality,
and the choice of what to do with the originals (album to review / deletion with a single confirmation), with
right below it **all three of today's warnings**: iCloud storage full, iCloud Shared Library,
titles/captions/keywords typed in Photos (telling the user to choose the album if they use them). Cancel /
Compress. The originals choice leaves the main screen and lives only here (still saved in
`model.settings.deleteMode` as today). "Test" starts without a sheet, as today.

### Thumbnails

`PHCachingImageManager` with `isNetworkAccessAllowed = false` (never downloading from iCloud), sized for the cell
and the screen's scale factor, loaded when the cell appears (`LazyVGrid`) and cancelled when it disappears. If there
is no thumbnail, a neutral tile with the video icon. The video's duration at the bottom right of the thumbnail, as
in Photos.

### Comparison

A separate window (or large sheet) opened by "Compare" on a Test video; it uses the job's `localOriginalPath` and
`localCopyPath`.

- One `AVPlayer` on an `AVMutableComposition` with both video tracks inserted from time zero (verification
  guarantees the same times and the same geometry) and the original's audio.
- An `AVVideoCompositing` compositor with Core Image: it reads both frames of the same instant, applies the
  rotation (`preferredTransform`) and draws:
  - **side by side:** original on the left, copy on the right;
  - **wipe:** a single image, original to the left of the gold line and copy to the right; the line can be
    dragged.
- Zoom (1×, 2×, 4×) with panning by dragging; the same point magnified on both images.
- Controls in a glass bar: play/pause, previous/next frame, timeline, zoom, side-by-side/wipe selector. At the
  top: name, size before → after with percentage, mean PSNR.
- Moving the wipe or the zoom while paused must redraw the frame at once.
- HDR videos are shown **in real HDR** on displays that support it (EDR: highlights beyond white), with the
  compositor and the player layer in an extended format and colour space; on SDR displays the system adapts them.
  *(The document author's choice: with a conversion to SDR the artifacts in the highlights, where HDR compression
  goes most wrong, would not be visible.)* SDR videos stay SDR.

### Palette

In the asset catalog, with light and dark variants:

| Name | Light | Dark | Use |
|---|---|---|---|
| Crimson | `#9E1B2A` | brighter, readable on burgundy | accent colour, main buttons, savings |
| Gold | `#E0A526` | `#F0C25A` | progress, rings, wipe line, selection in dark mode |
| Cream | `#F3E6D3` (gradient background) | dark burgundy `#1A0E10`–`#3A1C21` | window background |

The app's accent colour becomes crimson. The glass can have a light tint from the palette, without covering the
background.

### Compatibility layer

One modifier for glass surfaces (tiles, bars, launch card) and one for buttons: from macOS 26 `glassEffect` /
`.glass` styles; below, `.regularMaterial` with a thin light border and `bordered` / `borderedProminent` styles
with the palette's tint. Views never call the glass APIs directly.

### Code organization

The views move from `OSxPhotoCompressorApp.swift` to separate files under `Sources/App/Views/` (one per section,
plus shared components: thumbnail grid, number tile, warning bar, comparison). The comparison compositor and the
thumbnail loader in their own files.

## Left to the builder

- Exact sizes of cells, spacing, radii; number of grid columns (adaptive to the width).
- Whether the comparison is a separate window or a sheet: what matters is that it is large and resizable.
- How to update the "In Progress" grid without reloading thumbnails on every pipeline event.
- Tests: unit tests for the compositor's geometry (wipe, zoom, side by side, rotation) and for the progress count;
  the rest is checked by launching the app.
