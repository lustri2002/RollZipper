# Fase 1: revisione di Codex e correzioni (6/12/2026)

Revisione statica di tutte le modifiche della fase 1 (diff da `d7d3aa8`), eseguita con Codex CLI, modello `gpt-6.2-sol`, in sola lettura. Ogni punto è stato verificato sul codice prima di correggerlo.

## Corretti

| # | Problema | Correzione |
|---|---|---|
| C1 | La pulizia agiva su **tutti** i verificati, anche di lavori precedenti | Ogni lavoro ha un lotto (`Job.batch`); eliminazione, raccolta, avanzamento e ripresa agiscono solo sul lotto corrente |
| C2 | Eliminazione basata su una verifica scaduta (copia cancellata dall'utente, originale modificato dopo l'analisi) | `OriginalsCleaner` ricontrolla subito prima: copia ancora presente e originale ancora sostituibile; gli altri tornano "falliti" con il motivo. Le esclusioni (modificato, slow motion, condiviso…) si ricontrollano anche all'inizio di ogni video. Si segnano come eliminati solo gli asset davvero inviati a PhotoKit |
| C3 | Verifica dei metadati permissiva | Data presente nell'originale e assente nella copia = errore; album confrontati per identificatore (non per titolo); confronto di **tutti** i metadati del contenitore (data con fuso, GPS ISO 6709, marca/modello, software…) |
| C5 | Controllo finale: solo la media PSNR, 100 dB con zero fotogrammi, audio accorciato non rilevato | Media **e** 5° percentile; zero fotogrammi = errore; durata e inizio di **ogni** traccia; profondità, range e primari del colore |
| I1 | La pausa portava a "completato" e poteva chiedere l'eliminazione | `run()` distingue pausa e completamento; nuova schermata di pausa; nessuna eliminazione in pausa; ripresa del lotto interrotto all'avvio |
| I2 | Copia creata ma non registrata (crash o verifica fallita) → duplicato al nuovo tentativo | L'id della copia si registra subito dopo l'import; un nuovo tentativo riverifica quella copia invece di crearne un'altra |
| I3 | Registro che diverge dal disco; registro illeggibile sovrascritto | Le modifiche entrano in memoria solo dopo il salvataggio riuscito; un registro illeggibile viene messo da parte (`jobs.corrotto-….json`) e segnalato |
| I4 | Doppio avvio dello stesso video | La fase cambia prima del primo `await`; passaggio atomico `pending → running` (`JobStore.claim`) |
| I5 | Album di prova duplicati; video verificati in prova non adottabili dal lavoro definitivo | Album risolto una volta per lavoro; i verificati in prova vengono adottati dal lotto definitivo senza ricodificare |
| I6 | Confronto con fotogrammi sfasati o formati diversi | Un solo formato pixel per entrambi i file; controllo del timestamp di ogni coppia; dimensioni identiche obbligatorie |
| I7 | La ricerca saltava pavimento e ultima prova; nessuna seconda codifica | Passi limitati a pavimento e tetto; partenza dal pavimento; se la verifica di qualità fallisce, seconda codifica a q + 0,06 (RF-9) |
| I8 | La stima dai campioni scartava video convenienti | Pre-scarto solo se la stima supera l'originale; la soglia dell'85 % si applica al file vero |
| I9 | 10 bit full range letto come video range | Formato pixel scelto per profondità **e** range |
| I11 (parte) | Download fallito al primo errore | Tre tentativi con attesa crescente |
| I12 (parte) | Video nascosti esclusi; soglia di selezione 0,85 invece di 1,25× | `includeHiddenAssets` in analisi e nelle riletture; selezione con 1,25× (§6.2) |
| m1, m2 | Avanzamento e risparmio sbagliati | Conteggi sul lotto; "risparmio potenziale" finché gli originali esistono |

Test: 27 (unitari + integrazione su video reali), tutti verdi.

## Aperti (dopo la fase 1)

