#!/usr/bin/env python3
"""Confronto completo dei metadati tra originali e copie compresse, con exiftool (brew install exiftool).

Indipendente dall'app: legge ogni campo che exiftool trova nei due file e segnala quelli mancanti nella copia,
diversi o aggiunti. Le differenze attese dalla ricompressione (codec, bitrate, dimensione...) sono elencate
a parte. I valori non si stampano se non con --valori (possono contenere luoghi e date).

Uso:
  tools/confronta-metadati.py ORIGINALE COPIA            una coppia di file
  tools/confronta-metadati.py --registro                  tutte le copie verificate del registro dell'app,
                                                          lette (in sola lettura) dalla libreria di Foto
Opzioni: --libreria PERCORSO (default ~/Pictures/Photos Library.photoslibrary), --valori, --tutti (anche attese)
Esce con codice 1 se trova differenze inattese.
"""
import argparse, json, os, re, subprocess, sys
from collections import Counter
from pathlib import Path

# Campi che cambiano per forza con la ricompressione o con la scrittura di un file nuovo.
ATTESE = [
    r"^(System|File|ExifTool):",                  # file system, tipo rilevato, versione di exiftool
    r":(CompressorID|CompressorName|CompressorVersion|VendorID|SourceImageWidth|SourceImageHeight)$",
    r":(AvgBitrate|MediaDataSize|MediaDataOffset|MovieDataSize|MovieDataOffset)$",
    r":(TemporalQuality|SpatialQuality|EncoderSettings|Encoder)$",
    r":(HandlerVendorID|HandlerDescription|HandlerClass|GenMediaVersion|GenFlags|GenGraphicsMode|GenOpColor|GenBalance)$",
    r":(NextTrackID|PreviewTime|PreviewDuration|PosterTime|SelectionTime|SelectionDuration|CurrentTime)$",
    r":(MajorBrand|MinorVersion|CompatibleBrands)$",   # ftyp scritto da AVAssetWriter
    r":(PreferredRate|PreferredVolume|TimeScale|MediaTimeScale)$",
    r":(OtherFormat|PurchaseFileFormat|ChapterList)$",
    r"^Composite:(AvgBitrate|ImageSize|Megapixels)$",
    # derivati dal numero di campioni nel media: cambiano se l'originale ha fotogrammi di pre-roll mai mostrati,
    # che la copia non conserva. Durata mostrata (TrackDuration) e fotogrammi visibili restano confrontati.
    r":(MediaDuration|VideoFrameRate)$",
    # suggerimenti di composizione del vmhd e dimensioni d'apertura ("tapt") che AVAssetWriter scrive sempre
    r":(GraphicsMode|OpColor|CleanApertureDimensions|EncodedPixelsDimensions|ProductionApertureDimensions)$",
    r"^QuickTime:HandlerType$",   # handler del blocco metadati "mdta" scritto dalla copia
    # canali dichiarati nell'intestazione del campione: AVAssetWriter scrive quelli reali del flusso (l'audio
    # è copiato senza ricodifica); l'originale a volte dichiara 2 per un audio mono
    r":AudioChannels$",
    r":(Com)?OsxphotocompressorSource$",   # marcatore dell'app nella copia
]
# Campi numerici confrontati con tolleranza (secondi o fotogrammi al secondo).
TOLLERANZA = {r":(Duration|TrackDuration)$": 0.05}

ATTESE_RE = [re.compile(p) for p in ATTESE]
TOLL_RE = [(re.compile(p), t) for p, t in TOLLERANZA.items()]


def leggi(percorsi):
    out = subprocess.run(["exiftool", "-j", "-a", "-G1", "-n", "-s", "-api", "LargeFileSupport=1", *map(str, percorsi)],
                         capture_output=True, text=True)
    if out.returncode not in (0, 1) or not out.stdout.strip():
        raise SystemExit("exiftool non ha letto i file: " + out.stderr.strip())
    return {Path(r.pop("SourceFile")).resolve(): r for r in json.loads(out.stdout)}


def uguali(campo, a, b):
    for rx, t in TOLL_RE:
        if rx.search(campo):
            try:
                return abs(float(a) - float(b)) <= t
            except (TypeError, ValueError):
                break
    return a == b


