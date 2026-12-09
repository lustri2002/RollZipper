# Research: codecs, quality control and Photos/iCloud compatibility

**Date:** 6 December 2026
**Goal:** choose a codec and settings to re-compress ~4,700 videos (95 GB) and, perhaps, ~30,000 photos (45 GB JPEG + 4 GB HEIC) without losing playback or display on iPhone, iPad, Mac and iCloud.com.
**Method:** primary sources only (Apple, AOMedia/SVT-AV1, x265, Fraunhofer, papers with BD-rate). Where the source is secondary or missing, I say so: see [Unverified / to test](#unverified--to-test). Citations `[n]` refer to [Sources](#sources).

## Summary and recommendation

> **Decision (6 December 2026): official Apple tools only, i.e. HEVC with VideoToolbox at constant quality, with the value searched per video** (SPEC §7.2). We knowingly give up x265's extra 13–30 % and AV1's extra 30–50 %, in exchange for zero dependencies, no GPL constraint, 4–6× real-time speed and full compatibility.

> **Update after the [local benchmark](#local-benchmark):** the recommendation below (VideoToolbox at constant quality) must be **corrected**. On the library's videos, at the same perceived quality (VMAF ≈ 93–95):
> - **x265** produces files **13–30 % smaller** than VideoToolbox, while staying HEVC, so compatible everywhere;
> - **SVT-AV1** does a further **19–43 %** better than x265, but does not play on non-Pro iPhone 11–15 and M1/M2 Macs.
>
> Given the goal "maximum savings with full compatibility", the recommendation becomes:
> - **default: HEVC with x265** (preset `medium`, CRF tuned per video with a VMAF check), muxed with AVAssetWriter in passthrough to keep the metadata;
> - **fast option: VideoToolbox** at constant quality, with the value searched per video;
> - **AV1:** only as an explicit "all my devices are recent" option, after checking import into Photos and iCloud (N7).
>
> Consequence: x265 is GPL v2+, so shipping it inside the app requires a **GPL-3.0** licence for the project, not MIT.

**Video (initial recommendation, from sources):** **HEVC through VideoToolbox (Apple Silicon hardware encoder), at constant quality (`kVTCompressionPropertyKey_Quality`), with resolution, frame rate and audio unchanged.** 8-bit SDR sources stay Main 8 bit. HDR sources (HLG or Dolby Vision 8.4) stay Main10 + BT.2020/HLG with `kVTCompressionPropertyKey_HDRMetadataInsertionMode = Auto`. A video is skipped if the estimated savings are below a threshold (e.g. < 15 %) or if the source is already HEVC at a low bitrate.

**Photos:** **no conversion in v1.** Later an optional, lossy JPEG → HEIC conversion can be offered, only after quality tests. **No to JPEG XL and AVIF.**

Reasons:

1. **HEVC is the only codec more efficient than H.264 that works everywhere in the ecosystem.** Apple lists HEVC among the iCloud Photos formats [12]. 8/10-bit HEVC hardware decoding exists since the A9 [2], so on every iPhone that supports iOS 26/27 (iPhone 11 and later [35]). The reduction is up to 40 % versus H.264 at the same quality [2]. In Phase 0 we measured −60 % on 1080p60 H.264 and −37 % on HEVC 1080p30 [37].
2. **AV1 is excluded for compatibility, not efficiency.** SVT-AV1 beats x265 by 25–39 % in VMAF BD-rate [23]. But AV1 hardware decoding exists only from A17 Pro, M3, M4 and A18 onwards [3][5][6][7][9]. iPhone 11–15 and M1/M2 Macs, still supported, do not have it [4]. Apple states Safari's AV1 support only "on devices with hardware decoding" [10]. AV1 is also not among the formats listed for iCloud Photos [12].
3. **VVC/H.266 is excluded.** It does about 50 % better than x265 at comparable times [24], but no Apple device lists it among the supported formats [3][9].
4. **VideoToolbox versus x265.** x265 (slow/veryslow preset, CRF) probably compresses more at the same quality, but this is not verified on a primary source for Apple's encoder. On the other hand VideoToolbox is much faster: 4.4× real time on 1080p60 [37]. It handles HLG and Dolby Vision 8.4 natively [15] and needs neither ffmpeg nor GPL code in the stack, as already confirmed in Phase 0 [37]. For 95 GB speed matters: x265 remains a possible SDR-only "maximum compression" mode, to be evaluated with the benchmark.
5. **Constant quality instead of average bitrate.** The library is heterogeneous (1080p30, 1080p60, 4K HDR), and a fixed bitrate wastes bits on simple videos and degrades complex ones. Constant quality on HEVC is only available on Apple Silicon [22]. It is a 0–1 value not calibrated in the documentation [18], so it must be tuned with SSIM/VMAF by frame index (FR-9 [37]). Since macOS 27 there is also the `kVTCompressionPreset_ConsistentQuality` preset [20], to try.
6. **The other levers, i.e. downscaling 4K → 1080p and 60 → 30 fps, give large savings but lose information.** They must be offered as explicit options, not as defaults. Audio weighs about 1 % and is not worth touching.
7. **Photos.** HEIC takes about half the space of an equivalent JPEG [10], but converting JPEG → HEIC is a second lossy compression. JPEG XL recompresses JPEGs losslessly (about −20 % [10]) and iOS 17 / macOS 14 decode it [10]. But it is not among the iCloud Photos formats [12], and the behaviour of Photos and iCloud.com is undocumented. With 30,000 photos the risk outweighs the gain.
8. **Space freed.** In iCloud space is freed at once: items in "Recently Deleted" do not count towards the quota [13]. On devices with "Optimize Storage" the local gain is small, because reduced versions are kept there [12]. The full local gain only happens on Macs with "Download Originals".

## Video codec comparison table

| | **H.264** (current) | **HEVC – VideoToolbox HW** | **HEVC – x265 SW** | **AV1 – SVT-AV1 / libaom** | **VVC – VVenC** |
|---|---|---|---|---|---|
| Efficiency vs H.264 | reference | up to −40 % stated by Apple [2]; measured −60 % on iPhone sources [37] | as HEVC (up to −40 % [2]); x265 vs x264 not reported directly in [23] | SVT-AV1 p2: −72 % vs x264 (VMAF) [23] | ~−50 % vs HEVC [24] |
| Efficiency vs x265 | — | probably worse than x265 slow (**unverified**) | reference | SVT-AV1 p6: −25 %; p2: −39 % vs x265 veryslow 2-pass [23] | ~−50 % at x265's slow presets (PSNR) [24] |
| Encode speed on Apple Silicon | — | very high: 4.4× real time on 1080p60 (M-series, Phase 0) [37] | slow: veryslow 2-pass = 3,233 CPU-hours on the paper's dataset [23] | p6 ~150 hours vs p2 ~1,070 hours [23]; Neon/SVE2 optimisations in every release 1.8–4.3 [27] | very slow; no preset as fast as x265's fast presets [24] |
| Apple HW encode | yes | **yes** (A10+ 8 bit [2]; every M-series) | no | **no**: Apple's spec sheets list only AV1 *decoding* [7][8] | no |
| Apple HW decode | all | A9+ (8/10 bit), Intel Skylake/Kaby Lake [2] | = HEVC | **only A17 Pro, A18+, M3, M4, M5** [3][5][6][7][8][9]; **not** on A13–A16 and M1/M2 [4] | **none** |
| SW decode fallback | yes | yes, 8 and 10 bit on iOS and macOS [2] | = HEVC | no documented system decoder (**unverified**); Safari only with HW [10] | no |
| Photos / iCloud Photos | ✅ (MP4/MOV) [12] | ✅ "HEVC" in the official list [12] | ✅ (same HEVC bitstream) | ❌ not in the list [12]; import undocumented | ❌ |
| HDR HLG / Dolby Vision 8.4 | no (H.264 → SDR) [15] | ✅ Main10 + DV 8.4 with `HDRMetadataInsertionMode` [15] | HLG yes; Dolby Vision RPU **lost** (needs external tooling, **unverified**) | HDR10/HLG yes; Dolby Vision on AV1 not supported by Apple (**unverified**) | — |
| Licence in the stack | system | system | GPL v2 (x265) | BSD (SVT-AV1) | BSD-3 (VVenC) |

> Note on the first row: paper [23] reports BD-rates against x265 veryslow 2-pass and x264, not x265 vs x264 directly. The "40 %" of HEVC vs H.264 comes from Apple [2].

## 1. Video codecs: efficiency, speed, Apple hardware

### HEVC
- Apple states HEVC needs "up to 40 % less bitrate than H.264" and HEVC export presets are "up to 40 % smaller at the same quality" [2].
- Hardware [2]:
  - 8- and 10-bit HW decoder since the **A9** (iPhone 6s);
  - 8-bit HW encoder since the **A10 Fusion**;
  - 8-bit HW decode on 6th-gen Intel (Skylake), 10 bit on 7th gen (Kaby Lake);
  - **8- and 10-bit software fallback** on macOS and iOS.
- Every iPhone supported by iOS 26/27 therefore has 10-bit HEVC HW decoding: iPhone 11 / SE 2nd gen and later [35], secondary source. macOS 27 runs only on Apple Silicon [36] (secondary source); Intel Macs stay on macOS 26.
- **VideoToolbox vs x265:** I found no primary sources with BD-rates for Apple's hardware encoder. An indirect hint comes from other vendors' hardware encoders: in paper [23], NVENC-AV1 does only 5 % better than x265 medium 2-pass and 50 % worse than SVT-AV1 p2. HW encoders trade efficiency for speed. To be measured (see [Local benchmark](#local-benchmark)).
- x265: default rate control CRF 28 (range 0–51), default preset `medium` [28][29].

### AV1
- **Efficiency** [23] (Vibhoothi et al., 2024, over 35,000 encodes, VMAF BD-rate):
  - SVT-AV1 1-pass preset 2: −72 % vs x264, **−39 % vs x265**, −50 % vs NVENC-AV1;
  - SVT-AV1 preset 6: **−25 % vs x265 veryslow 2-pass**, with 85 % less computation than preset 2;
  - older studies (libaom vs HM) give about −24 % [23].
- **SVT-AV1** [26]:
  - `--crf` 1–70, default 35;
  - `--preset` −1…13, default 8;
  - `--film-grain` 0–50;
  - `--input-depth` 8/10.
- Continuous Arm Neon/SVE2 optimisations: 4.5–8× since 1.8.0, +10–25 % on high bit depth in 3.0, latest release 4.3.0 of 2026-11-01 [27].
- **Apple hardware: decoding only.**
  - A17 Pro has "a dedicated AV1 decoder" [5]. The iPhone 15 Pro spec sheet lists AV1 among the playback formats [3], the iPhone 15 (A16) one does not [4].
  - iPhone 16 (A18) lists AV1 for playback, but not for recording [9].
  - Mac: M3 introduces AV1 decoding [6]; M4 brings it to iPad [7]; M5 Pro/Max: "AV1 decode" [8].
  - No Apple source mentions an AV1 **encoder**.
- Safari 17: AV1 "only on devices with hardware decoding" [10]. Safari 17.5 fixes HW decoding on iPhone 15 Pro [11].
- **Consequence:** on non-Pro iPhone 11–15, pre-M4 iPads and M1/M2 Macs, an AV1 file would not play with the system frameworks. The lack of a system software decoder is **unverified** on a primary source, but consistent with [10].

### VVC / H.266
- VVenC [24][25]:
  - the 3 fastest presets match the times of x265's 3 slowest presets, with **about 50 % less bitrate** (PSNR);
  - it has no presets as fast as x265's quick presets;
  - VVC does about 50 % better than HEVC at the same subjective quality.
- Apple: no support listed in the device specs [3][9] or in the iCloud Photos formats [12]. **Unusable** for this purpose.

## 2. Photos / iCloud Photos: accepted formats and playback

- **iCloud Photos** stores "in their original format at full resolution" these formats: **HEIF, JPEG, RAW, PNG, GIF, TIFF, HEVC and MP4** [12]. AV1, VVC, JPEG XL and AVIF are **not listed**.
- **Shared Albums** [14]: HEVC, MP4, QuickTime, H.264, MPEG-4; videos up to 15 minutes, delivered at 720p. Not our concern, but it confirms the set of "official" codecs.
- **Sharing and compatibility** [1]:
  - with AirDrop, Messages or Mail to devices without HEVC/HEIF support, files may be converted automatically to H.264/JPEG;
  - with iCloud Photos the original format, resolution and frame rate are **preserved**;
  - a conversion may happen on USB import, unless "Keep Originals" is used;
  - 1080p and ≤ 60 fps are "more widely compatible with older devices".
- **PHAssetCreationRequest:** Apple does not publish a list of accepted codecs.
  - Incompatible files fail with `PHPhotosErrorInvalidResource`.
  - The practical check suggested on the developer forums is `UIVideoAtPathIsCompatibleWithSavedPhotosAlbum` [38]. On macOS an equivalent is needed, for example `AVURLAsset.isPlayable` / `isCompatibleWithSavedPhotosAlbum`.
  - Whether an AV1 or VVC import is accepted and how it is handled on devices without a decoder: **unverified**.
- **iCloud.com:** no Apple documentation on how HEVC videos play in browsers without HEVC, or on any server-side transcoding. **Unverified.**

## 3. HDR: HLG and Dolby Vision 8.4

Apple's document "Incorporating HDR video with Dolby Vision into your apps" [15] establishes these points:
- **iPhone video format:** Dolby Vision **Profile 8, compatibility 4 (HLG)**, 10-bit HEVC, in MOV. The base layer is HLG: HEVC decoders without Dolby Vision play it as HLG.
- **AVAssetExportSession:** HEVC presets preserve Dolby Vision 8.4; H.264 presets convert to SDR.
- **AVAssetWriter:** preserving Dolby Vision 8.4 requires:
  - a 10-bit profile (`kVTProfileLevel_HEVC_Main10_AutoLevel`);
  - BT.2020 / HLG / 2020 matrix colour;
  - `kVTCompressionPropertyKey_HDRMetadataInsertionMode = kVTHDRMetadataInsertionMode_Auto`;
  - 10-bit pixel buffers (e.g. `x420`).
- **AVAssetReader → AVAssetWriter pipeline:** if the **pixels are changed**, for example with downscaling, set `kVTCompressionPropertyKey_PreserveDynamicHDRMetadata = false` and AVAssetWriter **recomputes** the Dolby Vision 8.4 metadata. When decoding, `kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata` (default true) carries the per-frame metadata into the buffers.
- **AVVideoComposition:** drops the Dolby Vision per-frame metadata.
- **TN3145:** Apple's APIs preserve the ambient viewing environment by default when exporting Dolby Vision 8.4 [16].

**Implications:**
- (a) HLG is already preserved in Phase 0 [37]. For Dolby Vision the insertion key must be added and the `dvvC` box checked in the output with `mediainfo`/`AVAsset`.
- (b) For x265 or SVT-AV1, Apple does not document preserving the Dolby Vision RPU: with ffmpeg it would be lost, leaving only HLG. Using external tools is **unverified**.
- (c) On non-Dolby Vision devices playback degrades safely to HLG.

## 4. Quality control: constant quality or bitrate

| Encoder | Constant quality mode | Notes |
|---|---|---|
| VideoToolbox HEVC | `kVTCompressionPropertyKey_Quality` 0.0–1.0 [18] | The documentation describes it in "JPEG" terms: 0.25 low, 0.5 normal, 0.75 high, 1.0 lossless where supported. For video it works as CQ **only on Apple Silicon**: mode added with M1, FFmpeg `-q:v` patch limited to Apple Silicon [22]. |
| VideoToolbox (macOS 26+) | `kVTCompressionPreset_HighQuality` [21] | "Higher quality with slower encoding". |
| VideoToolbox (macOS 27+) | `kVTCompressionPreset_ConsistentQuality` [20] | "Consistent quality across frames with relaxed rate control constraints". Ideal candidate, to try. |
| VideoToolbox | Multipass (`kVTCompressionPropertyKey_MultiPassStorage`) [19] | To be checked at runtime with `VTSessionCopySupportedPropertyDictionary`. Useful mainly with average bitrate. |
| x265 | CRF 0–51, default 28 [28] | Slower presets = more efficiency [29]. |
| SVT-AV1 | CRF 1–70, default 35 [26] | — |

Other useful keys [17]:
- `MaxAllowedFrameQP` / `MinAllowedFrameQP`: limit the quality extremes;
- `SpatialAdaptiveQPLevel`;
- `DataRateLimits`: peak cap;
- `CalculateMeanSquaredError`: per-frame MSE metric, useful for a cheap quality check.

**Recommendation:**
- Constant quality, with a single `Quality` value calibrated on the benchmark, plus a downstream check (SSIM/VMAF by frame index, FR-9).
- If the check fails, re-encode at a higher quality; if the savings are < threshold, discard.
- Average bitrate with a table per resolution/fps is plan B, for example for Intel Macs or if constant quality on Main10 is not supported.
- Paper [23] shows that with modern encoders 1-pass is competitive with 2-pass: the 2-pass gain is about 5 % for +18–20 % time on x264/x265.

## 5. Other levers besides the codec

| Lever | Indicative savings | Source / status | Recommendation |
|---|---|---|---|
| 4K → 1080p | large: pixels ÷4, bitrate typically −50…−70 % | **unverified estimate** | Only as an explicit option, it loses detail. With Dolby Vision: `PreserveDynamicHDRMetadata = false` [15]. |
| 60 → 30 fps | medium: −20…−35 %, the extra frames cost less thanks to temporal prediction | **unverified estimate** | Explicit option. Ruins slow-motion and pans; variable frame rate/slo-mo videos must be excluded. |
| Audio | ~1 %: AAC ~0.2 Mbit/s out of ~23 Mbit/s total for clip A (2,611 MB / 15 min) [37] | calculation | **Do not touch** (passthrough). |
| GOP / B-frames | a few % | **unverified** | `AllowFrameReordering = true`, `MaxKeyFrameIntervalDuration` 2–4 s [17]; to be measured. |
| 10 bit on 8-bit sources | small, less banding | **unverified** | Default 8 bit for SDR. Main10 is HW-decoded since A9 [2], so it would be compatible; to be measured. |
| Skipping files already efficient | avoids waste | — | Minimum savings threshold, for example on HEVC videos already compressed (Phase 0: −37 %). |

## 6. Photos: HEIC, JPEG XL, AVIF or JPEG

- **HEIC:** "a HEIC photo can take about half the space of a JPEG of equivalent quality" [10]. It is in the iCloud Photos list [12] and viewable since iOS 11 / macOS 10.13 [1]. Converting an existing JPEG however **re-encodes lossily**: the real gain on an already compressed JPEG is below 50 % (**unverified**, to be measured with SSIMULACRA2/Butteraugli).
- **JPEG XL:**
  - WebKit supports it since Safari 17 on iOS 17, iPadOS 17, macOS Sonoma, Ventura and Monterey [10].
  - Lossless recompression of JPEGs saves **~20 %** on average [10]. `cjxl` applies it by default to JPEGs and `djxl` reconstructs the original JPEG [30].
  - Apple uses JPEG XL in ProRAW on iPhone 16 Pro, only inside DNG [33], secondary source. Apple's ProRAW page does not mention it [34].
  - The `public.jpeg-xl` UTType is available since iOS 18.2 / macOS 15.2 according to the Apple page found while searching [32].
  - It is **not** in the iCloud Photos list [12]. Display on iCloud.com (Chrome/Firefox do not support JXL) and writing through ImageIO are **unverified**.
- **AVIF:** decoding since Safari 16 on iOS 16 and since Safari 16.1 on macOS Ventura / iPadOS 16 [31]. Not in the iCloud Photos list [12]. Not worth it compared with HEIC in the Apple ecosystem.
- **Recommendation:** v1 without photos. Videos are 95 GB against 49 GB of photos and have a much larger gain per unit of risk. Next phase: optional JPEG → HEIC at high quality, only on large JPEGs, keeping EXIF/GPS/date with ImageIO, after a visual check. JPEG XL is to be reconsidered only if Apple adds it to the iCloud Photos formats.

## 7. iCloud Photos storage model

- iCloud Photos keeps the **full-resolution originals in their original format** [12].
- **Optimize Storage:** the device keeps "space-saving versions", starting from the least used ones, and downloads originals on demand [12].
- **Download Originals:** the device keeps the full originals [12].
- Photos in iCloud Photos use both iCloud and device storage and are not duplicated in the iCloud backup [12].
- **Recently Deleted:** items stay 30 days but **"do not count towards your iCloud storage"**. If the quota is exceeded, deleted items are removed at once and cannot be recovered [13].

**Consequences for OSxPhotoCompressor:**
- The **iCloud quota** drops as soon as the new asset is uploaded and the old one deleted (moved to Recently Deleted) [13].
- Locally with **Optimize Storage**, the gain only concerns cached originals and optimized versions, which Apple generates and does not document. For most of the library it is small (**unverified** in size).
- On Macs with **Download Originals** the gain is full.
- How much local space items in Recently Deleted take on a device is undocumented (**unverified**).
- The "quota exceeded" case: deletion becomes irreversible [13]. The app must warn and keep a safety copy of the originals before deleting.

## Unverified / to test

| # | Claim | Status | Local test |
|---|---|---|---|
| N1 | Efficiency of VideoToolbox HEVC vs x265 (slow/medium, CRF) | no primary source | VMAF/SSIM BD-rate on 6–10 clips: VT with `Quality` 0.4/0.5/0.6/0.7, against x265 CRF 22/24/26/28 slow |
| N2 | Mapping between VT's `Quality` value and perceived quality, behaviour on Main10 | generic documentation [18], Apple Silicon from [22] | Sweep on SDR and HLG clips; check that the property is accepted with Main10 |
| N3 | `kVTCompressionPreset_ConsistentQuality` (macOS 27) / `HighQuality` (macOS 26) | API signature only [20][21] | Same clip: preset vs `Quality`, comparing size/VMAF/time |
| N4 | Multipass support in the HEVC HW encoder | API documented [19], encoder support unknown | `VTSessionCopySupportedPropertyDictionary` |
| N5 | Preserving Dolby Vision 8.4 with AVAssetReader/Writer and `HDRMetadataInsertionMode` | documented [15], to be checked on our files | Check `dvvC`/RPU in the output and DV playback on iPhone and Mac |
| N6 | No software AV1 decoder in Apple's frameworks | secondary sources + [10] | `VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)` and `AVURLAsset.isPlayable` on M1/M2 Macs |
| N7 | Importing AV1/VVC with PHAssetCreationRequest and behaviour in iCloud | undocumented | Not needed if we stay on HEVC |
| N8 | Savings of 4K → 1080p, 60 → 30 fps, 10 bit on 8-bit sources, long GOPs | estimates | Measure with VMAF at equal quality on the test clips |
| N9 | Handling of JPEG XL, AVIF and converted HEIC in Photos, iCloud.com and iCloud for Windows | undocumented [12] | Only if photos are implemented |
| N10 | Real gain of JPEG → HEIC on already compressed JPEGs | estimate | 100 sample JPEGs: size and SSIMULACRA2 |
| N11 | Playback of HEVC/HDR videos on iCloud.com in non-Safari browsers | undocumented | Manual test with Chrome/Firefox |
| N12 | Local space of items in Recently Deleted and of optimized versions | undocumented | Measure free space before and after on a test iPhone |
| N13 | List of iOS 27 devices (iPhone 11+) and of macOS 27 (Apple Silicon only) | secondary sources [35][36] | Check on Apple's official page |
| N14 | JPEG XL in ProRAW on iPhone 16 Pro | secondary source [33] | Irrelevant for v1 |

## Local benchmark

**Machine:** Apple M5 (10 cores), macOS 27.2, ffmpeg 9.1 (libx265, libsvtav1, hevc_videotoolbox), libvmaf.
**Script:** [`tools/bench_codecs.py`](../tools/bench_codecs.py).

**Method:**
- The first 10 s of each test video are used.
- The reference is decoded losslessly to FFV1, and every encoder starts from it.
- VMAF (model v0.6.1) is computed **by frame index**, with the same number of frames verified. 4K is scaled to 1080p, as is common practice.
- Size in % is relative to the original clip.

> **Method note.** The first attempts gave VMAF 1–70 even for visually identical copies. The `libvmaf` filter paired misaligned frames because the original and the copy have timestamps rounded differently (e.g. 0.033 vs 0.0333 s). The fix `settb=1/25,setpts=N` on both inputs was verified with the reference against itself (VMAF 99.97) and with PSNR by index (37–41 dB). The same error explains the low SSIM values of Phase 0. **The product's quality check (FR-9) must align by index.**

### Raw results (10 s clips)

**A — 1080p60 H.264, 23.1 Mbit/s**

| Configuration | Size | Mbit/s | Mean VMAF (min) | Speed |
|---|---|---|---|---|
| VT HEVC 9.1 Mbit/s (current policy) | 40.1 % | 9.28 | 91.0 (69.1) | 4.1× |
| VT HEVC q=45 / q=55 | 10.7 % / 20.5 % | 2.47 / 4.75 | 79.9 / 89.5 | 4.2× |
| x265 medium crf 22 / 25 / 28 | 20.6 % / 12.1 % / 7.4 % | 4.78 / 2.81 / 1.72 | 93.5 / 90.8 / 87.0 | 0.8–1.0× |
| SVT-AV1 p6 crf 30 / 36 / 42 | 21.2 % / 11.7 % / 7.4 % | 4.91 / 2.71 / 1.72 | 95.4 / 93.5 / 91.7 | 0.9–1.0× |

**B — 1440p30 H.264 full range P3, 19.9 Mbit/s**

| Configuration | Size | Mean VMAF (min) | Speed |
|---|---|---|---|
| VT HEVC 6.5 Mbit/s (current policy) | 33.0 % | 88.2 (75.2) | 6.1× |
| VT HEVC q=45 / q=55 | 19.3 % / 36.1 % | 88.8 / 97.3 | 6.0× |
| x265 medium crf 22 / 25 / 28 | 55.8 % / 37.9 % / 25.8 % | 99.3 / 97.8 / 94.9 | 0.6–0.7× |
| SVT-AV1 p6 crf 30 / 36 / 42 | 55.3 % / 35.1 % / 22.9 % | 99.6 / 98.6 / 96.5 | 1.1–1.2× |

**C — 1080p30 HEVC, 10.8 Mbit/s** (already HEVC)

| Configuration | Size | Mean VMAF (min) | Speed |
|---|---|---|---|
| VT HEVC 6.5 Mbit/s (current policy) | 61.3 % | 85.3 (60.8) | 6.2× |
| VT HEVC q=45 / q=55 | 30.6 % / 63.6 % | 81.4 / 95.0 | 6.1× |
| x265 medium crf 22 / 25 / 28 | 96.0 % / 63.0 % / 40.3 % | 99.0 / 96.5 / 91.2 | 0.6–0.8× |
| SVT-AV1 p6 crf 30 / 36 / 42 | 86.1 % / 50.8 % / 30.0 % | 99.3 / 96.9 / 91.6 | 1.3× |

**D — 4K60 HEVC HDR HLG 10 bit, 53.6 Mbit/s**

| Configuration | Size | Mean VMAF (min) | Speed* |
|---|---|---|---|
| VT HEVC 25.2 Mbit/s (current policy) | 48.2 % | 81.0 (72.6) | 0.4× |
| VT HEVC q=25 / 35 / 45 / 55 | 24.8 % / 44.6 % / 87.1 % / 180.6 % | 80.6 / 89.7 / 96.1 / 99.4 | 0.4× |
| x265 / SVT-AV1 | _test stopped after the decision to use VideoToolbox only_ | | |

\* On 4K the speed is limited by decoding the FFV1 reference (2.9 GB for 10 s), not by the encoder.

### Comparison at equal quality (VMAF ≈ 93–95, "visually transparent")

Values interpolated from the tables above: the size needed to reach the same quality.

| Clip | VT HEVC (q) | x265 medium | SVT-AV1 p6 | x265 vs VT | AV1 vs x265 |
|---|---|---|---|---|---|
| A 1080p60 H.264 | ~30 %¹ | ~21 % | ~12 % | **−30 %** | **−43 %** |
| B 1440p30 H.264 | ~30 % | ~26 % | ~21 % | −13 % | −19 % |
| C 1080p30 HEVC | ~64 % | ~56 % | ~45 % | −13 % | −20 % |

¹ Estimate between q=55 (89.5 at 20.5 %) and the fixed bitrate (91.0 at 40.1 %); a q≈60 point is needed to pin it down.

### What the numbers say

1. **The current fixed-bitrate policy is the worst.** On clip A it spends 40 % for VMAF 91. x265 and AV1 get *higher* quality with half the space. On clip C the minimum quality drops to 60.8: a fixed bitrate damages difficult scenes. **It must be abandoned.**
2. **VideoToolbox's constant quality is fast but its scale is not stable.**
   - The same q=55 gives VMAF 89.5 on A and 97.3 on B.
   - On 4K HDR the scale is completely different: q=45 takes 87 % and q=55 is *larger than the original*.
   - A fixed value is not enough: a per-video search is needed (encode, measure, adjust). VT allows it because it runs at 4–6× real time.
3. **x265 medium does 13–30 % better than VideoToolbox at the same quality.** The advantage is largest on 60 fps H.264 sources, i.e. the largest part of the library. Cost: 0.6–1× real time instead of 4–6×.
4. **SVT-AV1 p6 does a further 19–43 % better than x265 and is even faster than x265 medium** on M5. It is the outright winner on efficiency, but the compatibility problem remains (§1): no decoding on non-Pro iPhone 11–15 and on M1/M2 Macs, and AV1 missing from the iCloud Photos list.

### Projection on the library (20.9 hours of video)

| Strategy | Estimated encoding time (M5) | Estimated final size of the compressible videos (83 GB today) |
|---|---|---|
| VT fixed bitrate (current) | ~4–5 h | ~32 GB, quality not guaranteed |
| VT constant quality with per-video search | ~8–10 h (≈2 passes) | ~25–28 GB |
| **x265 medium CRF ~23–26 + VMAF check** | **~25–35 h** | **~18–22 GB** |
| SVT-AV1 p6 CRF ~36–38 | ~18–22 h | ~11–14 GB |

The sizes are extrapolated from the ratios measured on the three 1080p clips, so they are indicative. Downloading from iCloud remains the longest phase anyway (§R4 of the specification).

## VideoToolbox PSNR ↔ VMAF calibration (6/12/2026)

The app cannot compute VMAF with Apple frameworks alone, so it measures luma PSNR by frame index. This calibration (`tools/calibrate_vt.py`, 10 s clips, VMAF at 1080p, results in `spike-output/calibration.json`) links the two metrics. % = size relative to the original.

| Clip | q for VMAF ≈ 93 | PSNR-Y at that point | PSNR 38 dB corresponds to | Size at q 0.58 |
|---|---|---|---|---|
| C: 1080p30 HEVC | ~0.53 | ~38.2 dB | VMAF ~92 | ~75 % |
| B: 1440p30 H.264 | ~0.50 | ~37.9 dB | VMAF ~93 | ~42 % |
| A: 1080p60 H.264 | ~0.62 | ~42.2 dB | **VMAF ~84** | ~24 % |
| HDR: 4K60 HLG | ~0.40 | 38.1 dB (1080p) / ~36.6 dB native | VMAF ~93 | — (0.45 = 87 %) |

Conclusions:

- **PSNR alone is not enough.** On B and C 38 dB ≈ VMAF 93, but on clip A (little detail, light noise) the same PSNR means VMAF ~84: PSNR stays high while fine texture is lost, which VMAF penalizes.
- **Rule adopted:** a quality floor per preset (`QualityStart.floor`) + a PSNR threshold (`QualityTarget`). The search starts from the floor and goes up only if PSNR is not enough; it never goes below.

| Preset | SDR floor | HDR floor | Mean / p5 PSNR threshold SDR | HDR |
|---|---|---|---|---|
| Maximum quality | 0.64 | 0.45 | 39.5 / 37.0 dB | 38.0 / 35.5 dB |
| Balanced | 0.58 | 0.40 | 38.0 / 35.5 dB | 36.5 / 34.0 dB |
| Savings | 0.52 | 0.35 | 36.5 / 34.0 dB | 35.0 / 32.5 dB |

  With *Balanced* every SDR calibration clip is at VMAF ≥ ~91 (A ~91, C ~96, B ~98) and HDR at 92.7.
- **Known limitation:** the script averages PSNR in dB and reports the minimum, while the app averages in MSE and uses the 5th percentile; for 4K the "native" PSNR is estimated, not measured by the script. The thresholds must be recomputed with the same aggregation as the app (Codex review, docs/phase1-codex-review.md). The quality floor makes the choice not very sensitive to this gap.
- The price is some space on "easy" videos (B and C could go down to ~0.50). An in-app metric closer to VMAF (e.g. SSIM or an estimate of detail loss with Accelerate) would allow a lower floor: to be evaluated after phase 1, on more clips.

## Sources

1. Apple Support, "Using HEIF or HEVC media on Apple devices": https://support.apple.com/en-us/HT207022 (= https://support.apple.com/116944)
2. WWDC17 session 511 "Working with HEIF and HEVC", transcript: https://nonstrict.eu/wwdcindex/wwdc2017/511/ (original session: https://developer.apple.com/videos/play/wwdc2017/511/). The transcript is third-party and the content is Apple's.
3. Apple Support, iPhone 15 Pro – Tech Specs: https://support.apple.com/en-us/111829
4. Apple Support, iPhone 15 – Tech Specs: https://support.apple.com/en-us/111831
5. Apple Newsroom, "Apple unveils iPhone 15 Pro and iPhone 15 Pro Max" (A17 Pro, AV1 decoder): https://www.apple.com/newsroom/2023/09/apple-unveils-iphone-15-pro-and-iphone-15-pro-max/
6. Apple Newsroom, "Apple unveils M3, M3 Pro, and M3 Max": https://www.apple.com/newsroom/2023/10/apple-unveils-m3-m3-pro-and-m3-max-the-most-advanced-chips-for-a-personal-computer/
7. Apple Newsroom, "Apple introduces M4 chip": https://www.apple.com/newsroom/2024/05/apple-introduces-m4-chip/
8. Apple Newsroom, "Apple debuts M5 Pro and M5 Max": https://www.apple.com/newsroom/2026/03/apple-debuts-m5-pro-and-m5-max-to-supercharge-the-most-demanding-pro-workflows/
9. Apple, iPhone 16 – Technical Specifications (regional page): https://www.apple.com/mt/iphone-16/specs/
10. WebKit, "WebKit Features in Safari 17.0" (JPEG XL, HEIC, AV1): https://webkit.org/blog/14445/
11. Apple, Safari 17.5 Release Notes: https://developer.apple.com/documentation/safari-release-notes/safari-17_5-release-notes
12. Apple Support, "Set up and use iCloud Photos": https://support.apple.com/en-us/108782
13. Apple Support, "Manage your iCloud storage": https://support.apple.com/en-us/108922
14. Apple Support, "File types that you can use in Shared Albums": https://support.apple.com/148676
15. Apple, "Incorporating HDR video with Dolby Vision into your apps" (PDF): https://developer.apple.com/av-foundation/Incorporating-HDR-video-with-Dolby-Vision-into-your-apps.pdf
16. Apple, TN3145 "HDR video metadata": https://developer.apple.com/documentation/technotes/tn3145-hdr-video-metadata
17. Apple, VideoToolbox "Compression Properties": https://developer.apple.com/documentation/videotoolbox/compression-properties
18. Apple, `kVTCompressionPropertyKey_Quality`: https://developer.apple.com/documentation/videotoolbox/kvtcompressionpropertykey_quality
19. Apple, `kVTCompressionPropertyKey_MultiPassStorage`: https://developer.apple.com/documentation/videotoolbox/kvtcompressionpropertykey_multipassstorage
20. Apple, `kVTCompressionPreset_ConsistentQuality` (iOS/macOS 27): https://developer.apple.com/documentation/videotoolbox/kvtcompressionpreset_consistentquality
21. Apple, `kVTCompressionPreset_HighQuality` (iOS/macOS 26): https://developer.apple.com/documentation/videotoolbox/kvtcompressionpreset_highquality
22. FFmpeg-devel, "Constant quality for H.264/265 encoding with VideoToolbox on M1" (2021): https://ffmpeg.org/pipermail/ffmpeg-devel/2021-January/274233.html
23. Vibhoothi, Zouein, Pitié, Kokaram, "Unravelling the Power of Single-Pass Look-Ahead in Modern Codecs for Optimized Transcoding Deployment", arXiv:2404.05321: https://arxiv.org/abs/2404.05321
24. Wieckowski et al., "A Complete End-To-End Open Source Toolchain for the Versatile Video Coding (VVC) Standard", arXiv:2107.13385: https://arxiv.org/abs/2107.13385
25. Wieckowski et al., "VVenC: An Open And Optimized VVC Encoder Implementation", IEEE ICMEW 2021 (abstract only): https://ieeexplore.ieee.org/document/9455944
26. SVT-AV1, Docs/Parameters.md: https://gitlab.com/AOMediaCodec/SVT-AV1/-/blob/master/Docs/Parameters.md
27. SVT-AV1, CHANGELOG.md: https://gitlab.com/AOMediaCodec/SVT-AV1/-/blob/master/CHANGELOG.md
28. x265, Command Line Options: https://x265.readthedocs.io/en/latest/cli.html
29. x265, Preset Options: https://x265.readthedocs.io/en/latest/presets.html
30. libjxl, README: https://github.com/libjxl/libjxl
31. WebKit, "WebKit Features in Safari 16.0" and "16.1" (AVIF): https://webkit.org/blog/13152/ and https://webkit.org/blog/13399/webkit-features-in-safari-16-1/
32. Apple, UTType JPEG XL (`public.jpeg-xl`): https://developer.apple.com/documentation/uniformtypeidentifiers/uttypejpegxl. Availability as reported by the search, not re-read on the page.
33. MacRumors, "iPhone 16 Pro Supports JPEG-XL Format" (secondary source): https://www.macrumors.com/2024/09/09/iphone-16-pro-supports-jpeg-xl-format/
34. Apple Support, "About Apple ProRAW": https://support.apple.com/en-us/119916
35. MacRumors, "iOS 27 Supports iPhone 11 and Newer" (secondary source): https://www.macrumors.com/2026/06/08/ios-27-supports-iphone-11-newer/
36. MacRumors, "Will My Mac Run macOS 27?" (secondary source): https://www.macrumors.com/2026/06/08/will-my-mac-run-macos-27/
37. Internal document: `docs/phase0-results.md` (measurements from the PhotoKit/VideoToolbox spike, 6 December 2026)
38. Apple Developer Forums, "Why is my video resource invalid for PHAssetChangeRequest…": https://developer.apple.com/forums/thread/696924
