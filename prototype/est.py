import json,sys
d=[x for x in json.load(open(sys.argv[1])) if x['ismovie'] and not x.get('intrash')]
GB=1024**3
def target(x):
    e=x.get('exif_info') or {}; h=min(x['original_width'] or 0,x['original_height'] or 0); f=e.get('fps') or 30
    base=18 if h>=2000 else 6 if h>=1000 else 3 if h>=700 else 1.5
    return base*(1.35 if f>45 else 1)  # Mbps
cur=new=0; n=0; nodur=0; slim=0
for x in d:
    e=x.get('exif_info') or {}; dur=e.get('duration'); sz=x['original_filesize'] or 0
    if not dur: nodur+=1; dur=None
    if dur:
        br=sz*8/dur/1e6; t=target(x)
        if br>t*1.25: cur+=sz; new+=t*1e6*dur/8; n+=1
        else: slim+=1
print(f"compressible videos: {n}, from {cur/GB:.1f} GB to {new/GB:.1f} GB (saving {(cur-new)/GB:.1f} GB); already light: {slim}; without known duration: {nodur}")
