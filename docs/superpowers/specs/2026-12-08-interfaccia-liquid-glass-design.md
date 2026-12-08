# Nuova interfaccia: barra laterale, Liquid Glass, colori dell'icona

Data: 2026-12-08 · Stato: approvato in conversazione, in attesa di revisione del documento

## Perché

L'app deve sembrare un'app nativa dei Mac recenti: finestra con barra laterale come Foto e Musica, materiale
Liquid Glass, colori presi dall'icona. Durante i lavori l'utente vuole **vedere i video** (miniature), e dopo una
prova vuole **giudicare la qualità nell'app**, confrontando originale e copia sullo stesso fotogramma.

## Obiettivi

- Finestra unica con `NavigationSplitView`: barra laterale di vetro e contenuto a destra.
- Liquid Glass vero su macOS 26 e successivi, ripiego con materiali traslucidi su macOS 14–15. **Versione minima
  invariata: macOS 14.**
- Palette dell'icona (cremisi, oro, crema) con varianti chiara e scura.
- Miniature dei video in tutte le sezioni a griglia, prese da Foto **senza scaricare nulla da iCloud**.
- Confronto originale/copia nella sezione Prova, con due viste (affiancata e a tendina) scelte dall'utente.

## Non obiettivi

- Nessun cambiamento alla pipeline di compressione, alla verifica, al registro, all'eliminazione: l'interfaccia
  usa `AppModel` com'è, aggiungendo solo lo stato che serve alla vista (sezione selezionata, miniature, confronto).
- Nessun cambio della versione minima di macOS.
- Nessuna funzione nuova oltre a quelle elencate qui.

## Da evitare (sarebbe un fallimento anche se funziona)

- Avvisi di sicurezza nascosti o resi meno visibili di oggi: libreria condivisa di iCloud, titoli scritti in Foto,
  spazio iCloud pieno, originali da recuperare.
- Una scelta su cosa fare degli originali presa senza vedere l'avviso sullo spazio iCloud pieno.
- Miniature che fanno partire download da iCloud.
- Interfaccia lenta con librerie grandi (migliaia di video): le griglie devono caricare le miniature solo quando
  sono visibili.
- Un confronto in cui originale e copia mostrano fotogrammi diversi.

## Vincoli

- SwiftUI, come oggi; progetto generato con XcodeGen (`project.yml`, rigenerare con `xcodegen generate` quando si
  aggiungono file). SDK attuale: macOS 27.
- Le API di Liquid Glass (`glassEffect`, `GlassEffectContainer`, stili di pulsante `.glass`/`.glassProminent`)
  esistono solo da macOS 26: ogni uso sta dietro `if #available(macOS 26, *)`.
- Testi in italiano, come oggi.
- I test esistenti (65) devono continuare a passare.

## Approcci considerati

**Parte grafica:** una sola strada sensata, SwiftUI con un piccolo strato di compatibilità (vetro vero da
macOS 26, materiali sotto). AppKit (`NSSplitViewController`, `NSGlassEffectView`) darebbe più controllo ma
riscriverebbe un'app tutta SwiftUI, senza vantaggi per l'utente.

