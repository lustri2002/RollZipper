#!/usr/bin/env python3
"""Taratura VideoToolbox: per ogni valore di qualità misura dimensione, VMAF e PSNR (luma),
con fotogrammi allineati per indice. Serve a scegliere la soglia PSNR che l'app usa al posto
del VMAF (non disponibile nei framework Apple) — SPEC RF-9 / §7.2.

uso: python3 -I tools/calibrate_vt.py --refdir DIR --out results.json
     (DIR contiene coppie <nome>_ref.mkv (FFV1) e <nome>_clip.mov prodotte da bench_codecs.py)
"""
import argparse, glob, json, os, subprocess

def sh(cmd):
    return subprocess.run(cmd, check=True, capture_output=True, text=True)

def stream(path):
    out = json.loads(sh(["ffprobe", "-v", "error", "-print_format", "json", "-show_streams", path]).stdout)
    return next(s for s in out["streams"] if s["codec_type"] == "video")

def measure(dist, ref, scale):
    sc = f"scale={scale}:flags=bicubic," if scale else ""
    lav = (f"[0:v]{sc}format=yuv420p10le,settb=1/25,setpts=N[d];"
           f"[1:v]{sc}format=yuv420p10le,settb=1/25,setpts=N[r];"
           f"[d][r]libvmaf=n_threads=8:feature=name=psnr:log_fmt=json:log_path=/dev/stdout")
    r = subprocess.run(["ffmpeg", "-v", "error", "-i", dist, "-i", ref, "-lavfi", lav, "-f", "null", "-"],
                       capture_output=True, text=True, check=True)
    j = json.loads(r.stdout[r.stdout.index("{"):])
    pm = j["pooled_metrics"]
    psnr_frames = [f["metrics"]["psnr_y"] for f in j["frames"]]
    return dict(vmaf=round(pm["vmaf"]["mean"], 2), vmaf_min=round(pm["vmaf"]["min"], 2),
                psnr_y=round(pm["psnr_y"]["mean"], 2), psnr_y_min=round(min(psnr_frames), 2))

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--refdir", required=True); ap.add_argument("--out", required=True)
    a = ap.parse_args()
    rows = []
    for ref in sorted(glob.glob(os.path.join(a.refdir, "*_ref.mkv"))):
        name = os.path.basename(ref)[:-8]
        clip = os.path.join(a.refdir, f"{name}_clip.mov")
        v = stream(ref); clip_size = os.path.getsize(clip)
        ten = "10" in v["pix_fmt"]
        short = min(int(v["width"]), int(v["height"]))
        scale = "1080:-2" if short >= 2000 else None
        qs = (25, 30, 35, 40, 45) if ten else (40, 45, 50, 55, 60, 65, 70)
        pix = ["-pix_fmt", "p010le", "-profile:v", "main10"] if ten else ["-pix_fmt", "nv12"]
        color = ["-color_primaries", v.get("color_primaries", "bt709"), "-color_trc", v.get("color_transfer", "bt709"),
                 "-colorspace", v.get("color_space", "bt709")]
        print(f"== {name} {v['width']}x{v['height']} {v['pix_fmt']} {v.get('color_transfer')}", flush=True)
        for q in qs:
            outp = os.path.join(a.refdir, f"{name}__cal_q{q}.mp4")
            sh(["ffmpeg", "-y", "-v", "error", "-i", ref, "-c:v", "hevc_videotoolbox", "-q:v", str(q), "-tag:v", "hvc1",
                *pix, *color, "-fps_mode", "passthrough", outp])
            m = measure(outp, ref, scale)
            row = dict(source=name, hdr=ten, q=q, size_pct=round(os.path.getsize(outp) / clip_size * 100, 1), **m)
            rows.append(row)
            print(f"  q={q:3d}  {row['size_pct']:6.1f}%  VMAF {m['vmaf']:6.2f} (min {m['vmaf_min']:6.2f})  "
                  f"PSNR-Y {m['psnr_y']:6.2f} (min {m['psnr_y_min']:6.2f})", flush=True)
            json.dump(rows, open(a.out, "w"), indent=1)

if __name__ == "__main__":
    main()
