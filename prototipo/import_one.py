"""Importa in Foto un video ricompresso e gli riapplica i metadati dell'originale.
uso: python import_one.py ALL_JSON UUID_ORIGINALE FILE_NUOVO [ALBUM_EXTRA]
Stampa una riga JSON con il nuovo uuid e l'esito delle verifiche. NON elimina nulla.
"""
import json, subprocess, sys, os
from datetime import datetime
import photoscript

all_json, uuid, path = sys.argv[1:4]
extra_album = sys.argv[4] if len(sys.argv) > 4 else None
orig = next(x for x in json.load(open(all_json)) if x["uuid"] == uuid)
lib = photoscript.PhotosLibrary()

new = lib.import_photos([path], skip_duplicate_check=True)
assert len(new) == 1, f"import ha restituito {len(new)} elementi"
p = new[0]

if orig.get("favorite"): p.favorite = True
if orig.get("title"): p.title = orig["title"]
if orig.get("description"): p.description = orig["description"]
if orig.get("keywords"): p.keywords = orig["keywords"]

albums_done, albums_missing = [], []
for name in orig.get("albums") or []:
    a = lib.album(name)
    if a: a.add([p]); albums_done.append(name)
    else: albums_missing.append(name)
if extra_album:
    a = lib.album(extra_album) or lib.create_album(extra_album)
    a.add([p])

# --- verifiche: data di ripresa e posizione devono coincidere con l'originale
want_date = datetime.fromisoformat(orig["date"]).astimezone().replace(tzinfo=None)
got_date = p.date
date_ok = abs((got_date - want_date).total_seconds()) <= 2
loc_ok = True
if orig.get("latitude") is not None:
    lat, lon = p.location
    loc_ok = lat is not None and abs(lat - orig["latitude"]) < 1e-3 and abs(lon - orig["longitude"]) < 1e-3
    if not loc_ok:  # riapplica dall'originale
        p.location = (orig["latitude"], orig["longitude"]); loc_ok = "fixed"
# fuso orario e ora locale identici all'originale (stesso istante, stessa ora mostrata)
d = datetime.fromisoformat(orig["date"]); off = int(orig.get("tzoffset") or 0)
tz = ("+" if off >= 0 else "-") + f"{abs(off)//3600:02d}{abs(off)%3600//60:02d}"
osx = os.path.expanduser("~/.local/bin/osxphotos")
subprocess.run([osx, "timewarp", "--uuid", p.uuid, "--timezone", tz, "--force", "--plain"], check=True, capture_output=True)
subprocess.run([osx, "timewarp", "--uuid", p.uuid, "--date", d.strftime("%Y-%m-%d"), "--time", d.strftime("%H:%M:%S"), "--force", "--plain"], check=True, capture_output=True)

print(json.dumps({"old_uuid": uuid, "new_uuid": p.uuid, "file": path,
                  "date_orig": orig["date"], "date_new": str(got_date), "date_ok": date_ok,
                  "loc_orig": [orig.get("latitude"), orig.get("longitude")], "loc_new": list(p.location), "loc_ok": loc_ok,
                  "favorite": p.favorite, "albums": albums_done, "albums_missing": albums_missing}))
