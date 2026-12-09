# Changelog

## Non pubblicato

- I video con metadati in formato non standard (riscritti da ffmpeg o simili, per esempio molti video scaricati dal web) non tornano tra quelli da comprimere a ogni giro: restano in Esclusi con questo motivo, con qualunque preset. Prima si scaricavano da iCloud e si scartavano di nuovo a ogni lavoro.

## 0.2.0-beta.2

- **Interfaccia in inglese.** L'app segue la lingua del Mac: italiano o inglese (per tutte le altre lingue, inglese). Si può scegliere la lingua solo per RollZipper in Impostazioni di Sistema → Generali → Lingua e regione → Applicazioni.
- Le note sui video (motivi di salto, esiti delle verifiche) restano in italiano nel registro e si mostrano nella lingua dell'app; il rapporto diagnostico è sempre in inglese, per chi legge le segnalazioni.
- Gli album creati dall'app in Foto e la cartella della prova in Filmati prendono il nome nella lingua dell'app ("RollZipper — Replaced Originals", "RollZipper — Test"). Gli album già creati si rinominano da soli quando cambia la lingua, ritrovati per identificativo: un album rinominato da te non si tocca. Alla prova successiva la cartella della prova precedente, se ha il nome nell'altra lingua, si elimina (contiene solo file dell'app).
- I video saltati per risparmio insufficiente non tornano tra quelli da comprimere a ogni giro: restano in Esclusi con questo motivo. Scegliendo un preset che comprime di più di quello con cui sono stati provati (per esempio Risparmio dopo Bilanciata) tornano da comprimere.

## 0.2.0-beta.1

Prima beta pubblica (SPEC §12, fase 2).

- Nuova interfaccia in stile macOS: barra laterale con Panoramica, Da comprimere, Esclusi, Prova, In corso, Completati e Originali da rivedere; colori dell'icona e, su macOS 26, materiale Liquid Glass (su macOS 14 e 15 un materiale traslucido equivalente).
- Miniature dei video come in Foto, lette solo dalla cache locale (nessun download da iCloud). Dopo l'eliminazione dell'originale si vede la miniatura della copia.
- In corso: griglia dei video del lotto con l'avanzamento di ciascuno. Completati: lavori raggruppati per lotto, con i video non compressi e il motivo.
- Confronto originale/copia per i video della prova: affiancati o a tendina, zoom fino a 4× con spostamento, fotogramma per fotogramma, colore e HDR come nell'originale.
- L'ultimo fotogramma della copia conserva la sua durata. Prima il codificatore ne inventava una (l'intervallo precedente o il frame rate nominale) e la verifica scartava circa un video su 200, soprattutto quelli a frame rate variabile. Se con i B-frame la durata cambia comunque, il video si ricodifica una volta senza riordino dei fotogrammi.
- Analisi della libreria senza download, stima del risparmio, esclusioni automatiche (video modificati, slow motion, time-lapse, Cinema, Album condivisi).
- Compressione HEVC con VideoToolbox, qualità scelta per video con pavimento per preset e soglie PSNR tarate sul VMAF.
- Verifica di ogni copia: tracce, fotogrammi mostrati (anche con pre-roll nella edit list o l'ultimo fotogramma tagliato), colore/HDR, metadati del file e delle tracce (obiettivo, focale), tracce di metadati temporizzati dell'iPhone (orientamento, volti rilevati, Live Photo) con i loro legami, qualità; rilettura dei metadati da Foto.
- La copia usa la stessa scala dei tempi dell'originale e ogni traccia finisce esattamente dove finisce nell'originale (anche quando il video è più corto del filmato o una traccia ha una scala dei tempi diversa).
- Video senza etichette di colore (alcuni salvati dal web): la copia riceve quelle che i player gli attribuiscono già, senza convertire i pixel.
- Geometria come l'originale: stessi pixel codificati, stesso rapporto dei pixel (video con pixel non quadrati, prima ricampionati e scartati dalla verifica) e stessa zona visibile (apertura pulita). La verifica controlla tutte e tre. Un'apertura dichiarata più grande dell'immagine non fa più chiudere l'app.
- Il software che ha creato il file, quando è scritto in formato MP4 (es. Instagram), passa alla copia come voce software di QuickTime, con lo stesso testo.
- La prova non importa più nulla in Foto (né in iCloud): copie e originali restano nella cartella "OSxPhotoCompressor — Prova" in Filmati per confrontarli, e la cartella si svuota a ogni nuova prova.
- Date di creazione e modifica di filmato, tracce e media copiate dall'originale (prima erano quelle della compressione: in Foto l'ordine non cambiava, ma altri programmi le usano) e controllate dalla verifica.
- Legami tra tracce copiati per tutte le tracce, compreso il ripiego dell'audio spaziale (APAC) sull'audio AAC.
- `tools/confronta-metadati.py`: confronto indipendente di tutti i metadati con exiftool, per una coppia di file o per tutte le copie verificate (tracce confrontate per tipo).
- Eliminazione degli originali verificati con un'unica conferma, ricontrollo al momento dell'eliminazione; modalità revisione manuale.
- Registro dei lavori con ripresa dopo interruzione, pausa, lotti separati; le copie importate in Foto poco prima di una chiusura improvvisa vengono ritrovate e riverificate, senza duplicati.
- Download da iCloud fermi da 3 minuti interrotti e riprovati; spazio su disco prenotato per ogni video (originale e copia, più 2 GB di margine), così il disco non si riempie.
- Rapporto diagnostico anonimo e link per le segnalazioni; controllo aggiornamenti su GitHub (disattivabile).

