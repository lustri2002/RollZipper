# Ricerca: codec, controllo qualità e compatibilità Foto/iCloud

**Data:** 6 dicembre 2026
**Obiettivo:** scegliere codec e impostazioni per ricomprimere ~4.700 video (95 GB) e, forse, ~30.000 foto (45 GB JPEG + 4 GB HEIC) senza perdere la riproduzione o la visualizzazione su iPhone, iPad, Mac e iCloud.com.
**Metodo:** solo fonti primarie (Apple, AOMedia/SVT-AV1, x265, Fraunhofer, articoli con BD-rate). Dove la fonte è secondaria o manca, lo dichiaro: vedi [Non verificato / da testare](#non-verificato--da-testare). Le citazioni `[n]` rimandano a [Fonti](#fonti).

## Sintesi e raccomandazione

> **Decisione (6/12/2026): solo strumenti ufficiali Apple, cioè HEVC con VideoToolbox in qualità costante, con ricerca del valore per singolo video** (SPEC §7.2). Si rinuncia consapevolmente al 13–30 % in più di x265 e al 30–50 % in più di AV1, in cambio di zero dipendenze, nessun vincolo GPL, velocità 4–6× tempo reale e compatibilità totale.

> **Aggiornamento dopo il [benchmark locale](#benchmark-locale):** la raccomandazione sotto (VideoToolbox in qualità costante) va **corretta**. Sui video della libreria, a parità di qualità percepita (VMAF ≈ 93–95):
> - **x265** produce file **13–30 % più piccoli** di VideoToolbox, mantenendo HEVC, quindi compatibile ovunque;
> - **SVT-AV1** fa un ulteriore **19–43 %** meglio di x265, ma non è riproducibile su iPhone 11–15 non Pro e Mac M1/M2.
>
> Visto l'obiettivo "massimo risparmio con piena compatibilità", la raccomandazione diventa:
> - **default: HEVC con x265** (preset `medium`, CRF tarato per video con controllo VMAF), multiplexato con AVAssetWriter in passthrough per conservare i metadati;
> - **opzione veloce: VideoToolbox** in qualità costante, con ricerca del valore per singolo video;
> - **AV1:** solo come opzione esplicita "tutti i miei dispositivi sono recenti", dopo aver verificato l'import in Foto e iCloud (N7).
>
> Conseguenza: x265 è GPL v2+, quindi distribuirlo dentro l'app richiede una licenza **GPL-3.0** del progetto, non MIT.

**Video (raccomandazione iniziale, da fonti):** **HEVC tramite VideoToolbox (encoder hardware Apple Silicon), in qualità costante (`kVTCompressionPropertyKey_Quality`), con risoluzione, frame rate e audio invariati.** Le sorgenti SDR a 8 bit restano Main 8 bit. Le sorgenti HDR (HLG o Dolby Vision 8.4) restano Main10 + BT.2020/HLG con `kVTCompressionPropertyKey_HDRMetadataInsertionMode = Auto`. Si salta il video se il risparmio stimato è sotto una soglia (es. < 15 %) o se la sorgente è già HEVC a bitrate basso.

**Foto:** **nessuna conversione nella v1.** Più avanti si può offrire la conversione JPEG → HEIC opzionale, con perdita, solo dopo test di qualità. **No a JPEG XL e AVIF.**

Motivi:

1. **HEVC è l'unico codec più efficiente di H.264 che funziona ovunque nell'ecosistema.** Apple dichiara HEVC tra i formati di iCloud Photos [12]. La decodifica hardware HEVC 8/10 bit esiste dall'A9 [2], quindi su tutti gli iPhone che supportano iOS 26/27 (iPhone 11 e successivi [35]). La riduzione è fino al 40 % rispetto a H.264 a parità di qualità [2]. Nella Fase 0 abbiamo misurato −60 % su 1080p60 H.264 e −37 % su HEVC 1080p30 [37].
2. **AV1 è escluso per compatibilità, non per efficienza.** SVT-AV1 batte x265 del 25–39 % in BD-rate VMAF [23]. Però la decodifica hardware AV1 esiste solo da A17 Pro, M3, M4 e A18 in poi [3][5][6][7][9]. iPhone 11–15 e i Mac M1/M2, ancora supportati, non la hanno [4]. Apple dichiara il supporto AV1 di Safari solo "su dispositivi con decodifica hardware" [10]. AV1 inoltre non è tra i formati elencati per iCloud Photos [12].
3. **VVC/H.266 è escluso.** Rende circa il 50 % meglio di x265 a tempi comparabili [24], ma nessun dispositivo Apple lo elenca tra i formati supportati [3][9].
4. **VideoToolbox rispetto a x265.** x265 (preset slow/veryslow, CRF) comprime probabilmente di più a parità di qualità, ma questo non è verificato su fonte primaria per l'encoder Apple. In compenso VideoToolbox è molto più veloce: 4,4× il tempo reale su 1080p60 [37]. Gestisce nativamente HLG e Dolby Vision 8.4 [15] e non richiede ffmpeg né codice GPL nello stack, cosa già confermata in Fase 0 [37]. Per 95 GB la velocità conta: x265 resta un'eventuale modalità "massima compressione" solo per SDR, da valutare con il benchmark.
5. **Qualità costante invece di bitrate medio.** La libreria è eterogenea (1080p30, 1080p60, 4K HDR), e un bitrate fisso spreca bit sui video semplici e degrada quelli complessi. La qualità costante su HEVC è disponibile solo su Apple Silicon [22]. È un valore 0–1 non calibrato in documentazione [18], quindi va tarato con SSIM/VMAF per indice di fotogramma (RF-9 [37]). Da macOS 27 esiste anche il preset `kVTCompressionPreset_ConsistentQuality` [20], da provare.
6. **Le altre leve, cioè downscaling 4K → 1080p e 60 → 30 fps, danno risparmi grandi ma perdono informazione.** Vanno offerte come opzioni esplicite, non come default. L'audio pesa circa l'1 % e non vale la pena toccarlo.
7. **Foto.** HEIC occupa circa metà di un JPEG equivalente [10], ma convertire JPEG → HEIC è una seconda compressione con perdita. JPEG XL ricomprime i JPEG senza perdita (circa −20 % [10]) e iOS 17 / macOS 14 lo decodificano [10]. Però non è tra i formati iCloud Photos [12], e il comportamento di Foto e iCloud.com non è documentato. Con 30.000 foto il rischio supera il guadagno.
8. **Spazio liberato.** In iCloud lo spazio si libera subito: gli elementi in "Eliminati di recente" non contano sulla quota [13]. Sui dispositivi con "Ottimizza spazio" il guadagno locale è piccolo, perché lì restano versioni ridotte [12]. Il guadagno locale pieno si ha solo sui Mac con "Scarica originali".

## Tabella comparativa codec video

| | **H.264** (attuale) | **HEVC – VideoToolbox HW** | **HEVC – x265 SW** | **AV1 – SVT-AV1 / libaom** | **VVC – VVenC** |
|---|---|---|---|---|---|
| Efficienza vs H.264 | riferimento | fino a −40 % dichiarato da Apple [2]; misurato −60 % su sorgenti iPhone [37] | come HEVC (fino a −40 % [2]); x265 vs x264 non riportato direttamente in [23] | SVT-AV1 p2: −72 % vs x264 (VMAF) [23] | ~−50 % vs HEVC [24] |
| Efficienza vs x265 | — | probabilmente inferiore a x265 slow (**non verificato**) | riferimento | SVT-AV1 p6: −25 %; p2: −39 % vs x265 veryslow 2-pass [23] | ~−50 % ai preset lenti di x265 (PSNR) [24] |
| Velocità encode su Apple Silicon | — | molto alta: 4,4× tempo reale su 1080p60 (M-series, Fase 0) [37] | lenta: veryslow 2-pass = 3.233 ore-CPU sul dataset del paper [23] | p6 ~150 ore vs p2 ~1.070 ore [23]; ottimizzazioni Neon/SVE2 in tutte le release 1.8–4.3 [27] | molto lenta; nessun preset alla velocità dei preset veloci x265 [24] |
| Encode HW Apple | sì | **sì** (A10+ 8 bit [2]; tutti gli M-series) | no | **no**: le schede Apple elencano solo la *decodifica* AV1 [7][8] | no |
| Decode HW Apple | tutti | A9+ (8/10 bit), Intel Skylake/Kaby Lake [2] | = HEVC | **solo A17 Pro, A18+, M3, M4, M5** [3][5][6][7][8][9]; **no** su A13–A16 e M1/M2 [4] | **nessuno** |
| Decode SW fallback | sì | sì, 8 e 10 bit su iOS e macOS [2] | = HEVC | nessun decoder di sistema documentato (**non verificato**); Safari solo con HW [10] | no |
| Foto / iCloud Photos | ✅ (MP4/MOV) [12] | ✅ "HEVC" nella lista ufficiale [12] | ✅ (stesso bitstream HEVC) | ❌ non in lista [12]; import non documentato | ❌ |
| HDR HLG / Dolby Vision 8.4 | no (H.264 → SDR) [15] | ✅ Main10 + DV 8.4 con `HDRMetadataInsertionMode` [15] | HLG sì; RPU Dolby Vision **persa** (serve tooling esterno, **non verificato**) | HDR10/HLG sì; Dolby Vision su AV1 non supportato da Apple (**non verificato**) | — |
| Licenza nello stack | sistema | sistema | GPL v2 (x265) | BSD (SVT-AV1) | BSD-3 (VVenC) |

> Nota sulla prima riga: il paper [23] riporta i BD-rate rispetto a x265 veryslow 2-pass e x264, non direttamente x265 vs x264. Il "40 %" di HEVC vs H.264 viene da Apple [2].

## 1. Codec video: efficienza, velocità, hardware Apple

### HEVC
- Apple dichiara HEVC "fino al 40 % di bitrate in meno rispetto a H.264" e i preset di export HEVC "fino al 40 % più piccoli a pari qualità" [2].
- Hardware [2]:
  - decoder HW 8 e 10 bit dall'**A9** (iPhone 6s);
  - encoder HW 8 bit dall'**A10 Fusion**;
  - decode HW 8 bit su Intel 6ª gen (Skylake), 10 bit su 7ª gen (Kaby Lake);
  - **fallback software 8 e 10 bit** su macOS e iOS.
- Tutti gli iPhone supportati da iOS 26/27 hanno quindi la decodifica HW HEVC 10 bit: sono iPhone 11 / SE 2ª gen e successivi [35], fonte secondaria. macOS 27 gira solo su Apple Silicon [36] (fonte secondaria); i Mac Intel restano su macOS 26.
- **VideoToolbox vs x265:** non ho trovato fonti primarie con BD-rate dell'encoder hardware Apple. Un indizio indiretto viene dagli encoder hardware di altri produttori: nel paper [23], NVENC-AV1 rende solo il 5 % meglio di x265 medium 2-pass ed è il 50 % peggio di SVT-AV1 p2. Gli encoder HW scambiano efficienza per velocità. Da misurare (vedi [Benchmark locale](#benchmark-locale)).
- x265: rate control predefinito CRF 28 (range 0–51), preset predefinito `medium` [28][29].

### AV1
- **Efficienza** [23] (Vibhoothi et al., 2024, oltre 35.000 encode, BD-rate VMAF):
  - SVT-AV1 1-pass preset 2: −72 % vs x264, **−39 % vs x265**, −50 % vs NVENC-AV1;
  - SVT-AV1 preset 6: **−25 % vs x265 veryslow 2-pass**, con l'85 % di calcolo in meno rispetto a preset 2;
  - studi più vecchi (libaom vs HM) danno circa −24 % [23].
- **SVT-AV1** [26]:
  - `--crf` 1–70, default 35;
  - `--preset` −1…13, default 8;
  - `--film-grain` 0–50;
  - `--input-depth` 8/10.
- Ottimizzazioni Arm Neon/SVE2 continue: 4,5–8× dalla 1.8.0, +10–25 % sull'alta profondità nella 3.0, ultima release 4.3.0 del 2026-11-01 [27].
- **Hardware Apple: solo decodifica.**
  - A17 Pro ha "un decoder AV1 dedicato" [5]. La scheda iPhone 15 Pro elenca AV1 tra i formati di riproduzione [3], quella di iPhone 15 (A16) no [4].
  - iPhone 16 (A18) elenca AV1 in riproduzione, ma non in registrazione [9].
  - Mac: M3 introduce la decodifica AV1 [6]; M4 la porta su iPad [7]; M5 Pro/Max: "AV1 decode" [8].
  - Nessuna fonte Apple cita un **encoder** AV1.
- Safari 17: AV1 "solo su dispositivi con decodifica hardware" [10]. Safari 17.5 corregge la decodifica HW su iPhone 15 Pro [11].
- **Conseguenza:** su iPhone 11–15 non Pro, iPad pre-M4 e Mac M1/M2, un file AV1 non sarebbe riproducibile con i framework di sistema. La mancanza di un decoder software di sistema è **non verificata** su fonte primaria, ma coerente con [10].

### VVC / H.266
- VVenC [24][25]:
  - i 3 preset più veloci uguagliano i tempi dei 3 preset più lenti di x265, con **circa il 50 % di bitrate in meno** (PSNR);
  - non ha preset veloci quanto i preset rapidi di x265;
  - VVC rende circa il 50 % meglio di HEVC a pari qualità soggettiva.
- Apple: nessun supporto elencato nelle specifiche dei dispositivi [3][9] né nei formati di iCloud Photos [12]. **Inutilizzabile** per lo scopo.

## 2. Foto / iCloud Photos: formati accettati e riproduzione

- **iCloud Photos** salva "nel formato originale a piena risoluzione" questi formati: **HEIF, JPEG, RAW, PNG, GIF, TIFF, HEVC e MP4** [12]. AV1, VVC, JPEG XL e AVIF **non sono elencati**.
- **Album condivisi** [14]: HEVC, MP4, QuickTime, H.264, MPEG-4; video fino a 15 minuti, consegnati a 720p. Non ci riguarda, ma conferma l'insieme di codec "ufficiali".
- **Condivisione e compatibilità** [1]:
  - con AirDrop, Messaggi o Mail verso dispositivi senza supporto HEVC/HEIF, i file possono essere convertiti automaticamente in H.264/JPEG;
  - con iCloud Photos il formato originale, la risoluzione e il frame rate vengono **preservati**;
  - all'import via USB può avvenire una conversione, a meno di usare "Mantieni originali";
  - 1080p e ≤ 60 fps sono "più largamente compatibili con i dispositivi più vecchi".
- **PHAssetCreationRequest:** Apple non pubblica una lista di codec accettati.
  - I file non compatibili falliscono con `PHPhotosErrorInvalidResource`.
  - Il controllo pratico suggerito sui forum sviluppatori è `UIVideoAtPathIsCompatibleWithSavedPhotosAlbum` [38]. Su macOS serve un equivalente, per esempio `AVURLAsset.isPlayable` / `isCompatibleWithSavedPhotosAlbum`.
  - Se l'import di AV1 o VVC venga accettato e come venga trattato sui dispositivi senza decoder: **non verificato**.
- **iCloud.com:** nessuna documentazione Apple su come vengono riprodotti i video HEVC nei browser senza HEVC, né su eventuali transcodifiche lato server. **Non verificato.**

## 3. HDR: HLG e Dolby Vision 8.4

Il documento Apple "Incorporating HDR video with Dolby Vision into your apps" [15] stabilisce questi punti:
- **Formato dei video iPhone:** Dolby Vision **Profile 8, compatibilità 4 (HLG)**, HEVC 10 bit, in MOV. Il base layer è HLG: i decoder HEVC senza Dolby Vision lo riproducono come HLG.
- **AVAssetExportSession:** i preset HEVC preservano Dolby Vision 8.4; i preset H.264 convertono in SDR.
- **AVAssetWriter:** per preservare Dolby Vision 8.4 servono:
  - un profilo 10 bit (`kVTProfileLevel_HEVC_Main10_AutoLevel`);
  - colore BT.2020 / HLG / matrice 2020;
  - `kVTCompressionPropertyKey_HDRMetadataInsertionMode = kVTHDRMetadataInsertionMode_Auto`;
  - pixel buffer a 10 bit (es. `x420`).
- **Pipeline AVAssetReader → AVAssetWriter:** se si **modificano i pixel**, per esempio con un downscaling, si imposta `kVTCompressionPropertyKey_PreserveDynamicHDRMetadata = false` e AVAssetWriter **ricalcola** i metadati Dolby Vision 8.4. In decodifica, `kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata` (default true) porta i metadati per-frame nei buffer.
- **AVVideoComposition:** scarta i metadati per-frame Dolby Vision.
- **TN3145:** le API Apple preservano per default l'ambient viewing environment nell'export Dolby Vision 8.4 [16].

**Implicazioni:**
- (a) HLG è già preservato in Fase 0 [37]. Per Dolby Vision va aggiunta la chiave di inserimento e verificato con `mediainfo`/`AVAsset` che il box `dvvC` sia presente nell'output.
- (b) Per x265 o SVT-AV1, Apple non documenta la conservazione della RPU Dolby Vision: con ffmpeg si perderebbe, restando solo HLG. **Non verificato** l'uso di tool esterni.
- (c) Su dispositivi non Dolby Vision la riproduzione degrada in modo sicuro a HLG.

## 4. Controllo qualità: qualità costante o bitrate

| Encoder | Modalità qualità costante | Note |
|---|---|---|
| VideoToolbox HEVC | `kVTCompressionPropertyKey_Quality` 0,0–1,0 [18] | La documentazione la descrive in termini "JPEG": 0,25 bassa, 0,5 normale, 0,75 alta, 1,0 lossless dove supportato. Per i video funziona come CQ **solo su Apple Silicon**: modalità aggiunta con M1, patch FFmpeg `-q:v` limitata ad Apple Silicon [22]. |
| VideoToolbox (macOS 26+) | `kVTCompressionPreset_HighQuality` [21] | "Qualità più alta con encoding più lento". |
| VideoToolbox (macOS 27+) | `kVTCompressionPreset_ConsistentQuality` [20] | "Qualità consistente tra i frame con vincoli di rate control rilassati". Candidato ideale, da provare. |
| VideoToolbox | Multipass (`kVTCompressionPropertyKey_MultiPassStorage`) [19] | Va verificato a runtime con `VTSessionCopySupportedPropertyDictionary`. Utile soprattutto con il bitrate medio. |
| x265 | CRF 0–51, default 28 [28] | Preset più lenti = più efficienza [29]. |
| SVT-AV1 | CRF 1–70, default 35 [26] | — |

Altre chiavi utili [17]:
- `MaxAllowedFrameQP` / `MinAllowedFrameQP`: limitano gli estremi di qualità;
- `SpatialAdaptiveQPLevel`;
- `DataRateLimits`: tetto di picco;
- `CalculateMeanSquaredError`: metrica MSE per frame, utile per un controllo qualità a basso costo.

**Raccomandazione:**
- Qualità costante, con un unico valore di `Quality` calibrato sul benchmark, più un controllo a valle (SSIM/VMAF per indice di fotogramma, RF-9).
- Se il controllo fallisce, si ri-codifica con qualità più alta; se il risparmio è < soglia, si scarta.
- Il bitrate medio con una tabella per risoluzione/fps è il piano B, per esempio per i Mac Intel o se la qualità costante su Main10 non è supportata.
- Il paper [23] mostra che con encoder moderni il 1-pass è competitivo con il 2-pass: il guadagno del 2-pass è circa il 5 % con +18–20 % di tempo su x264/x265.

## 5. Altre leve oltre al codec

| Leva | Risparmio indicativo | Fonte / stato | Raccomandazione |
|---|---|---|---|
| 4K → 1080p | grande: pixel ÷4, bitrate tipicamente −50…−70 % | **stima non verificata** | Solo come opzione esplicita, perde dettaglio. Con Dolby Vision: `PreserveDynamicHDRMetadata = false` [15]. |
| 60 → 30 fps | medio: −20…−35 %, i frame in più costano meno grazie alla predizione temporale | **stima non verificata** | Opzione esplicita. Rovina slow-motion e panoramiche; i video a frame rate variabile/slo-mo vanno esclusi. |
| Audio | ~1 %: AAC ~0,2 Mbit/s su ~23 Mbit/s totali di IMG_5346 (2.611 MB / 15 min) [37] | calcolo | **Non toccare** (passthrough). |
| GOP / B-frame | pochi % | **non verificato** | `AllowFrameReordering = true`, `MaxKeyFrameIntervalDuration` 2–4 s [17]; da misurare. |
| 10 bit su sorgenti 8 bit | piccolo, meno banding | **non verificato** | Default 8 bit per SDR. Main10 è decodificato HW da A9 [2], quindi sarebbe compatibile; da misurare. |
| Saltare i file già efficienti | evita sprechi | — | Soglia di risparmio minima, per esempio sui video HEVC già compressi (Fase 0: −37 %). |

## 6. Foto: HEIC, JPEG XL, AVIF o JPEG

- **HEIC:** "una foto HEIC può occupare circa metà dello spazio di un JPEG di qualità equivalente" [10]. È nella lista iCloud Photos [12] ed è visualizzabile da iOS 11 / macOS 10.13 [1]. Convertire un JPEG esistente però **ri-codifica con perdita**: il guadagno reale su un JPEG già compresso è inferiore al 50 % (**non verificato**, da misurare con SSIMULACRA2/Butteraugli).
- **JPEG XL:**
  - WebKit lo supporta da Safari 17 su iOS 17, iPadOS 17, macOS Sonoma, Ventura e Monterey [10].
  - La ricompressione lossless dei JPEG riduce in media del **~20 %** [10]. `cjxl` la applica per default ai JPEG e `djxl` ricostruisce il JPEG originale [30].
  - Apple usa JPEG XL in ProRAW su iPhone 16 Pro, solo dentro DNG [33], fonte secondaria. La pagina Apple su ProRAW non lo menziona [34].
  - L'UTType `public.jpeg-xl` è disponibile da iOS 18.2 / macOS 15.2 secondo la pagina Apple trovata in ricerca [32].
  - **Non** è nella lista iCloud Photos [12]. La visualizzazione su iCloud.com (Chrome/Firefox non supportano JXL) e la scrittura via ImageIO sono **non verificate**.
- **AVIF:** decodifica da Safari 16 su iOS 16 e da Safari 16.1 su macOS Ventura / iPadOS 16 [31]. Non è nella lista iCloud Photos [12]. Non conviene rispetto a HEIC nell'ecosistema Apple.
- **Raccomandazione:** v1 senza foto. I video sono 95 GB contro 49 GB di foto e hanno un guadagno molto maggiore per unità di rischio. Fase successiva: JPEG → HEIC opzionale con qualità alta, solo sui JPEG grandi, conservando EXIF/GPS/data con ImageIO, previa verifica visiva. JPEG XL è da riconsiderare solo se Apple lo aggiungerà ai formati iCloud Photos.

## 7. Modello di archiviazione di iCloud Photos

- iCloud Photos conserva gli **originali a piena risoluzione nel formato originale** [12].
- **Ottimizza spazio:** il dispositivo tiene "versioni che occupano meno spazio", partendo da quelle usate meno, e scarica gli originali su richiesta [12].
- **Scarica originali:** il dispositivo tiene gli originali completi [12].
- Le foto in iCloud Photos usano sia lo spazio iCloud sia quello del dispositivo e non sono duplicate nel backup iCloud [12].
- **Eliminati di recente:** gli elementi restano 30 giorni ma **"non contano sulla quota iCloud"**. Se la quota è superata, gli elementi eliminati vengono rimossi subito e non sono recuperabili [13].

**Conseguenze per OSxPhotoCompressor:**
- La **quota iCloud** scende appena il nuovo asset è caricato e il vecchio è eliminato (spostato in Eliminati di recente) [13].
- In locale con **Ottimizza spazio**, il guadagno riguarda solo gli originali in cache e le versioni ottimizzate, che Apple genera e non documenta. Per la maggior parte della libreria è piccolo (**non verificato** nella misura).
- Sui Mac con **Scarica originali** il guadagno è pieno.
- Non è documentato quanto spazio locale occupino gli elementi in Eliminati di recente su un dispositivo (**non verificato**).
- Il caso "quota superata": l'eliminazione diventa irreversibile [13]. L'app deve avvisare e tenere una copia di sicurezza degli originali prima di eliminare.

## Non verificato / da testare

| # | Affermazione | Stato | Test locale |
|---|---|---|---|
| N1 | Efficienza di VideoToolbox HEVC vs x265 (slow/medium, CRF) | nessuna fonte primaria | BD-rate VMAF/SSIM su 6–10 clip: VT con `Quality` 0,4/0,5/0,6/0,7, contro x265 CRF 22/24/26/28 slow |
| N2 | Corrispondenza tra il valore `Quality` di VT e la qualità percepita, comportamento su Main10 | documentazione generica [18], Apple Silicon da [22] | Sweep su clip SDR e HLG; verificare che la proprietà sia accettata con Main10 |
| N3 | `kVTCompressionPreset_ConsistentQuality` (macOS 27) / `HighQuality` (macOS 26) | solo firma API [20][21] | Stessa clip: preset vs `Quality`, confronto dimensione/VMAF/tempo |
| N4 | Supporto multipass dell'encoder HW HEVC | API documentata [19], supporto encoder ignoto | `VTSessionCopySupportedPropertyDictionary` |
| N5 | Conservazione di Dolby Vision 8.4 con AVAssetReader/Writer e `HDRMetadataInsertionMode` | documentata [15], da verificare sui nostri file | Controllare `dvvC`/RPU nell'output e la riproduzione DV su iPhone e Mac |
| N6 | Assenza di decoder AV1 software nei framework Apple | fonti secondarie + [10] | `VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)` e `AVURLAsset.isPlayable` su Mac M1/M2 |
| N7 | Import di AV1/VVC con PHAssetCreationRequest e comportamento in iCloud | non documentato | Non necessario se si resta su HEVC |
| N8 | Risparmio di 4K → 1080p, 60 → 30 fps, 10 bit su sorgenti 8 bit, GOP lunghi | stime | Misura con VMAF a parità di qualità sulle clip di prova |
| N9 | Gestione di JPEG XL, AVIF e HEIC convertito in Foto, iCloud.com e iCloud per Windows | non documentato [12] | Solo se si implementano le foto |
| N10 | Guadagno reale di JPEG → HEIC su JPEG già compressi | stima | 100 JPEG campione: dimensione e SSIMULACRA2 |
| N11 | Riproduzione su iCloud.com di video HEVC/HDR in browser non Safari | non documentato | Prova manuale con Chrome/Firefox |
| N12 | Spazio locale degli elementi in Eliminati di recente e delle versioni ottimizzate | non documentato | Misurare lo spazio libero prima e dopo su un iPhone di test |
| N13 | Elenco dei dispositivi iOS 27 (iPhone 11+) e di macOS 27 (solo Apple Silicon) | fonti secondarie [35][36] | Verificare sulla pagina Apple ufficiale |
| N14 | JPEG XL in ProRAW su iPhone 16 Pro | fonte secondaria [33] | Ininfluente per la v1 |

## Benchmark locale

**Macchina:** Apple M5 (10 core), macOS 27.2, ffmpeg 9.1 (libx265, libsvtav1, hevc_videotoolbox), libvmaf.
**Script:** [`tools/bench_codecs.py`](../tools/bench_codecs.py).

**Metodo:**
- Si usano i primi 10 s di ciascun video di prova.
- Il riferimento è decodificato senza perdite in FFV1, e ogni encoder parte da quello.
- VMAF (modello v0.6.1) è calcolato **per indice di fotogramma**, con lo stesso numero di fotogrammi verificato. Per il 4K si riscala a 1080p, come da prassi.
- La dimensione in % è rispetto allo spezzone originale.

> **Nota di metodo.** I primi tentativi davano VMAF 1–70 anche per copie visivamente identiche. Il filtro `libvmaf` accoppiava fotogrammi sfasati perché originale e copia hanno timestamp arrotondati diversamente (es. 0,033 vs 0,0333 s). La correzione `settb=1/25,setpts=N` su entrambi gli ingressi è stata verificata con riferimento contro sé stesso (VMAF 99,97) e con PSNR per indice (37–41 dB). Lo stesso errore spiega i valori SSIM bassi della Fase 0. **Il controllo qualità del prodotto (RF-9) deve allineare per indice.**

### Risultati grezzi (spezzoni da 10 s)

**A — 1080p60 H.264, 23,1 Mbit/s** (IMG_5346)

| Configurazione | Dimensione | Mbit/s | VMAF medio (min) | Velocità |
|---|---|---|---|---|
| VT HEVC 9,1 Mbit/s (politica attuale) | 40,1 % | 9,28 | 91,0 (69,1) | 4,1× |
| VT HEVC q=45 / q=55 | 10,7 % / 20,5 % | 2,47 / 4,75 | 79,9 / 89,5 | 4,2× |
| x265 medium crf 22 / 25 / 28 | 20,6 % / 12,1 % / 7,4 % | 4,78 / 2,81 / 1,72 | 93,5 / 90,8 / 87,0 | 0,8–1,0× |
| SVT-AV1 p6 crf 30 / 36 / 42 | 21,2 % / 11,7 % / 7,4 % | 4,91 / 2,71 / 1,72 | 95,4 / 93,5 / 91,7 | 0,9–1,0× |

**B — 1440p30 H.264 full range P3, 19,9 Mbit/s** (IMG_7177)

| Configurazione | Dimensione | VMAF medio (min) | Velocità |
|---|---|---|---|
| VT HEVC 6,5 Mbit/s (politica attuale) | 33,0 % | 88,2 (75,2) | 6,1× |
| VT HEVC q=45 / q=55 | 19,3 % / 36,1 % | 88,8 / 97,3 | 6,0× |
| x265 medium crf 22 / 25 / 28 | 55,8 % / 37,9 % / 25,8 % | 99,3 / 97,8 / 94,9 | 0,6–0,7× |
| SVT-AV1 p6 crf 30 / 36 / 42 | 55,3 % / 35,1 % / 22,9 % | 99,6 / 98,6 / 96,5 | 1,1–1,2× |

**C — 1080p30 HEVC, 10,8 Mbit/s** (IMG_1225, già HEVC)

| Configurazione | Dimensione | VMAF medio (min) | Velocità |
|---|---|---|---|
| VT HEVC 6,5 Mbit/s (politica attuale) | 61,3 % | 85,3 (60,8) | 6,2× |
| VT HEVC q=45 / q=55 | 30,6 % / 63,6 % | 81,4 / 95,0 | 6,1× |
| x265 medium crf 22 / 25 / 28 | 96,0 % / 63,0 % / 40,3 % | 99,0 / 96,5 / 91,2 | 0,6–0,8× |
| SVT-AV1 p6 crf 30 / 36 / 42 | 86,1 % / 50,8 % / 30,0 % | 99,3 / 96,9 / 91,6 | 1,3× |

**D — 4K60 HEVC HDR HLG 10 bit, 53,6 Mbit/s** (IMG_6737)

| Configurazione | Dimensione | VMAF medio (min) | Velocità* |
|---|---|---|---|
| VT HEVC 25,2 Mbit/s (politica attuale) | 48,2 % | 81,0 (72,6) | 0,4× |
| VT HEVC q=25 / 35 / 45 / 55 | 24,8 % / 44,6 % / 87,1 % / 180,6 % | 80,6 / 89,7 / 96,1 / 99,4 | 0,4× |
| x265 / SVT-AV1 | _test interrotto dopo la decisione di usare solo VideoToolbox_ | | |

\* Sul 4K la velocità è limitata dalla decodifica del riferimento FFV1 (2,9 GB per 10 s), non dall'encoder.

### Confronto a parità di qualità (VMAF ≈ 93–95, "visivamente trasparente")

Valori interpolati dalle tabelle sopra: è la dimensione necessaria per arrivare alla stessa qualità.

| Spezzone | VT HEVC (q) | x265 medium | SVT-AV1 p6 | x265 vs VT | AV1 vs x265 |
|---|---|---|---|---|---|
| A 1080p60 H.264 | ~30 %¹ | ~21 % | ~12 % | **−30 %** | **−43 %** |
| B 1440p30 H.264 | ~30 % | ~26 % | ~21 % | −13 % | −19 % |
| C 1080p30 HEVC | ~64 % | ~56 % | ~45 % | −13 % | −20 % |

¹ Stima tra q=55 (89,5 a 20,5 %) e il bitrate fisso (91,0 a 40,1 %); serve un punto q≈60 per precisarla.

### Cosa dicono i numeri

1. **La politica attuale a bitrate fisso è la peggiore.** Sullo spezzone A spende il 40 % per VMAF 91. x265 e AV1 ottengono una qualità *più alta* con metà dello spazio. Sullo spezzone C la qualità minima scende a 60,8: il bitrate fisso danneggia le scene difficili. **Va abbandonata.**
2. **La qualità costante di VideoToolbox è veloce ma la sua scala non è stabile.**
   - Con lo stesso q=55 si ottiene VMAF 89,5 su A e 97,3 su B.
   - Sul 4K HDR la scala è completamente diversa: q=45 occupa l'87 % e q=55 è *più grande dell'originale*.
   - Un valore fisso non basta: serve una ricerca per video (codifica, misura, aggiusta). VT lo permette perché è 4–6× tempo reale.
3. **x265 medium fa il 13–30 % meglio di VideoToolbox a pari qualità.** Il vantaggio è massimo sulle sorgenti H.264 a 60 fps, cioè la parte più grande della libreria. Costo: 0,6–1× tempo reale invece di 4–6×.
4. **SVT-AV1 p6 fa un ulteriore 19–43 % meglio di x265 ed è persino più veloce di x265 medium** su M5. È il vincitore assoluto in efficienza, ma resta il problema di compatibilità (§1): niente decodifica su iPhone 11–15 non Pro e su Mac M1/M2, e AV1 assente dalla lista iCloud Photos.

### Proiezione sulla libreria (20,9 ore di video)

| Strategia | Tempo di encoding stimato (M5) | Dimensione finale stimata dei video comprimibili (83 GB oggi) |
|---|---|---|
| VT bitrate fisso (attuale) | ~4–5 h | ~32 GB, qualità non garantita |
| VT qualità costante con ricerca per video | ~8–10 h (≈2 passate) | ~25–28 GB |
| **x265 medium CRF ~23–26 + controllo VMAF** | **~25–35 h** | **~18–22 GB** |
| SVT-AV1 p6 CRF ~36–38 | ~18–22 h | ~11–14 GB |

Le dimensioni sono estrapolate dai rapporti misurati sui tre spezzoni 1080p, quindi indicative. Il download da iCloud resta comunque la fase più lunga (§R4 della specifica).

## Taratura PSNR ↔ VMAF di VideoToolbox (6/12/2026)

L'app non può calcolare il VMAF con i soli framework Apple, quindi misura il PSNR della luma per indice di fotogramma. Questa taratura (`tools/calibrate_vt.py`, spezzoni da 10 s, VMAF a 1080p, risultati in `spike-output/calibration.json`) collega le due metriche. % = dimensione rispetto all'originale.

| Clip | q per VMAF ≈ 93 | PSNR-Y a quel punto | PSNR 38 dB corrisponde a | Dimensione a q 0,58 |
|---|---|---|---|---|
| C: 1080p30 HEVC | ~0,53 | ~38,2 dB | VMAF ~92 | ~75 % |
| B: 1440p30 H.264 | ~0,50 | ~37,9 dB | VMAF ~93 | ~42 % |
| A: 1080p60 H.264 | ~0,62 | ~42,2 dB | **VMAF ~84** | ~24 % |
| HDR: 4K60 HLG | ~0,40 | 38,1 dB (1080p) / ~36,6 dB nativo | VMAF ~93 | — (0,45 = 87 %) |

Conclusioni:

- **Il PSNR da solo non basta.** Su B e C 38 dB ≈ VMAF 93, ma sul clip A (poco dettaglio, rumore leggero) lo stesso PSNR vale VMAF ~84: il PSNR resta alto mentre la texture fine si perde, cosa che il VMAF penalizza.
- **Regola adottata:** pavimento di qualità per preset (`QualityStart.floor`) + soglia PSNR (`QualityTarget`). La ricerca parte dal pavimento e sale solo se il PSNR non basta; non scende mai sotto.

| Preset | Pavimento SDR | Pavimento HDR | Soglia PSNR media / p5 SDR | HDR |
|---|---|---|---|---|
| Massima qualità | 0,64 | 0,45 | 39,5 / 37,0 dB | 38,0 / 35,5 dB |
| Bilanciata | 0,58 | 0,40 | 38,0 / 35,5 dB | 36,5 / 34,0 dB |
| Massimo risparmio | 0,52 | 0,35 | 36,5 / 34,0 dB | 35,0 / 32,5 dB |

  Con *Bilanciata* tutti i clip SDR di taratura stanno a VMAF ≥ ~91 (A ~91, C ~96, B ~98) e l'HDR a 92,7.
- **Limite noto:** lo script medio i PSNR in dB e riporta il minimo, mentre l'app media in MSE e usa il 5° percentile; per il 4K il PSNR "nativo" è stimato, non misurato dallo script. Le soglie vanno ricalcolate con la stessa aggregazione dell'app (revisione Codex, docs/fase1-revisione-codex.md). Il pavimento di qualità rende la scelta poco sensibile a questo scarto.
- Il prezzo è un po' di spazio sui video "facili" (B e C potrebbero scendere a ~0,50). Una metrica in-app più vicina al VMAF (es. SSIM o una stima della perdita di dettaglio con Accelerate) permetterebbe di abbassare il pavimento: da valutare dopo la fase 1, su più clip.

## Fonti

1. Apple Support, "Using HEIF or HEVC media on Apple devices": https://support.apple.com/en-us/HT207022 (= https://support.apple.com/116944)
2. WWDC17 session 511 "Working with HEIF and HEVC", trascrizione: https://nonstrict.eu/wwdcindex/wwdc2017/511/ (sessione originale: https://developer.apple.com/videos/play/wwdc2017/511/). La trascrizione è di terzi e il contenuto è di Apple.
3. Apple Support, iPhone 15 Pro – Tech Specs: https://support.apple.com/en-us/111829
4. Apple Support, iPhone 15 – Tech Specs: https://support.apple.com/en-us/111831
5. Apple Newsroom, "Apple unveils iPhone 15 Pro and iPhone 15 Pro Max" (A17 Pro, decoder AV1): https://www.apple.com/newsroom/2023/09/apple-unveils-iphone-15-pro-and-iphone-15-pro-max/
6. Apple Newsroom, "Apple unveils M3, M3 Pro, and M3 Max": https://www.apple.com/newsroom/2023/10/apple-unveils-m3-m3-pro-and-m3-max-the-most-advanced-chips-for-a-personal-computer/
7. Apple Newsroom, "Apple introduces M4 chip": https://www.apple.com/newsroom/2024/05/apple-introduces-m4-chip/
8. Apple Newsroom, "Apple debuts M5 Pro and M5 Max": https://www.apple.com/newsroom/2026/03/apple-debuts-m5-pro-and-m5-max-to-supercharge-the-most-demanding-pro-workflows/
9. Apple, iPhone 16 – Technical Specifications (pagina regionale): https://www.apple.com/mt/iphone-16/specs/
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
25. Wieckowski et al., "VVenC: An Open And Optimized VVC Encoder Implementation", IEEE ICMEW 2021 (solo abstract consultato): https://ieeexplore.ieee.org/document/9455944
26. SVT-AV1, Docs/Parameters.md: https://gitlab.com/AOMediaCodec/SVT-AV1/-/blob/master/Docs/Parameters.md
27. SVT-AV1, CHANGELOG.md: https://gitlab.com/AOMediaCodec/SVT-AV1/-/blob/master/CHANGELOG.md
28. x265, Command Line Options: https://x265.readthedocs.io/en/latest/cli.html
29. x265, Preset Options: https://x265.readthedocs.io/en/latest/presets.html
30. libjxl, README: https://github.com/libjxl/libjxl
31. WebKit, "WebKit Features in Safari 16.0" e "16.1" (AVIF): https://webkit.org/blog/13152/ e https://webkit.org/blog/13399/webkit-features-in-safari-16-1/
32. Apple, UTType JPEG XL (`public.jpeg-xl`): https://developer.apple.com/documentation/uniformtypeidentifiers/uttypejpegxl. Disponibilità riportata dalla ricerca e non riletta sulla pagina.
33. MacRumors, "iPhone 16 Pro Supports JPEG-XL Format" (fonte secondaria): https://www.macrumors.com/2024/09/09/iphone-16-pro-supports-jpeg-xl-format/
34. Apple Support, "About Apple ProRAW": https://support.apple.com/en-us/119916
35. MacRumors, "iOS 27 Supports iPhone 11 and Newer" (fonte secondaria): https://www.macrumors.com/2026/06/08/ios-27-supports-iphone-11-newer/
36. MacRumors, "Will My Mac Run macOS 27?" (fonte secondaria): https://www.macrumors.com/2026/06/08/will-my-mac-run-macos-27/
37. Documento interno: `docs/fase0-risultati.md` (misure dello spike PhotoKit/VideoToolbox, 6 dicembre 2026)
38. Apple Developer Forums, "Why is my video resource invalid for PHAssetChangeRequest…": https://developer.apple.com/forums/thread/696924
