# Fase 0: risultati delle verifiche tecniche

**Data:** 6 dicembre 2026
**App di verifica:** target `PhotoKitSpike` (codice in `Sources/Spike`, logica condivisa in `Sources/Core`)
**Stack provato:** PhotoKit + AVAssetReader/AVAssetWriter (HEVC VideoToolbox). Niente ffmpeg, osxphotos o AppleScript.

## Esito: tutti i rischi bloccanti superati con API pubbliche ✅

| # | Rischio | Esito | Dettaglio |
|---|---|---|---|
| R1 | Fuso orario | ✅ Risolto | Ora locale e offset identici all'originale (+02:00, +03:00, −04:00) in **entrambe** le varianti: A (`creationDate` esplicita) e B (letta dal file). Basta copiare i metadati QuickTime dell'originale con `writer.metadata`. Il problema del prototipo dipendeva da ffmpeg/exiftool. |
| R2 | Titolo/didascalia/keyword | ✅ Risolto | Scritti nel file come `quickTimeMetadataTitle`/`Description`/`Keywords`, Foto li legge all'import. |
| R3 | GPS | ✅ Risolto | Corretto sia impostandolo con `creationRequest.location` (A) sia lasciandolo leggere dal file (B). Si tiene A come cintura di sicurezza. |
| R4 | Download da iCloud | ✅ Migliorato | `PHAssetResourceManager` ha scaricato `IMG_1641.mp4` (56 MB), che via AppleScript falliva sempre. |
| — | Nome file, preferito, album | ✅ | Identici in 6/6 import. |
| — | Encoder nativo | ✅ | Vedi sotto. |

## Encoder nativo: dettaglio

| Video | Caratteristiche | Prima → Dopo | Tempo | Fotogrammi | Audio | SSIM (3 punti) |
|---|---|---|---|---|---|---|
| IMG_5346 | 1080p60 H.264, 15 min | 2.611 → 1.031 MB | 202 s (4,4× tempo reale) | 53.144 = 53.144 | identico | 0,95–0,96 |
| IMG_7177 | 1440p30 H.264, P3, full range | 133 → 46 MB | 7 s | 1.545 = 1.545 | identico | 0,95–0,97 |
| IMG_6737 | 4K60 HEVC **HDR HLG 10 bit** | 500 → 240 MB | 65 s | 4.463 = 4.463 | identico | 0,82–0,93* |
| IMG_1225 | 1080p30 HEVC | 120 → 75 MB | 22 s | 2.666 = 2.666 | identico | 0,94–0,95 |

**Elementi preservati:**
- frame rate variabile;
- rotazione, come matrice;
- HDR HLG/BT.2020 a 10 bit;
- full range;
- spazio colore P3.

\* I valori bassi dipendono dal metodo di misura, non dalla qualità. Con `-ss`, ffmpeg posiziona originale e copia su fotogrammi diversi: i timestamp letti partono da 36,43 s nell'originale e da 37,06 s nella copia. Il confronto visivo a piena risoluzione non mostra differenze di dettaglio.
→ Nel prodotto, il controllo SSIM (RF-9) va fatto **per indice di fotogramma**, non per tempo.

## Conseguenze sulla specifica

- Lo stack della §7.1 è confermato.
- La promessa "metadati identici" regge interamente con API pubbliche, senza perdite dichiarate su data, fuso, GPS e testi.
- `fileSize` dell'asset è letto via KVC non documentata (`OriginalDownloader.fileSizeIfKnown`): va sostituito prima del rilascio, per esempio con la dimensione del file scaricato.
- Distribuzione su GitHub, non sul Mac App Store: la sandbox non è obbligatoria e lo spike, che gira senza, rappresenta già l'ambiente reale.

## Pulizia

Lo spike ha creato 6 copie di test negli album **"Spike PhotoKit A"** e **"Spike PhotoKit B"**, con titolo "Spike titolo". Vanno eliminate a mano.