def equivalenti(k, o, c):
    """Differenze di forma con lo stesso significato."""
    gruppo = k.split(":")[0]
    # colore "nclx" con range video (0) = "nclc", dove il range video è il predefinito
    if k == gruppo + ":ColorProfiles" and {o.get(k), c.get(k)} == {"nclx", "nclc"}:
        return o.get(gruppo + ":VideoFullRangeFlag", 0) == 0 and c.get(gruppo + ":VideoFullRangeFlag", 0) == 0
    if k == gruppo + ":VideoFullRangeFlag":
        return o.get(k, 0) == 0 and c.get(k, 0) == 0
    return False


def confronta(o, c):
    mancanti, diversi, aggiunti, attese = [], [], [], []
    for k in sorted(set(o) | set(c)):
        atteso = any(rx.search(k) for rx in ATTESE_RE) or equivalenti(k, o, c)
        if k in o and k in c and uguali(k, o[k], c[k]):
            continue
        if atteso:
            attese.append(k)
        elif k not in c:
            mancanti.append(k)
        elif k not in o:
            aggiunti.append(k)
        else:
            diversi.append(k)
    return mancanti, diversi, aggiunti, attese


def file_in_libreria(libreria, local_id):
    uuid = local_id.split("/")[0]
    cartella = libreria / "originals" / uuid[0]
    trovati = sorted(cartella.glob(uuid + ".*")) if cartella.is_dir() else []
    # i componenti aggiuntivi (es. _3 della Live Photo) non sono la risorsa video principale
    return trovati[0] if trovati else None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("file", nargs="*")
    ap.add_argument("--registro", action="store_true")
    ap.add_argument("--libreria", default=str(Path.home() / "Pictures/Photos Library.photoslibrary"))
    ap.add_argument("--valori", action="store_true")
    ap.add_argument("--tutti", action="store_true")
    a = ap.parse_args()

    coppie = []   # (nome, originale, copia)
    if a.registro:
        reg = Path.home() / "Library/Application Support/OSxPhotoCompressor/jobs.json"
        lib = Path(a.libreria)
        for j in json.loads(reg.read_text()):
            if j.get("state") not in ("verified", "originalDeleted") or not j.get("newId"):
                continue
            o, c = file_in_libreria(lib, j["originalId"]), file_in_libreria(lib, j["newId"])
            if not o or not c:
                print(f"- {j['filename']}: {'originale' if not o else 'copia'} non scaricato in locale, saltato")
                continue
            coppie.append((j["filename"] + f" (formato copia {j.get('copyVersion', 1)})", o, c))
    elif len(a.file) == 2:
        coppie.append((Path(a.file[0]).name, Path(a.file[0]), Path(a.file[1])))
    else:
        ap.error("servono due file oppure --registro")
    if not coppie:
        print("Nessuna coppia da confrontare.")
        return 0

    dati = leggi([p for _, o, c in coppie for p in (o, c)])
    totale = Counter()
    problemi = 0
    for nome, o, c in coppie:
        mo, dv, ag, at = confronta(dati[o.resolve()], dati[c.resolve()])
        stato = "OK" if not (mo or dv) else "DIFFERENZE"
        problemi += bool(mo or dv)
        print(f"\n== {nome}: {stato}  (mancanti {len(mo)}, diversi {len(dv)}, aggiunti {len(ag)}, attese {len(at)})")
        for titolo, lista in (("mancanti nella copia", mo), ("diversi", dv), ("aggiunti nella copia", ag)) + ((("attese", at),) if a.tutti else ()):
            for k in lista:
                totale[(titolo, k)] += 1
                riga = f"   {titolo}: {k}"
                if a.valori:
                    riga += f"   {dati[o.resolve()].get(k, '—')!r} → {dati[c.resolve()].get(k, '—')!r}"
                print(riga)
    print(f"\nCoppie: {len(coppie)}, con differenze inattese: {problemi}")
    if totale:
        print("Campi più frequenti:")
        for (titolo, k), n in totale.most_common(25):
            print(f"  {n:4d}  {titolo}: {k}")
    return 1 if problemi else 0


if __name__ == "__main__":
    sys.exit(main())
