#!/usr/bin/env python3
"""Full metadata comparison between originals and compressed copies, with exiftool (brew install exiftool).

Independent of the app: it reads every field exiftool finds in the two files and reports those missing from the
copy, different or added. Differences expected from re-compression (codec, bitrate, size...) are listed
separately. Values are printed only with --values (they may contain places and dates).

Usage:
  tools/compare-metadata.py ORIGINAL COPY              one pair of files
  tools/compare-metadata.py --registry                  every verified copy in the app's registry,
                                                          read (read-only) from the Photos library,
                                                          and those of the last local test run (test folder)
Options: --library PATH (default ~/Pictures/Photos Library.photoslibrary), --values, --all (expected ones too)
Exits with code 1 if it finds unexpected differences.
"""
import argparse, json, os, re, subprocess, sys
from collections import Counter
from pathlib import Path

# Fields that necessarily change with re-compression or with writing a new file.
EXPECTED = [
    r"^(System|File|ExifTool):",                  # file system, detected type, exiftool version
    r":(CompressorID|CompressorName|CompressorVersion|VendorID|SourceImageWidth|SourceImageHeight)$",
    r":(AvgBitrate|MediaDataSize|MediaDataOffset|MovieDataSize|MovieDataOffset)$",
    r":(TemporalQuality|SpatialQuality|EncoderSettings|Encoder)$",
    r":(HandlerVendorID|HandlerDescription|HandlerClass|GenMediaVersion|GenFlags|GenGraphicsMode|GenOpColor|GenBalance)$",
    r":(NextTrackID|PreviewTime|PreviewDuration|PosterTime|SelectionTime|SelectionDuration|CurrentTime)$",
    r":(MajorBrand|MinorVersion|CompatibleBrands)$",   # ftyp written by AVAssetWriter
    r":(PreferredRate|PreferredVolume|TimeScale|MediaTimeScale)$",
    r":(OtherFormat|PurchaseFileFormat|ChapterList)$",
    r"^Composite:(AvgBitrate|ImageSize|Megapixels)$",
    # derived from the number of samples in the media: they change if the original has pre-roll frames never
    # shown, which the copy does not keep. Displayed duration (TrackDuration) and visible frames are still compared.
    r":(MediaDuration|VideoFrameRate)$",
    # vmhd composition hints and aperture dimensions ("tapt") that AVAssetWriter always writes
    r":(GraphicsMode|OpColor|CleanApertureDimensions|EncodedPixelsDimensions|ProductionApertureDimensions)$",
    r"^QuickTime:HandlerType$",   # handler of the "mdta" metadata block written by the copy
    # channels declared in the sample header: AVAssetWriter writes the stream's real ones (the audio
    # is copied without re-encoding); the original sometimes declares 2 for mono audio
    r":AudioChannels$",
    r":(Com)?(Rollzipper|Osxphotocompressor)Source$",   # the app's marker in the copy (also under the old name)
    r":TrackID$",   # numbering: the copy writes the video first (tracks are compared by type)
    # volume of a video track: no effect (it has no sound); some apps (WhatsApp) write 100 %,
    # AVAssetWriter 0 as QuickTime prescribes. The volume of audio tracks is still compared.
    r"^Track\[vide\d+\]:TrackVolume$",
]
# Numeric fields compared with a tolerance (seconds or frames per second).
TOLERANCE = {r":(Duration|TrackDuration)$": 0.05}

EXPECTED_RE = [re.compile(p) for p in EXPECTED]
TOL_RE = [(re.compile(p), t) for p, t in TOLERANCE.items()]


def read(paths):
    out = subprocess.run(["exiftool", "-j", "-a", "-G1", "-n", "-s", "-api", "LargeFileSupport=1", *map(str, paths)],
                         capture_output=True, text=True)
    if out.returncode not in (0, 1) or not out.stdout.strip():
        raise SystemExit("exiftool could not read the files: " + out.stderr.strip())
    return {Path(r.pop("SourceFile")).resolve(): by_type(r) for r in json.loads(out.stdout)}


def by_type(r):
    """Track1, Track2… → Track[vide1], Track[soun1]…: tracks are compared by type and position among those
    of the same type, not by number (an .mp4 with the audio first becomes a copy with the video first)."""
    names, seen = {}, Counter()
    for n in sorted({k.split(":")[0] for k in r if re.match(r"Track\d+:", k)}, key=lambda g: int(g[5:])):
        h = r.get(n + ":HandlerType", "?")
        # in a .mov every track also has the data handler ("alis"), and exiftool sometimes reports that one:
        # the type is derived from the track's fields
        if h in ("alis", "url "):
            h = "soun" if n + ":AudioFormat" in r else "vide" if n + ":CompressorID" in r else h
        seen[h] += 1
        names[n] = f"Track[{h}{seen[h]}]"
    return {(names[k.split(":")[0]] + k[k.index(":"):] if k.split(":")[0] in names else k): v for k, v in r.items()}


def equal(field, a, b):
    for rx, t in TOL_RE:
        if rx.search(field):
            try:
                return abs(float(a) - float(b)) <= t
            except (TypeError, ValueError):
                break
    return a == b


