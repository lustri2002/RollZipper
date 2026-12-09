#!/usr/bin/env python3
"""Re-compresses a video to HEVC keeping metadata (date, GPS, make/model).
usage: compress.py ORIG OUTDIR  -> prints JSON with the outcome
"""
import json, os, subprocess, sys

orig, outdir = sys.argv[1], sys.argv[2]
name = sys.argv[3] if len(sys.argv) > 3 else os.path.basename(orig)  # original name (e.g. IMG_1234.MOV)
probe = json.loads(subprocess.check_output(
    ["ffprobe", "-v", "error", "-print_format", "json", "-show_streams", "-show_format", orig]))
v = next(s for s in probe["streams"] if s["codec_type"] == "video")
dur = float(probe["format"]["duration"])
size = os.path.getsize(orig)
w, h = int(v["width"]), int(v["height"])
num, den = map(int, v.get("avg_frame_rate", "30/1").split("/"))
fps = num / den if den else 30
short = min(w, h)
base = 18 if short >= 2000 else 6.5 if short >= 1000 else 3.5 if short >= 700 else 1.8  # Mbps @30fps
target = base * (1.4 if fps > 45 else 1.0)
cur = size * 8 / dur / 1e6
res = {"orig": orig, "size_mb": round(size / 1e6, 1), "cur_mbps": round(cur, 1),
       "target_mbps": round(target, 1), "w": w, "h": h, "fps": round(fps, 2), "pix_fmt": v.get("pix_fmt")}
if cur <= target * 1.25:
    res["status"] = "skip_already_small"; print(json.dumps(res)); sys.exit(0)

os.makedirs(outdir, exist_ok=True)
out = os.path.join(outdir, os.path.splitext(name)[0] + ".MOV")
ten_bit = "10" in (v.get("pix_fmt") or "")
cmd = ["ffmpeg", "-y", "-v", "error", "-i", orig, "-map", "0:v:0", "-map", "0:a?",
       "-c:v", "hevc_videotoolbox", "-b:v", f"{target}M", "-maxrate", f"{target*2}M",
       "-tag:v", "hvc1", "-c:a", "copy", "-map_metadata", "0", "-fps_mode", "passthrough", "-copyts",
       "-movflags", "+faststart+use_metadata_tags"]
cmd += ["-profile:v", "main10", "-pix_fmt", "p010le"] if ten_bit else ["-profile:v", "main", "-pix_fmt", "nv12"]
subprocess.check_call(cmd + [out])
# copies every QuickTime/Keys metadata (date with time zone, GPS, make/model) from the original
subprocess.check_call(["exiftool", "-q", "-overwrite_original", "-tagsFromFile", orig,
                       "-all:all", "-Keys:all", "-UserData:all", out])
st = os.stat(orig); os.utime(out, (st.st_atime, st.st_mtime))
new = os.path.getsize(out)
res.update(status="ok", out=out, new_mb=round(new / 1e6, 1), ratio=round(new / size, 3))
print(json.dumps(res))
