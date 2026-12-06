#!/usr/bin/env python3
"""Benchmark codec su spezzoni dei video di prova: dimensione, tempo di encoding, VMAF.

uso: python3 -I tools/bench_codecs.py SORGENTE1 [SORGENTE2 ...] --out DIR [--seconds 10]

Per ogni sorgente:
  1. estrae i primi N secondi (stream copy, solo video) = riferimento;
  2. codifica il riferimento con ogni configurazione;
  3. misura VMAF confrontando fotogramma per fotogramma (stesso ordine, nessun seek),
     riscalando a 1080p (lato corto) per i 4K, come da prassi VMAF.
Scrive results.json e stampa una tabella.
"""
import argparse, json, os, subprocess, time

def sh(cmd, **kw):
    return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw)

def probe(path):
    out = json.loads(sh(["ffprobe", "-v", "error", "-print_format", "json", "-show_streams", "-show_format", path]).stdout)
    v = next(s for s in out["streams"] if s["codec_type"] == "video")
    return v, float(out["format"]["duration"])

def configs(v):
    ten = "10" in v.get("pix_fmt", "")
    vt_pix = ["-pix_fmt", "p010le", "-profile:v", "main10"] if ten else ["-pix_fmt", "nv12"]
    sw_pix = ["-pix_fmt", "yuv420p10le"] if ten else ["-pix_fmt", "yuv420p"]
    w, h = int(v["width"]), int(v["height"]); short = min(w, h)
    num, den = map(int, v["avg_frame_rate"].split("/")); fps = num / den
    base = 18 if short >= 2000 else 6.5 if short >= 1000 else 3.5
    br = base * (1.4 if fps > 45 else 1.0)
    keep_color = ["-color_primaries", v.get("color_primaries", "bt709"), "-color_trc", v.get("color_transfer", "bt709"),
                  "-colorspace", v.get("color_space", "bt709")]
    c = {}
    c[f"VT HEVC {br:.1f}Mbps (attuale)"] = ["-c:v", "hevc_videotoolbox", "-b:v", f"{br}M", "-tag:v", "hvc1", *vt_pix]
    for q in (25, 35, 45, 55):
        c[f"VT HEVC q={q}"] = ["-c:v", "hevc_videotoolbox", "-q:v", str(q), "-tag:v", "hvc1", *vt_pix]
    for crf in (22, 25, 28):
        c[f"x265 medium crf={crf}"] = ["-c:v", "libx265", "-preset", "medium", "-crf", str(crf), "-tag:v", "hvc1",
                                       "-x265-params", "log-level=error", *sw_pix]
    for crf in (30, 36, 42):
        c[f"SVT-AV1 p6 crf={crf}"] = ["-c:v", "libsvtav1", "-preset", "6", "-crf", str(crf), *sw_pix]
    return {k: v_ + keep_color for k, v_ in c.items()}

def vmaf(dist, ref, scale):
    sc = f"scale={scale}:flags=bicubic," if scale else ""
    lav = (f"[0:v]{sc}format=yuv420p10le,settb=1/25,setpts=N[d];"
           f"[1:v]{sc}format=yuv420p10le,settb=1/25,setpts=N[r];"
           f"[d][r]libvmaf=n_threads=8:log_fmt=json:log_path=/dev/stdout")
    r = subprocess.run(["ffmpeg", "-v", "error", "-i", dist, "-i", ref, "-lavfi", lav, "-f", "null", "-"],
                       capture_output=True, text=True, check=True)
    j = json.loads(r.stdout[r.stdout.index("{"):])
    p = j["pooled_metrics"]["vmaf"]
    return round(p["mean"], 2), round(p.get("harmonic_mean", p["mean"]), 2), round(p["min"], 2)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sources", nargs="+"); ap.add_argument("--out", required=True)
    ap.add_argument("--seconds", type=float, default=10)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    results = []
    for src in a.sources:
        name = os.path.splitext(os.path.basename(src))[0]
        # riferimento SENZA perdite (FFV1): decodifica unica, rotazione applicata, fotogrammi in sequenza.
        # Lo spezzone in copia diretta (stessi bit dell'originale) serve solo per la dimensione/bitrate di partenza.
        clip = os.path.join(a.out, f"{name}_clip.mov")
        sh(["ffmpeg", "-y", "-v", "error", "-i", src, "-map", "0:v:0", "-c", "copy", "-t", str(a.seconds), clip])
        ref = os.path.join(a.out, f"{name}_ref.mkv")
        if not os.path.exists(ref):
            sh(["ffmpeg", "-y", "-v", "error", "-i", src, "-map", "0:v:0", "-t", str(a.seconds), "-fps_mode", "passthrough",
                "-c:v", "ffv1", "-level", "3", "-threads", "8", ref])
        v, _ = probe(src)
        _, dur = probe(clip)
        ref_size = os.path.getsize(clip)
        short = min(int(v["width"]), int(v["height"]))
        rot_portrait = True  # i video iPhone sono ruotati: dopo autorotate il lato corto è la larghezza
        scale = "1080:-2" if short >= 2000 else None
        label = f"{name} {v['width']}x{v['height']} {v['codec_name']} {v.get('pix_fmt')} {v.get('color_transfer')}"
        print(f"\n== {label}  rif {ref_size/1e6:.1f} MB / {dur:.1f}s = {ref_size*8/dur/1e6:.1f} Mbps", flush=True)
        for cname, args in configs(v).items():
            outp = os.path.join(a.out, f"{name}__{cname.replace(' ', '_').replace('=', '').replace('(', '').replace(')', '').replace('.', '_')}.mp4")
            t0 = time.time()
            sh(["ffmpeg", "-y", "-v", "error", "-i", ref, "-map", "0:v:0", *args, "-fps_mode", "passthrough", outp])
            et = time.time() - t0
            size = os.path.getsize(outp)
            vm = vmaf(outp, ref, scale)
            nd = int(sh(["ffprobe", "-v", "error", "-count_packets", "-select_streams", "v:0", "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", outp]).stdout)
            nr = int(sh(["ffprobe", "-v", "error", "-count_packets", "-select_streams", "v:0", "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", ref]).stdout)
            assert nd == nr, f"fotogrammi diversi: {nd} vs {nr}"
            row = dict(source=label, config=cname, mb=round(size / 1e6, 2), ratio=round(size / ref_size, 3),
                       mbps=round(size * 8 / dur / 1e6, 2), encode_s=round(et, 1), speed_x=round(dur / et, 2),
                       vmaf_mean=vm[0], vmaf_hmean=vm[1], vmaf_min=vm[2])
            results.append(row)
            print(f"  {cname:28} {row['mb']:7.2f} MB  {row['ratio']*100:5.1f}%  {row['mbps']:5.2f} Mbps  "
                  f"enc {row['encode_s']:6.1f}s ({row['speed_x']:.2f}x)  VMAF {vm[0]:.2f} (min {vm[2]:.1f})", flush=True)
            with open(os.path.join(a.out, "results.json"), "w") as f:
                json.dump(results, f, indent=1)

if __name__ == "__main__":
    main()