| # | Problema | Dove |
|---|---|---|
| C4 | Libreria foto condivisa di iCloud non rilevabile con API pubbliche | SPEC §11 R11 |
| C3 (parte) | Titolo/didascalia/parole chiave inseriti solo in Foto | SPEC §11 R12 |
| I10 | La taratura (`calibrate_vt.py`) media i PSNR in dB e usa il minimo; l'app media in MSE e usa il 5° percentile. Le soglie vanno ricalcolate con la stessa aggregazione e alla risoluzione nativa | docs/ricerca-codec.md §Taratura |
| I12 | Stima per 60 fps e HDR in analisi (PhotoKit non li espone senza scaricare) | RF-3 |
| I13 | Filtri del piano, confronto affiancato, funzione Annulla | §5.3–6, RF-16 |
| m3 | Pausa automatica con batteria sotto il 20 % | RF-18 |

## Seconda revisione (verifica delle correzioni)

Codex ha confermato I4, I11 (parte) e m1, e ha trovato problemi residui o nuovi, corretti così:

| # | Problema | Correzione |
|---|---|---|
| C1 | Un verificato di un lavoro definitivo (es. revisione manuale) veniva adottato dal lavoro successivo ed eliminato | Si adottano solo le copie verificate **in prova**, e solo da un lavoro definitivo |
| C2 | Album aggiunti all'originale o modifiche alla copia dopo la verifica | Subito prima dell'eliminazione si confronta lo stato attuale: album (per id), preferito, nascosto, durata, copia non modificata |
| C3 | Metadati con lo stesso identificatore in più lingue | Confronto di multinsiemi identificatore + lingua + valore |
| C5 | Traccia audio che inizia prima e finisce prima | Confronto anche della fine di ogni traccia |
| P1 | Traccia di commento disabilitata che diventa abilitata | Abilitazione e lingua copiate dal sorgente e verificate |
| P1 | La ripresa usava le impostazioni a schermo (es. eliminazione automatica invece di revisione manuale) | Impostazioni salvate per lotto (`batches.json`) e usate alla ripresa |
| P1 | Due finestre → pulizia sul lotto sbagliato | Una sola finestra; analisi non rientrante; la pulizia usa il lotto dell'esecuzione appena conclusa |
| P2 | Lotto dichiarato concluso con un video ancora "running" | Concluso solo se tutti i video sono in uno stato finale |
| P2 | Registro a metà dopo l'eliminazione | Esito dell'eliminazione salvato in un'unica scrittura |
| I1 | Pausa cliccata prima che la pipeline esistesse | La richiesta di pausa si registra subito e si applica all'avvio |
| I2 | Copia riusata senza controllo di qualità | La qualità si registra con l'id della copia; il riuso richiede che rispetti il preset attuale |
| I3 | Registro illeggibile che non si riesce a spostare | Scritture bloccate e messaggio esplicito |
| I5 | Album di prova non risolto → album duplicati | Senza album il lavoro non parte |
| I6 | Campione sfasato di un fotogramma; coppie senza immagine | Scarto atteso = inizio dell'intervallo (entro mezzo fotogramma); coppia senza immagine = errore |
| I7 | Seconda codifica impossibile a q = 0,90 | Il secondo tentativo può arrivare a 1,0 |
| I8 | Pre-scarto troppo severo | Si scarta prima della codifica solo se la stima supera l'originale del 15 % |
| I9 | Il comparatore ignorava il full range | Stessa scelta di profondità e range del transcoder |
| I12 | Uguaglianza a 1,25× ammessa | Confronto stretto |
| m2 | Originale rimosso dall'utente contato come risparmio potenziale | Segnato come rimosso fuori dall'app |

Test: 32, tutti verdi.

## Prova end-to-end (6/12/2026, preset Bilanciata, nessuna eliminazione)

| Video | Originale | Copia | q | PSNR medio / p5 | Esito |
|---|---|---|---|---|---|
| Video D (4K HDR) | 500,3 MB | 220,9 MB (44 %) | 0,40 | 36,7 / 34,3 dB | verificato |
| Video E (HDR) | 728,0 MB | 79,5 MB (11 %) | 0,40 | 41,6 / 39,2 dB | verificato |
| Video F (SDR) | 5,9 MB | 1,5 MB (25 %) | 0,58 | 41,9 / 39,5 dB | verificato |
| Video G (SDR) | 343,3 MB | 54,3 MB (16 %) | 0,58 | 45,2 / 43,7 dB | verificato |
| Video H (iPhone 13, Dolby Vision) | 389,7 MB | 51,5 MB (13 %) | 0,40 | 42,3 dB | prima **scartato a torto** ("fotogrammi 2704 vs 2697"), verificato dopo la correzione |