def equivalent(k, o, c):
    """Differences in form with the same meaning."""
    group = k.split(":")[0]
    # "nclx" colour in the original, "nclc" in the .mov copy: primaries, transfer and matrix are still compared.
    # "nclc" has no range field: for a full range video the range is in the HEVC stream, which exiftool does not
    # read; the app checks it on the decoded format (fullRange) and rejects the copy if it changes.
    if k == group + ":ColorProfiles" and {o.get(k), c.get(k)} == {"nclx", "nclc"}:
        return True
    if k == group + ":VideoFullRangeFlag" and c.get(group + ":ColorProfiles") == "nclc" and k not in c:
        return True
    # data handler reported instead of the track's, in one of the two files (the type is in the group name)
    if k == group + ":HandlerType":
        data = ("alis", "url ")
        if (c.get(k) in data and group.startswith(f"Track[{o.get(k)}")) or (o.get(k) in data and group.startswith(f"Track[{c.get(k)}")):
            return True
    # clean aperture covering the whole frame (some files declare a wider one, e.g. 607 on 606):
    # same as none, players show the whole picture; the copy does not write it
    if re.fullmatch(re.escape(group) + r":CleanAperture(Width|Height|OffsetX|OffsetY)", k) and k not in c:
        try:
            if (float(o[group + ":CleanApertureWidth"]) >= float(o[group + ":ImageWidth"])
                    and float(o[group + ":CleanApertureHeight"]) >= float(o[group + ":ImageHeight"])
                    and float(o.get(group + ":CleanApertureOffsetX", 0)) == 0
                    and float(o.get(group + ":CleanApertureOffsetY", 0)) == 0):
                return True
        except (KeyError, TypeError, ValueError):
            pass
    return False


def compare(o, c):
    missing, different, added, expected = [], [], [], []
    for k in sorted(set(o) | set(c)):
        is_expected = any(rx.search(k) for rx in EXPECTED_RE) or equivalent(k, o, c)
        if k in o and k in c and equal(k, o[k], c[k]):
            continue
        if is_expected:
            expected.append(k)
        elif k not in c:
            missing.append(k)
        elif k not in o:
            added.append(k)
        else:
            different.append(k)
    return missing, different, added, expected


def file_in_library(library, local_id):
    uuid = local_id.split("/")[0]
    folder = library / "originals" / uuid[0]
    found = sorted(folder.glob(uuid + ".*")) if folder.is_dir() else []
    # extra components (e.g. a Live Photo's _3) are not the main video resource
    return found[0] if found else None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("file", nargs="*")
    ap.add_argument("--registry", action="store_true")
    ap.add_argument("--library", default=str(Path.home() / "Pictures/Photos Library.photoslibrary"))
    ap.add_argument("--values", action="store_true")
    ap.add_argument("--all", action="store_true")
    a = ap.parse_args()

    pairs = []   # (name, original, copy)
    if a.registry:
        reg = Path.home() / "Library/Application Support/RollZipper/jobs.json"
        if not reg.exists():   # the app has not been opened since the rename (it was OSxPhotoCompressor)
            reg = Path.home() / "Library/Application Support/OSxPhotoCompressor/jobs.json"
        lib = Path(a.library)
        for j in json.loads(reg.read_text()):
            if j.get("state") == "checkedLocally":   # local test run: both files are in the test folder
                o, c = Path(j.get("localOriginalPath") or "-"), Path(j.get("localCopyPath") or "-")
                if o.is_file() and c.is_file():
                    pairs.append((j["filename"] + f" (local test, copy format {j.get('copyVersion', 1)})", o, c))
                continue
            if j.get("state") not in ("verified", "originalDeleted") or not j.get("newId"):
                continue
            o, c = file_in_library(lib, j["originalId"]), file_in_library(lib, j["newId"])
            if not o or not c:
                print(f"- {j['filename']}: {'original' if not o else 'copy'} not downloaded locally, skipped")
                continue
            pairs.append((j["filename"] + f" (copy format {j.get('copyVersion', 1)})", o, c))
    elif len(a.file) == 2:
        pairs.append((Path(a.file[0]).name, Path(a.file[0]), Path(a.file[1])))
    else:
        ap.error("two files or --registry are required")
    if not pairs:
        print("No pairs to compare.")
        return 0

    data = read([p for _, o, c in pairs for p in (o, c)])
    total = Counter()
    problems = 0
    for name, o, c in pairs:
        mo, dv, ad, ex = compare(data[o.resolve()], data[c.resolve()])
        state = "OK" if not (mo or dv) else "DIFFERENCES"
        problems += bool(mo or dv)
        print(f"\n== {name}: {state}  (missing {len(mo)}, different {len(dv)}, added {len(ad)}, expected {len(ex)})")
        for title, items in (("missing from the copy", mo), ("different", dv), ("added in the copy", ad)) + ((("expected", ex),) if a.all else ()):
            for k in items:
                total[(title, k)] += 1
                line = f"   {title}: {k}"
                if a.values:
                    line += f"   {data[o.resolve()].get(k, '—')!r} → {data[c.resolve()].get(k, '—')!r}"
                print(line)
    print(f"\nPairs: {len(pairs)}, with unexpected differences: {problems}")
    if total:
        print("Most frequent fields:")
        for (title, k), n in total.most_common(25):
            print(f"  {n:4d}  {title}: {k}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
