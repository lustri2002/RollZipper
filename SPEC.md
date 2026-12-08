# Specifica — App macOS per comprimere i video della libreria Foto / iCloud

> Nome: **RollZipper** (dall'8 dicembre 2026; nome di lavoro precedente: OSxPhotoCompressor)
> Versione documento: 0.1 — 6 dicembre 2026
> Origine: prototipo testato su una libreria reale (34.680 elementi, 144 GB su iCloud, 4.684 video = 94,7 GB)

---

## 1. Problema

Le librerie iCloud Foto si riempiono di video registrati in H.264 o HEVC ad alto bitrate (iPhone 1080p60 ≈ 20–25 Mbps, 4K60 ≈ 50+ Mbps). Lo spazio iCloud costa, e i video sono di norma il 60–70% dello spazio occupato.

Le app esistenti (es. Zippy su iPhone) funzionano solo da iPhone e hanno limiti pesanti, come **20 video e 500 foto per sessione**. Con migliaia di video non sono utilizzabili.

## 2. Obiettivo

Un'app per **Mac** che:

1. **analizza** l'intera libreria Foto e mostra quanto spazio si può recuperare;
2. **comprime in blocco** i video senza limiti di quantità, usando l'encoder hardware del Mac;
3. **conserva tutti i metadati che contano**: data e ora di ripresa con fuso orario, posizione GPS, album, preferiti, titolo, didascalia, parole chiave, nome del file originale;
4. è **completamente automatica**, eliminazione degli originali inclusa. Gli originali vengono eliminati solo dopo che la copia compressa ha superato tutti i controlli, e finiscono in "Eliminati di recente" (recuperabili per 30 giorni). L'utente interviene al massimo con un clic sulla conferma di sistema (§6.6);
5. lavora **interamente in locale**: nessun file o metadato lascia il Mac.

### Risultati attesi (dal prototipo)

| Metrica | Valore misurato |
|---|---|
| Risparmio sui video comprimibili | ~60% (83 GB → ~32 GB stimati; 3,36 GB → 1,39 GB sui video di prova) |
| Video "già leggeri" esclusi automaticamente | ~40% dei video (1.940 su 4.684) |
| Qualità (SSIM su fotogrammi allineati) | 0,95–0,98 |
| Velocità di compressione (M-series, VideoToolbox) | ~4× tempo reale su 1080p60; un video di 15 min in 3 min 22 s |
| Collo di bottiglia | download degli originali da iCloud, non la compressione |

## 3. Utenti target

- **Primario:** chi ha iCloud+ da 200 GB / 2 TB quasi pieno e una libreria con migliaia di video da iPhone.
- **Secondario:** chi vuole scendere di piano iCloud (es. da 2 TB a 200 GB) e risparmiare ogni mese.
- Non tecnici: l'app deve essere usabile senza sapere cosa sia un codec.

## 4. Non-obiettivi (v1)

- Compressione delle **foto** (JPEG → HEIC): risparmio minore (~15–20 GB su 45 GB) e rischio più alto; rimandata alla v2 (§12).
- App iPhone/iPad.
- Librerie diverse da Foto di Apple (Google Foto, cartelle su disco).
- Montaggio o modifica dei video.

---

## 5. Flusso utente

```
Avvio → Permessi → Analisi → Piano → Prova → Compressione → Revisione → Pulizia
```

1. **Permessi.** Schermata guidata per concedere l'accesso alla libreria Foto (PhotoKit, "Accesso completo"). Va spiegato perché serve e che i dati restano sul Mac.
2. **Analisi (sola lettura).** Riepilogo con:
   - spazio totale, foto e video;
   - grafico dello spazio per anno, risoluzione e frame rate;
   - lista dei video più pesanti;
   - **stima dello spazio recuperabile** e del tempo necessario.
3. **Piano.** L'utente sceglie:
   - preset qualità: *Massima* / *Bilanciata* (default) / *Massimo risparmio*;
   - filtri: periodo, album, dimensione minima, solo video non preferiti, ecc.;
   - cosa fare con gli originali:
     - **Automatico** (default): eliminati automaticamente dopo la verifica (§6.6);
     - *Revisione manuale*: raccolti in un album, li elimini tu.
4. **Prova (consigliata, attiva di default).** L'app comprime 3–5 video rappresentativi (il più lungo, uno 4K/HDR, uno 30 fps, uno con GPS) e li mette in un album "Prova". Mostra un **confronto affiancato** con un cursore prima/dopo e le dimensioni.
5. **Compressione.** Lavoro in background a lotti, con barra di avanzamento, spazio risparmiato in tempo reale e tempo stimato. L'utente può mettere in pausa e riprendere, e il lavoro riprende anche dopo un riavvio o un crash.
6. **Revisione.** Elenco dei video sostituiti con miniature, dimensioni prima/dopo ed eventuali errori o video saltati con il motivo.
7. **Pulizia (automatica).** In modalità Automatico gli originali verificati vengono eliminati senza altri passaggi (dettagli e unico clic di sistema in §6.6). A fine lavoro l'app mostra il riepilogo e spiega che su iCloud gli elementi in "Eliminati di recente" non contano più sulla quota (vedi docs/ricerca-codec.md §7), mentre lo spazio locale si libera svuotando "Eliminati di recente" (oppure da solo dopo 30 giorni). Un pulsante apre Foto.

---

## 6. Requisiti funzionali

### 6.1 Analisi

- **RF-1:** elencare tutti gli asset della libreria con tipo, dimensione dell'originale, durata, risoluzione, fps, codec, HDR, presenza di GPS, album, stato (locale o solo iCloud) ed eventuali modifiche.
- **RF-2:** l'analisi non deve richiedere il download degli originali e deve completarsi in meno di 60 s su 50.000 elementi.
- **RF-3:** stima del risparmio basata sul bitrate attuale rispetto al bitrate obiettivo (§7.2).

### 6.2 Selezione: cosa NON comprimere (esclusioni automatiche)

| Caso | Motivo |
|---|---|
| Bitrate attuale ≤ 1,25 × obiettivo | risparmio trascurabile |
| Video **modificati** in Foto (tagli, filtri) | si perderebbero le modifiche o l'originale non modificato |
| **Slow-motion**, **time-lapse**, **cinematic** | metadati di riproduzione speciali, da gestire in v2 |
| Componente video delle **Live Photo** | non è un asset video autonomo |
| Video nella **Libreria condivisa iCloud** o in album condivisi | appartengono anche ad altri |
| Video già prodotti dall'app (marcati, vedi RF-12) | evita compressioni ripetute |
| Originale **non scaricabile** da iCloud | da registrare e mostrare all'utente, senza bloccare il lotto |

### 6.3 Download

- **RF-4:** scaricare l'originale tramite `PHAssetResourceManager` con `isNetworkAccessAllowed = true` e mostrare l'avanzamento.
- **RF-5:** timeout e retry con backoff; dopo N fallimenti il video va in "saltati" con il motivo.
- **RF-6:** gestione dello spazio disco: lavorare a lotti in modo che i file temporanei non superino una soglia configurabile (default 20 GB o il 10% del disco libero), e cancellare i temporanei a fine lotto.

### 6.4 Compressione

- **RF-7:** encoder **HEVC hardware** (VideoToolbox) tramite `AVAssetReader`/`AVAssetWriter`, in **qualità costante** con valore cercato per singolo video (§7.2). Solo framework Apple: niente ffmpeg, x265 o altre dipendenze (decisione del 6/12/2026, vedi [docs/ricerca-codec.md](docs/ricerca-codec.md)).
- **RF-8:** preservare:
  - **frame rate variabile**: timestamp originali dei fotogrammi, mai forzati a frame rate costante (altrimenti l'audio si sfasa nei video lunghi);
  - **orientamento**: la matrice di rotazione, oppure i fotogrammi ruotati con matrice identità, senza mai applicare la rotazione due volte;
  - **HDR**: 10 bit, HLG/BT.2020, colore e transfer function;
  - **color range** (full/limited);
  - **audio**: copiato senza ricodifica, tutte le tracce.
- **RF-9:** controllo qualità automatico per ogni video:
  - durata video e audio uguale all'originale entro 50 ms;
  - numero di fotogrammi uguale;
  - qualità misurata **allineando i fotogrammi per indice**, mai per timestamp: confrontare per tempo accoppia fotogrammi sfasati e dà falsi negativi (lezione del benchmark). La metrica è PSNR/MSE per fotogramma, calcolata dall'encoder stesso (`kVTCompressionPropertyKey_CalculateMeanSquaredError`) o con Accelerate/Metal, con soglie tarate offline sul VMAF (§7.2);
  - se il controllo fallisce, si ritenta con qualità più alta; dopo il secondo fallimento il video viene lasciato com'è.
- **RF-10:** se il file compresso non è almeno il 15% più piccolo, scartarlo e lasciare l'originale.

### 6.5 Metadati (requisito critico)

- **RF-11:** il nuovo asset deve avere, verificati dopo la creazione:

| Metadato | Come | Verifica |
|---|---|---|
| Data/ora di ripresa (istante assoluto) | `PHAssetCreationRequest.creationDate` + `com.apple.quicktime.creationdate` nel file | uguale entro 1 s |
| **Fuso orario** (ora locale mostrata) | metadato QuickTime con offset (vedi §11, rischio R1) | stesso offset dell'originale |
| Posizione GPS | `creationRequest.location` + `com.apple.quicktime.location.ISO6709` | uguale entro 1e-4° |
| Nome file originale | `PHAssetResourceCreationOptions.originalFilename` | uguale |
| Preferito, nascosto | `isFavorite`, `isHidden` | uguali |
| Album (anche in cartelle) | `PHAssetCollectionChangeRequest.addAssets` | stesso insieme di album |
| Titolo, didascalia, parole chiave | API disponibili o metadati nel file (vedi R2) | uguali |
| Marca/modello (Make/Model/Software) | metadati QuickTime nel file | presenti |

- **RF-12:** marcare il file compresso (es. un tag QuickTime `com.<app>.processed = <uuid originale>`) per riconoscerlo e non ricomprimerlo.
- **Perdite accettate e da dichiarare all'utente:**
  - volti/persone riconosciuti nei video, che Foto ricalcola da solo;
  - data di aggiunta alla libreria;
  - metadati Dolby Vision, per cui il video resta HDR HLG;
  - commenti e "mi piace" negli album condivisi (esclusi comunque).

### 6.6 Sostituzione e pulizia

- **RF-13:** **registro persistente** (SQLite) con: uuid originale, uuid nuovo, stato, dimensioni prima/dopo, esiti dei controlli, errori. È la fonte di verità per riprendere il lavoro e per la pulizia.
- **RF-14:** in modalità *Revisione manuale* gli originali sostituiti vengono aggiunti all'album "<App> — Originali sostituiti".
- **RF-15 — Eliminazione automatica (default):**
  - **Cosa si elimina:** un originale è eliminabile **solo** se la sua copia compressa ha superato tutti i controlli RF-9 (qualità) e RF-11 (metadati riletti da Foto), ed è registrata nel log come `verified`. Con un controllo fallito, nessuna eliminazione.
  - **Come:** con `PHAssetChangeRequest.deleteAssets`, in **un'unica richiesta per tutti gli originali verificati**. Gli originali finiscono in "Eliminati di recente" e restano recuperabili per 30 giorni.
  - **Vincolo di macOS:** ogni `deleteAssets` mostra una conferma di sistema che nessuna app può saltare (né dovrebbe: è una garanzia per l'utente). Per renderla di fatto automatica:
    1. **un solo clic per lavoro:** gli originali verificati si accumulano e la conferma compare **una sola volta**, a fine lavoro, con il totale ("Eliminare 2.742 video? Verranno spostati in Eliminati di recente");
    2. **lavoro notturno:** se l'utente non è al Mac, la richiesta resta in attesa senza bloccare nulla; al ritorno trova un unico dialogo, con una notifica che lo avvisa;
    3. **lotti di sicurezza:** opzionalmente, una conferma ogni N GB (es. 20 GB), così lo spazio si libera progressivamente;
    4. **spike R10:** verificare se la conferma si può chiedere all'inizio, raccogliendo il consenso prima del lavoro (non risulta possibile con API pubbliche).
  - **Svuotamento di "Eliminati di recente":** **non** fa parte dell'automazione. Nessuna API pubblica lo consente, ed è l'ultima rete di sicurezza dell'utente. L'app lo spiega e offre il pulsante per aprire la vista.
- **RF-16:** funzione "Annulla": per gli originali ancora presenti (o in Eliminati di recente), eliminare il compresso e rimettere l'originale negli album.

### 6.7 Concorrenza e robustezza

- **RF-17:** osservare le modifiche alla libreria (`PHPhotoLibraryChangeObserver`). Se un originale cambia o sparisce durante il lavoro (es. un'altra app di compressione è attiva), saltarlo e segnalarlo.
- **RF-18:** prevenire lo stop del sistema durante il lavoro (`ProcessInfo.beginActivity`) e mettere in pausa automaticamente se il Mac va a batteria sotto il 20% (configurabile).
- **RF-19:** il lavoro deve sopravvivere alla chiusura dell'app, riprendendo all'avvio successivo dal registro.

---

## 7. Dettagli tecnici

### 7.1 Stack

| Componente | Scelta | Motivo |
|---|---|---|
| Linguaggio/UI | Swift + SwiftUI, macOS 14+ | nativo, Apple Silicon |
| Accesso libreria | **PhotoKit** | API pubblica e stabile; permette di creare asset, gestire album ed eliminare con conferma |
| Encoder | **AVFoundation + VideoToolbox** (HEVC HW) | veloce, zero dipendenze esterne: l'app è un singolo `.app` senza binari da distribuire (ffmpeg/x265 aggiungerebbero peso e vincoli di licenza GPL) |
| Metriche qualità | SSIM implementato con Accelerate/Metal su fotogrammi campione | niente dipendenze esterne |
| Persistenza | SQLite (GRDB) o SwiftData | registro dei job e ripresa |

> Il prototipo usa osxphotos + ffmpeg + exiftool + AppleScript. Va bene per validare, ma **non è adatto al prodotto**:
> - AppleScript non può eliminare elementi;
> - il download via AppleScript è lento e fallisce in silenzio sui file grandi;
> - ffmpeg con x265 ha problemi di licenza;
> - osxphotos legge il database interno di Foto, che non è un'API pubblica.

### 7.2 Controllo della qualità (VideoToolbox, qualità costante)

Decisione: **solo VideoToolbox**. x265 risparmierebbe un altro 13–30 % e AV1 un altro 30–50 %, ma richiedono dipendenze esterne (x265 è GPL) e AV1 non è riproducibile su tutti i dispositivi Apple. Dati in [docs/ricerca-codec.md](docs/ricerca-codec.md).

- **Modalità:** qualità costante (`kVTCompressionPropertyKey_Quality`, 0–1), mai bitrate fisso. Il bitrate fisso è risultato il peggiore: 40 % dello spazio per VMAF 91 su 1080p60, minimo 61 nelle scene difficili.
- **Ricerca per video:** la scala di `Quality` cambia molto tra sorgenti. Con lo stesso valore 0,55 si ha VMAF 89,5 su 1080p60 H.264 e 97,3 su 1440p30; sul 4K HDR 0,55 produce un file più grande dell'originale. Quindi:
  1. si codifica un campione (es. 3 tratti da 5 s) con un valore iniziale per classe di sorgente;
  2. si misura la qualità (RF-9) e si aggiusta il valore con una ricerca binaria, al massimo 4 passate (VideoToolbox è 4–6× tempo reale, quindi il costo è basso);
  3. si codifica il video intero con il valore trovato.
- **Obiettivo:** qualità "visivamente trasparente", equivalente a VMAF ≈ 93 (preset *Bilanciata*). *Massima* corrisponde a ≈ 96, *Massimo risparmio* a ≈ 90.
- **Pavimento di qualità per preset (taratura del 6/12/2026):** il PSNR da solo non segue il VMAF su tutte le sorgenti (su un 1080p60 38 dB valgono VMAF ~84), quindi la ricerca parte da un pavimento (*Bilanciata*: SDR 0,58, HDR 0,40) e sale solo se il PSNR è sotto soglia (SDR 38 dB, HDR 36,5 dB). Tabella completa in [docs/ricerca-codec.md](docs/ricerca-codec.md#taratura-psnr--vmaf-di-videotoolbox-6122026).
- **Valori iniziali per classe** (dal benchmark, da affinare):

| Classe | Valore iniziale `Quality` |
|---|---|
| SDR 1080p/1440p, 30 o 60 fps | 0,58 |
| SDR ≤ 720p | 0,60 |
| HDR 10 bit (HLG / Dolby Vision) | 0,40 |

- **Uscita:**
  - profilo Main10 + HLG + `HDRMetadataInsertionMode = Auto` per sorgenti HDR, Main per SDR;
  - da provare `kVTCompressionPreset_ConsistentQuality` (macOS 27), che potrebbe sostituire la ricerca manuale.
- **Soglia di convenienza (RF-10):** se dopo la ricerca il file supera l'85 % dell'originale, si lascia l'originale.

### 7.3 Pipeline per singolo video

```
selezione → download originale → probe (fps, rotazione, HDR, range)
  → encode HEVC (timestamp originali) → copia metadati QuickTime
  → controllo qualità (durata, fotogrammi, SSIM)
  → crea nuovo asset (data, GPS, nome, preferito)
  → aggiungi agli album → verifica metadati letti da Foto
  → registra nel log → aggiungi originale all'album "Originali sostituiti"
  → cancella i temporanei
```

- **Parallelismo:** download e encode su code separate (es. 3 download, 2 encode in parallelo).

---

## 8. Requisiti non funzionali

- **Privacy.**
  - Nessuna telemetria sui contenuti; solo analytics anonime opzionali (opt-in), come conteggi e GB risparmiati.
  - Nessun upload, salvo la normale sincronizzazione di iCloud Foto.
  - Privacy policy chiara.
- **Sicurezza dei dati.** Automatico non vuol dire senza rete di sicurezza:
  - si elimina solo ciò che è stato verificato;
  - tutto resta annullabile per 30 giorni ("Eliminati di recente" + RF-16);
  - c'è un registro completo di ogni sostituzione.
- **Prestazioni.**
  - Analisi in meno di 60 s su 50.000 elementi.
  - Compressione ≥ 3× tempo reale su 1080p60 con M1.
  - UI sempre reattiva.
- **Accessibilità.** VoiceOver, Dynamic Type, contrasto.
- **Localizzazione.** Italiano e inglese al lancio.

---

## 9. Distribuzione: open source su GitHub

L'app **non** va sul Mac App Store: è un progetto **open source pubblicato su GitHub**.

### Repository

- **Codice:** pubblico, licenza **MIT** (da confermare, §13).
- **README:**
  - cosa fa e quanto si risparmia, con i numeri della fase 0;
  - GIF dimostrativa;
  - garanzie sui metadati;
  - FAQ ("perché serve l'accesso completo a Foto", "cosa succede se si interrompe", "come annullare").
- **Issue template:** per segnalare un video saltato o un metadato perso, chiedendo solo dati tecnici (codec, risoluzione, fps, HDR), mai i video.
- **CONTRIBUTING** e **CHANGELOG**.

### Rilascio

- **GitHub Releases:** `.dmg` (o `.zip`) per ogni versione, con le note di rilascio.
- **Build automatica:** GitHub Actions su runner macOS. Compila, esegue i test e allega l'artefatto alla release quando si crea un tag `vX.Y.Z`.
- **Firma e notarizzazione:**
  - **con Developer ID** (Apple Developer Program, 99 €/anno), *consigliato*:
    - l'app si apre con un doppio clic;
    - il permesso di accesso a Foto resta valido tra un aggiornamento e l'altro. macOS lega il permesso all'identità della firma; con la firma ad-hoc ogni nuova versione è "un'app diversa" e il permesso va ridato;
  - **senza account**, firma ad-hoc:
    - gratis, ma Gatekeeper blocca la prima apertura (tasto destro → Apri, oppure `xattr -dr com.apple.quarantine`);
    - il permesso a Foto va riconcesso a ogni aggiornamento;
    - va spiegato chiaramente nel README.
- **Homebrew:** cask `brew install --cask rollzipper`, prima in un tap personale e poi, con abbastanza utenti, in `homebrew/cask`.
- **Aggiornamenti:** controllo all'avvio dell'ultima release via API GitHub, con un avviso "nuova versione disponibile". In seguito si può passare a Sparkle con un appcast generato dalla CI.

### Sostenibilità

- **Gratis**, senza limiti e senza versione Pro.
- Eventuali **GitHub Sponsors** o donazioni, citati nel README e nella schermata finale ("Hai recuperato 51 GB").

### Promozione

- Pagina GitHub Pages con stima del risparmio e confronto con le alternative.
- Post su Reddit (r/macapps, r/iCloud), Hacker News (Show HN), Product Hunt.

---

## 10. Metriche di successo

| Metrica | Obiettivo |
|---|---|
| Video compressi senza errori di metadati | ≥ 99,9% (verificati automaticamente) |
| Video saltati per errore | < 2% |
| Issue "ho perso dati" | 0 |
| Download dalle release / installazioni Homebrew | da monitorare (API GitHub) |
| Stelle GitHub | 500 nel primo anno (indicativo) |

---

## 11. Rischi e punti da validare (spike tecnici prima dello sviluppo)

> **Aggiornamento 6/12/2026 — fase 0 completata:** R1, R2, R3 risolti e R4 migliorato con API pubbliche. Dettagli in [docs/fase0-risultati.md](docs/fase0-risultati.md).

| # | Rischio | Evidenza dal prototipo | Mitigazione / spike |
|---|---|---|---|
| R1 | **Fuso orario**: Foto ha assegnato al video importato il fuso del Mac invece di quello originale, pur con `CreationDate` con offset nel file | osservato; corretto con `osxphotos timewarp`, che scrive nel DB interno | Spike: verificare quali metadati QuickTime fanno sì che PhotoKit legga il fuso corretto (`com.apple.quicktime.creationdate` con offset, `location.ISO6709`, ordine dei metadati). Se non c'è soluzione con API pubbliche, la data resta corretta come istante (l'ordinamento non cambia) ma l'ora mostrata può differire: va dichiarato. |
| R2 | Titolo/didascalia/parole chiave non hanno setter pubblici in PhotoKit su macOS | da verificare | Spike: scriverli nel file (XMP/QuickTime) prima dell'import e verificare che Foto li legga. |
| R3 | GPS non letto subito da Foto dopo l'import | osservato (riapplicato via script) | Impostare sempre `creationRequest.location` esplicitamente. |
| R4 | Download da iCloud lento o fallito senza errore | 2 video su 5 non scaricati al primo tentativo; 1 mai | PhotoKit + retry + registro dei saltati; con molti fallimenti suggerire di attivare "Scarica originali" in Foto. |
| R5 | Frame rate variabile → audio fuori sync | osservato con ffmpeg di default | Requisito RF-8; test automatico su video lunghi. |
| R6 | Altre app di compressione attive in contemporanea | osservati 2 video aggiunti da un'altra app durante il test | RF-17. |
| R7 | Fiducia: un'app scaricata da GitHub che chiede accesso completo a Foto ed elimina video | — | Codice aperto e verificabile, build riproducibili dalla CI, firma e notarizzazione Developer ID, nessuna connessione di rete salvo il controllo aggiornamenti (dichiarato), modalità prova. |
| R10 | Eliminazione "completamente automatica" impossibile senza alcun clic: PhotoKit mostra sempre la conferma di sistema; AppleScript non può eliminare; scrivere nel DB di Foto è fuori discussione | AppleScript non elimina (verificato nel prototipo) | Una sola conferma aggregata a fine lavoro (RF-15). Comunicarlo onestamente come "un clic alla fine". |
| R8 | Lo spazio **locale** non cala subito (su iCloud invece la quota scende: gli elementi in "Eliminati di recente" non contano) | documentazione Apple, docs/ricerca-codec.md §7 | Spiegarlo nella UI di pulizia, con un pulsante che apre Foto. |
| R11 | **Libreria foto condivisa di iCloud**: PhotoKit non espone con API pubblica se un asset appartiene alla Libreria condivisa (`.typeCloudShared` copre solo gli Album condivisi). Eliminare un video della Libreria condivisa lo toglie a tutti i partecipanti | revisione Codex della fase 1 | Da risolvere prima del rilascio: spike su un account con Libreria condivisa per trovare un segnale affidabile; nel frattempo avviso esplicito nella UI e consiglio di filtrare "Libreria personale" in Foto. |
| R12 | Titolo, didascalia e parole chiave inseriti **solo in Foto** (non nel file) non sono leggibili né scrivibili con API pubbliche: la copia può perderli senza che l'app lo rilevi | revisione Codex della fase 1 (collegato a R2) | Spike: verificare se Foto li espone nei metadati del file esportato (`PHAssetResource`) o via AppleScript in lettura; altrimenti dichiararlo nella UI e nella documentazione. |
| R9 | Libreria molto grande (100k+) o disco quasi pieno | — | Lotti e soglia temporanei (RF-6); verifica dello spazio prima di iniziare. |

---

## 12. Roadmap

| Fase | Contenuto |
|---|---|
| **0 — Spike** (1–2 settimane) | R1, R2, R3 con PhotoKit; encoder AVAssetWriter con VFR, HDR e rotazione |
| **1 — MVP** | analisi, prova, compressione, registro, eliminazione automatica degli originali verificati (conferma unica), modalità revisione manuale |
| **2 — Beta** (pre-release GitHub) | 20–50 utenti con librerie reali; segnalazioni via issue; misurare errori e saltati |
| **3 — Lancio 1.0** | release GitHub firmata e notarizzata, cask Homebrew, README e pagina GitHub Pages, annuncio |
| **v1.x** | slow-motion/time-lapse, video modificati (preservando la modifica), pianificazione notturna |
| **v2** | foto JPEG → HEIC, rilevamento duplicati e foto simili, app iPhone come "telecomando" |

---

## 13. Domande aperte

1. ~~Nome definitivo~~: **RollZipper** (8/12/2026). Resta da verificare il marchio.
2. Licenza: MIT (massima libertà) o GPL-3.0 (le versioni derivate restano aperte)? Con solo framework Apple nessuna delle due è imposta.
3. Iscriversi all'Apple Developer Program (99 €/anno) per firma e notarizzazione, o partire con firma ad-hoc?
4. Repository personale o organizzazione GitHub dedicata?
5. Requisito minimo: macOS 14 o 15?

---

## Allegato A — Prototipo

Gli script del prototipo sono nella cartella `prototipo/`:

- `analyze.py`, `est.py`: analisi della libreria e stima del risparmio (sull'export JSON di osxphotos);
- `compress.py`: compressione HEVC VideoToolbox con preservazione di VFR, HDR e metadati;
- `import_one.py`: import in Foto, riapplicazione dei metadati e verifica di data/GPS/fuso.

Sono una **prova di fattibilità** e non vanno usati come base del codice di produzione (vedi §7.1).