Totale dei 5 verificati: 1.967 MB → 407 MB (−79 %). Metadati (data, posizione, nome, preferito, nascosto, album) verificati da Foto.

**Causa dello scarto:** il reader in passthrough restituisce i tempi del *media*, prima della edit list. L'iPhone salva ~0,5 s di pre-roll (8 fotogrammi a timestamp "negativi" più buffer marcatori) e li esclude con la edit list; il decoder mostra 2697 fotogrammi. Ora `displayedFrameTimes` applica i segmenti della traccia e confronta gli **istanti** dei fotogrammi visibili (stesso numero, scarto ≤ 1 ms): sul video reale 2697 = 2697. Test d'integrazione dedicato.

## Terza revisione

Corretti: rivalidazione prima dell'eliminazione anche di data e posizione, ultimo controllo dell'esistenza delle copie subito prima della richiesta; adozione di una copia di prova solo se rispetta il preset del lavoro definitivo (altrimenti si ricomprime); doppio "Riprendi" e pausa all'ultimo istante; album tecnici dell'app esclusi dal confronto, album confrontati per uguaglianza; lingua ed etichetta estesa copiate e verificate anche sulla traccia video; metadati confrontati con tipo del valore e lingua normalizzata; `batches.json` illeggibile blocca le scritture; riconciliazione all'avvio dei verificati il cui originale non c'è più; copia riusata aggiunta all'album di prova; buffer senza immagine rifiutati anche con stride; soglia del 115 % inclusiva.

Test: 34, tutti verdi.

## Quarta revisione

Corretti:
- **Eliminazione:** il controllo completo (album, data, posizione, preferito, nascosto, durata, copia non modificata) si ripete **dentro** la richiesta a PhotoKit, sullo stato al momento del commit; chi non passa più non viene eliminato.
- **Album tecnici** identificati per id (salvato alla creazione), non per titolo: un album personale omonimo conta come album dell'utente. Dopo l'import gli album si confrontano per uguaglianza.
- **Riuso di una copia:** stessa regola dell'adozione (`JobStore.meets`: pavimento di qualità e soglie PSNR del preset); la copia deve esistere ed entrare davvero nell'album di prova.
- **Fotogrammi:** si confrontano istante **e durata** di presentazione (un buco tra fotogrammi non passa); confini in `CMTime` esatto; campioni `DoNotDisplay` esclusi; edit list con più segmenti o velocità ≠ 1 lette con decodifica, che applica la edit list come la riproduzione.
- **Metadati binari** confrontati byte per byte, con il tipo dichiarato.
- **Copie di prova sostituite** conservate in `archivedCopyIds` ed escluse dalla scansione.
- **Pulizia in sospeso** (pausa all'ultimo istante) salvata nel lotto e ripresa dopo il riavvio.
- **Cambio di libreria di Foto:** la riconciliazione non tocca i lavori se manca anche la copia.

Test: 36, tutti verdi.

## Chiusi nella fase 2

| # | Problema | Soluzione |
|---|---|---|
| I11 | Download bloccati e disco pieno | Il download usa `requestData` con un controllo di stallo: fermo da 180 s viene annullato e riprovato (fino a 3 volte). `DiskBudget` prenota per ogni video lo spazio per originale e copia più 2 GB di margine; se manca aspetta che un altro lavoro liberi il suo, altrimenti il video fallisce con "spazio su disco insufficiente". |
| I2 | Crash tra il commit in Foto e la scrittura del registro | `ImportJournal`: l'id della copia si annota con una scrittura sincrona **dentro** la richiesta a Foto, prima del commit. Alla scansione `recoverImports` ricollega al lavoro le copie che esistono in Foto (da riverificare, senza ricodificare) e scarta le voci il cui commit non è avvenuto. |
