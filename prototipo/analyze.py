import json,sys,collections
d=[x for x in json.load(open(sys.argv[1])) if not x.get('intrash')]
GB=1024**3
def s(xs): return sum(x.get('original_filesize') or 0 for x in xs)
vid=[x for x in d if x['ismovie']]; ph=[x for x in d if x['isphoto']]
print(f"elementi {len(d)} | foto {len(ph)} {s(ph)/GB:.1f} GB | video {len(vid)} {s(vid)/GB:.1f} GB")
print("video locali (non solo iCloud):",sum(1 for x in vid if x['path']), "| shared library:",sum(1 for x in d if x.get('shared_library')))
print("video con GPS:",sum(1 for x in vid if x['latitude'] is not None),"| editati:",sum(1 for x in vid if x['hasadjustments']),"| slowmo:",sum(1 for x in vid if x['slow_mo']),"| timelapse:",sum(1 for x in vid if x['time_lapse']))
ex=lambda x:(x.get('exif_info') or {})
codec=collections.Counter(ex(x).get('codec') for x in vid); print("codec video:",codec.most_common(8))
res=collections.Counter(); 
for x in vid:
    h=min(x['original_width'] or 0,x['original_height'] or 0)
    res['4K' if h>=2000 else '1080p' if h>=1000 else '720p' if h>=700 else '<720p']+=x['original_filesize'] or 0
print("GB per risoluzione:",{k:round(v/GB,1) for k,v in res.items()})
fps=collections.Counter()
for x in vid: fps[round(ex(x).get('fps') or 0)]+=x['original_filesize'] or 0
print("GB per fps:",{k:round(v/GB,1) for k,v in fps.most_common(6)})
bk=[(0,100e6),(100e6,500e6),(500e6,1e9),(1e9,1e12)]
for a,b in bk:
    xs=[x for x in vid if a<=(x['original_filesize'] or 0)<b]; print(f"video {a/1e6:.0f}-{b/1e6:.0f}MB: {len(xs)} → {s(xs)/GB:.1f} GB")
print("anni (video GB):",sorted({y:round(v/GB,1) for y,v in collections.Counter({}).items()}.items()))
yr=collections.Counter()
for x in vid: yr[x['date'][:4]]+=x['original_filesize'] or 0
print({k:round(v/GB,1) for k,v in sorted(yr.items())})
print("TOP 15 video:")
for x in sorted(vid,key=lambda x:-(x['original_filesize'] or 0))[:15]:
    e=ex(x); print(f"  {x['original_filesize']/GB:5.2f} GB  {x['date'][:10]}  {x['original_width']}x{x['original_height']} {e.get('codec')} {e.get('fps')}fps {e.get('duration') and round(e['duration'])}s  {x['original_filename']}")
phc=collections.Counter(x['uti_original'] for x in ph); print("formati foto:",[(k,c,round(s([y for y in ph if y['uti_original']==k])/GB,1)) for k,c in phc.most_common(6)])