**Confronto originale/copia** (scelta dell'utente: **B**):

- A · Due `AVPlayer` sincronizzati sullo stesso orologio, tendina come maschera. Veloce da fare, ma in
  riproduzione possono sfasarsi di un fotogramma; il passo-passo va comandato su due player.
- **B · Un solo `AVPlayer`** su una `AVMutableComposition` con le due tracce video sulla stessa linea del tempo,
  e un compositore personalizzato (`AVVideoCompositing` + Core Image) che le disegna affiancate o divise dalla
  tendina, con lo zoom. Stesso fotogramma per costruzione, in riproduzione, in pausa e passo passo. Più codice.
- C · Solo fotogrammi fermi (`AVAssetImageGenerator`). Preciso ma senza movimento, dove la compressione si
  nota di più.

## Come è fatta

### Struttura della finestra

Le schermate che vengono prima della libreria restano a tutta finestra, come oggi: permesso a Foto, permesso
negato, analisi in corso. Diventano una **scheda di vetro centrata con l'icona dell'app**.

Dopo l'analisi la finestra è un `NavigationSplitView`:

**Barra laterale** (con i conteggi a destra di ogni voce, dove hanno senso):

- *Libreria*: Panoramica · Da comprimere (n) · Esclusi (n)
- *Lavori*: Prova (n) · In corso (n fatti/totale, solo mentre c'è un lavoro) · Completati · Originali da rivedere

**Toolbar:** a sinistra la qualità (segmentato: Bilanciata, Massima, Risparmio); a destra "Prova" e
"Comprimi…" (cremisi, prominente). Durante un lavoro i pulsanti di avvio sono disattivati e c'è "Pausa".

Quando parte un lavoro la selezione passa a "In corso"; quando finisce, a "Prova" (se era una prova) o a
"Completati". La sezione selezionata non deve rompere i flussi di oggi guidati da `AppModel.phase`
(`running`, `paused`, `finished`): la fase decide cosa è possibile, la barra laterale solo cosa si guarda.

**Analisi dopo la prima** *(scelta di chi ha scritto il documento)*: solo la prima analisi all'avvio usa la scheda
a tutta finestra. Le successive avvengono **dentro la finestra con la barra laterale**: le sezioni restano
visibili, un indicatore di avanzamento compare nella toolbar, i conteggi si aggiornano alla fine. Partono da:
"Rianalizza" (toolbar, sempre disponibile fuori da un lavoro) e automaticamente alla fine di ogni lavoro, così
Panoramica e "Da comprimere" non restano vecchi. Questo richiede in `AppModel` di distinguere la prima analisi
dalle successive (per esempio un flag `hasLibrary`), senza cambiare cosa fa `scan()`.

**Pulsanti di avvio per fase:** abilitati in `ready` e `finished` (da `finished` si passa a `ready` con
l'analisi automatica di fine lavoro, prima di poter ripartire); disabilitati in `running` e durante
un'analisi; in `paused` disabilitati, perché c'è "Riprendi" (ripartire da capo spostando i video in coda è il
comportamento di oggi solo passando dall'analisi, e resta così: "Rianalizza" in pausa riporta a `ready`).

**Avvisi:** quello rosso sugli originali da recuperare (`originalsToRecover`) resta rosso e in cima al
contenuto, in ogni sezione. Gli altri (nuova versione, messaggi di `model.message`) diventano barre di vetro
in fondo al contenuto. Il lavoro rimasto a metà (`resumable`) è una barra di vetro con "Riprendi" in cima alla
Panoramica.

### Sezioni

- **Panoramica:** riquadri di vetro (video nella libreria, da comprimere, spazio recuperabile stimato in
  cremisi); "I più pesanti" con miniature e peso prima → dopo stimato; un riquadro "Avvertenze" sempre visibile
  (Libreria condivisa di iCloud, titoli/didascalie/parole chiave scritti in Foto) che si espande per il testo
  completo di oggi.
- **Da comprimere:** griglia di miniature dei video idonei, con peso e risparmio stimato; ordinamento per peso
  (predefinito) o data.
- **Esclusi:** griglia divisa per motivo (`SkipReason`), con il nome del motivo come intestazione.
- **Prova:** griglia dell'ultima prova locale, con peso prima → dopo e percentuale. Si ricostruisce dal registro,
  senza dati nuovi in Core *(scelta di chi ha scritto il documento)*: i job `checkedLocally` i cui due file
  esistono ancora (la cartella si svuota a ogni prova, quindi restano solo quelli dell'ultima); il loro lotto è
  "l'ultima prova", e da lì si prendono anche i saltati e i falliti. Se un video della prova finisce poi in un
  lavoro definitivo esce dalla Prova: va bene così; ogni miniatura ha "Confronta". In cima, "Mostra nel Finder" sulla cartella della prova e
  una riga che ricorda che la cartella si svuota alla prova successiva. Video saltati o falliti della prova
  visibili con il motivo.
- **In corso:** barra d'avanzamento (fatti/totale, spazio risparmiato finora) e griglia del lotto:
  - fatto: segno ✓ verde e percentuale risparmiata;
  - in lavorazione: anello d'oro con l'avanzamento della fase e il nome della fase (da `model.live`);
  - in coda: miniatura sbiadita;
  - saltato: segno grigio con il motivo breve; fallito: segno arancione.
  Clic su una miniatura: popover con i dettagli (peso prima/dopo, qualità, PSNR, nota di errore o salto).
  In pausa la stessa sezione mostra "Riprendi" al posto di "Pausa".
  **Attenzione:** l'avanzamento di oggi conta come completati solo verified/originalDeleted/skipped/failed e
  dimentica `checkedLocally` (in una prova locale mostra 0): il conteggio nuovo deve includerlo.
- **Completati:** griglia dei video compressi e verificati, il lotto più recente in cima. Per il lotto finito ci
  sono le azioni di oggi: "Elimina N originali verificati…" (lavoro definitivo) e il riepilogo dello spazio
  liberato o liberabile; testo e avvisi sull'eliminazione identici a oggi.
- **Originali da rivedere:** quanti originali sono nell'album "Originali sostituiti" e un pulsante "Apri in
  Foto", con la spiegazione di oggi.

### Avvio del lavoro

"Comprimi…" apre un **foglio di conferma**: quanti video, peso prima → dopo stimato, qualità scelta, e la scelta
su cosa fare degli originali (album da rivedere / eliminazione con un'unica conferma), con subito sotto **tutti e
tre gli avvisi di oggi**: spazio iCloud pieno, Libreria condivisa di iCloud, titoli/didascalie/parole chiave
scritti in Foto (con l'indicazione di scegliere l'album se li usi). Annulla / Comprimi. La scelta degli originali esce dalla schermata principale e vive
solo qui (resta salvata in `model.settings.deleteMode` come oggi). "Prova" parte senza foglio, come oggi.

### Miniature

`PHCachingImageManager` con `isNetworkAccessAllowed = false` (mai download da iCloud), dimensione adatta alla
cella e al fattore di scala dello schermo, caricate quando la cella appare (`LazyVGrid`) e annullate quando
sparisce. Se la miniatura non c'è, un riquadro neutro con l'icona del video. La durata del video in basso a
destra della miniatura, come in Foto.

### Confronto

Finestra a parte (o foglio grande) aperta da "Confronta" su un video della Prova; usa `localOriginalPath` e
`localCopyPath` del job.

- Un `AVPlayer` su una `AVMutableComposition` con le due tracce video inserite da tempo zero (la verifica
  garantisce stessi tempi e stessa geometria) e l'audio dell'originale.
- Compositore `AVVideoCompositing` con Core Image: legge i due fotogrammi dello stesso istante, applica la
  rotazione (`preferredTransform`) e disegna:
  - **affiancati:** originale a sinistra, copia a destra;
  - **tendina:** un'immagine sola, originale a sinistra della linea d'oro e copia a destra; la linea si trascina.
- Zoom (1×, 2×, 4×) con spostamento trascinando; lo stesso punto ingrandito su entrambe le immagini.
- Controlli in una barra di vetro: play/pausa, fotogramma precedente/successivo, barra temporale, zoom,
  selettore affiancati/tendina. In alto: nome, peso prima → dopo con percentuale, PSNR medio.
- Spostando la tendina o lo zoom in pausa il fotogramma va ridisegnato subito.
- I video HDR si vedono **in HDR vero** sugli schermi che lo supportano (EDR: luci oltre il bianco), con il
  compositore e il livello del player in formato e spazio colore estesi; sugli schermi SDR il sistema li adatta.
  *(Scelta di chi ha scritto il documento: con una conversione in SDR gli artefatti nelle luci, dove la
  compressione HDR sbaglia di più, non si vedrebbero.)* I video SDR restano SDR.

### Palette

Nell'asset catalog, con varianti chiara e scura:

| Nome | Chiaro | Scuro | Uso |
|---|---|---|---|
| Cremisi | `#9E1B2A` | più acceso, leggibile sul bordeaux | colore d'accento, pulsanti principali, risparmi |
| Oro | `#E0A526` | `#F0C25A` | avanzamento, anelli, linea della tendina, selezione in scuro |
| Crema | `#F3E6D3` (sfondo a sfumatura) | bordeaux scuro `#1A0E10`–`#3A1C21` | sfondo della finestra |

Il colore d'accento dell'app diventa il cremisi. Il vetro può avere una leggera tinta della palette, senza
coprire lo sfondo.

### Strato di compatibilità

Un modificatore unico per le superfici di vetro (riquadri, barre, scheda iniziale) e uno per i pulsanti: da
macOS 26 `glassEffect` / stili `.glass`; sotto, `.regularMaterial` con bordo chiaro sottile e stili `bordered` /
`borderedProminent` con la tinta della palette. Le viste non chiamano mai le API di vetro direttamente.

### Organizzazione del codice

Le viste si spostano da `OSxPhotoCompressorApp.swift` a file separati sotto `Sources/App/Views/` (uno per
sezione, più componenti condivisi: griglia di miniature, riquadro numerico, barra d'avviso, confronto). Il
compositore del confronto e il caricatore di miniature in file propri.

## Lasciato a chi costruisce

- Dimensioni esatte di celle, spaziature, raggi; numero di colonne della griglia (adattivo alla larghezza).
- Se il confronto è una finestra separata o un foglio: conta che sia grande e ridimensionabile.
- Come aggiornare la griglia "In corso" senza ricaricare le miniature a ogni evento della pipeline.
- Test: unità per la geometria del compositore (tendina, zoom, affiancati, rotazione) e per il conteggio
  dell'avanzamento; il resto si controlla avviando l'app.