### Limiti noti

- **macOS 14 e 15:** l'interfaccia è stata provata solo su macOS 27. Se qualcosa non si vede bene, segnalalo.
- **Libreria foto condivisa di iCloud:** macOS non dice alle app se un video ne fa parte; se la usi, scegli la revisione manuale.
- **Titoli, didascalie e parole chiave scritti solo in Foto** non passano alla copia (PhotoKit li espone da macOS 27: previsto per una versione successiva).
- **Conferma dell'eliminazione:** macOS applica l'eliminazione dopo la conferma senza un nuovo controllo dell'app. Se nel frattempo una copia sparisce, l'app lo segnala e l'originale si recupera da "Eliminati di recente", salvo spazio iCloud pieno (vedi sotto). Una modifica all'originale sincronizzata da iCloud proprio in quell'intervallo (data, luogo) non viene rilevata.
- **Spazio iCloud pieno:** in questo caso Foto può eliminare subito gli elementi invece di tenerli 30 giorni in "Eliminati di recente". Vale anche per gli originali che elimini a mano dopo la revisione: se il tuo spazio iCloud è pieno, liberalo prima di eliminare.
- **Video riscritti da altri programmi basati su ffmpeg** (circa lo 0,7 % in una libreria di prova) **o con metadati MP4 diversi dal software** (es. una data in formato ISO, circa lo 0,1 %): una copia .mov non saprebbe conservarli. L'app li riconosce prima di comprimerli e li esclude: il video resta com'è.
- **Video con edit list multiple o rallentate** (rari, non prodotti da iPhone): la verifica dei fotogrammi usa una lettura decodificata meno precisa.
- **Album "Originali sostituiti":** l'app lo ricontrolla a ogni analisi e ci tiene solo originali con una copia verificata, ma una copia cancellata da un altro dispositivo proprio mentre l'album si aggiorna può sfuggire: prima di eliminare l'album in blocco, apri un'ultima analisi.
- **Più librerie di Foto:** se apri un'altra libreria con lavori in sospeso, l'app non modifica i lavori che non trova; non riprendere un lotto da una libreria diversa da quella in cui è nato. L'album "Originali sostituiti" viene ricontrollato solo nella libreria in cui l'app l'ha creato per ultimo.
