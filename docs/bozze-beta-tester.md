# Bozze per cercare beta tester

Tre testi pronti da incollare: la issue da fissare sul repository, il post per r/macapps (in inglese) e il post per un gruppo italiano. Prima di pubblicare su Reddit leggi le regole del subreddit, e aggiungi una GIF o un breve video della Prova e del confronto: fa molta differenza.

**Nota:** dalla 0.2.0-beta.2 l'interfaccia è in italiano e in inglese e segue la lingua del Mac. I testi qui sotto usano i nomi di quella versione: pubblicali dopo averla rilasciata.

---

## 1. Issue da fissare su GitHub

**Titolo:** Cerchiamo beta tester / Beta testers wanted

**Testo:**

```markdown
🇬🇧 English below

## 🇮🇹 Cerchiamo beta tester

RollZipper libera spazio su iCloud ricomprimendo i video della libreria Foto, sul tuo Mac, senza perdere date, luoghi e album. È alla prima beta e ci servono **20–50 persone con librerie vere** per scoprire cosa non va prima della 1.0.

**Fa per te se** usi Foto di iCloud su un Mac con macOS 14 o successivo e hai migliaia di video che riempiono lo spazio iCloud.

### Cosa provare, in quest'ordine
1. **Installa** la [beta](https://github.com/lustri2002/RollZipper/releases) seguendo le note della release: macOS la blocca al primo avvio, vai in **Impostazioni di Sistema → Privacy e sicurezza → Apri comunque**.
2. **Fai la Prova.** Comprime pochi video e mette copie e originali nella cartella "RollZipper — Prova" in Filmati: **non importa e non elimina nulla**. Confrontali con il confronto dell'app (affiancati, a tendina, zoom).
3. **Comprimi un lotto piccolo** (10–20 video). Se usi la Libreria foto condivisa di iCloud, o titoli e didascalie scritti in Foto, scegli **"Raccogli in un album, li elimino io"**: gli originali restano e li elimini tu dopo aver controllato.
4. **Raccontaci com'è andata**, anche se è andato tutto bene.
5. *(Facoltativo)* **Prova l'app in inglese** (Impostazioni di Sistema → Generali → Lingua e regione → Applicazioni → RollZipper → English) e segnalaci frasi goffe o testi rimasti in italiano.

### Come segnalare
- Un video saltato, una verifica fallita, un metadato perso: [apri una segnalazione](https://github.com/lustri2002/RollZipper/issues/new/choose) e incolla il **rapporto diagnostico** (menu **Aiuto → Copia rapporto diagnostico**). È anonimo: niente nomi di file, date o luoghi.
- **Non allegare mai i tuoi video.**
- Tutto il resto (interfaccia poco chiara, numeri, impressioni): scrivilo qui sotto.

### Cosa ci serve sapere
- Modello di Mac e versione di macOS
- Quanti video hai analizzato e quanto spazio ha stimato l'app
- Quanto spazio hai recuperato davvero
- Video saltati o verifiche fallite (con il rapporto diagnostico)
- Cosa ti ha confuso

### Sicurezza
- Il codice è aperto e l'app non manda niente in rete, salvo il controllo degli aggiornamenti su GitHub (disattivabile).
- Nessun originale viene eliminato finché la sua copia non ha passato tutte le verifiche, e serve sempre la tua conferma.
- Gli originali eliminati restano 30 giorni in "Eliminati di recente". **Se il tuo spazio iCloud è pieno, Foto può eliminarli subito**: liberane un po' prima di eliminare.

---

## 🇬🇧 Beta testers wanted

RollZipper frees up iCloud space by re-compressing the videos in your Apple Photos library — on your Mac, keeping every date, place and album. This is the first beta, and we need **20–50 people with real libraries** to find what breaks before 1.0.

The app follows your Mac's language: English or Italian (English for any other language). To pick a language just for RollZipper: *System Settings → General → Language & Region → Applications*.

**You're a good fit if** you use iCloud Photos on a Mac with macOS 14 or later and have thousands of videos filling your iCloud storage.

### What to try, in this order
1. **Install** the [beta](https://github.com/lustri2002/RollZipper/releases) following the release notes: macOS blocks it the first time, go to **System Settings → Privacy & Security → Open Anyway**.
2. **Run the Test.** It compresses a few videos and puts copies and originals in the "RollZipper — Test" folder in Movies: **nothing is imported or deleted**. Compare them in the app's viewer (side by side, slider, zoom).
3. **Compress a small batch** (10–20 videos). If you use an iCloud Shared Photo Library, or titles and captions typed in Photos, choose **"Collect them in an album, I'll delete them myself"**: originals stay, and you delete them yourself after checking.
4. **Tell us how it went**, even if everything worked.
5. **The English translation is new**: if a sentence reads oddly or something is still in Italian, tell us.

### How to report
- A skipped video, a failed check, lost metadata: [open an issue](https://github.com/lustri2002/RollZipper/issues/new/choose) and paste the **diagnostic report** (menu **Help → Copy Diagnostic Report**). It's anonymous: no file names, dates or places.
- **Never attach your videos.**
- Anything else (confusing UI, numbers, impressions): comment below.

### What we'd like to know
- Mac model and macOS version
- How many videos were analyzed and how much space the app estimated
- How much space you actually recovered
- Skipped videos or failed checks (with the diagnostic report)
- What confused you

### Safety
- The code is open, and the app makes no network requests except the update check on GitHub (can be turned off).
- No original is deleted until its copy has passed every check, and you always confirm.
- Deleted originals stay 30 days in *Recently Deleted*. **If your iCloud storage is full, Photos may delete them right away**: free up some space before deleting.
```

---

## 2. Post per r/macapps (inglese)

**Titolo:** I made a free, open-source Mac app that shrinks the videos in your Photos library to free up iCloud space — looking for beta testers

**Testo:**

```markdown
My iCloud was full: 144 GB, and 95 GB of it was videos straight from the iPhone. The existing tools only run on iPhone, with small limits per session, so I built a Mac app that does it for the whole library.

**RollZipper** re-compresses your Photos videos to HEVC with Apple's hardware encoder, on your Mac:

- **Analyzes** the library without downloading anything and estimates how much you'll recover. Videos that are already small are skipped.
- **Picks the quality per video**: it encodes three short samples, measures them and keeps the smallest file that still looks the same.
- **Verifies every copy** before trusting it: every frame at the same instant, duration, rotation, HDR/Dolby Vision, metadata and visual quality.
- **Keeps date and time zone, location, file name, favourite, hidden flag and albums**, then reads them back from Photos and checks again.
- **Deletes the originals with one confirmation** at the end, or collects them in an album so you delete them yourself.

On my test videos the copies were **~79% smaller** (1.97 GB → 0.41 GB on five iPhone videos, SDR and HDR).

**Privacy:** everything runs locally. No account, no analytics; the only network request is an update check on GitHub, which you can turn off. The code is MIT on GitHub.

**Before you try it — honest caveats:**
- It's a **beta** that deletes originals (only after verification, and with your confirmation). Start with the **test run**: it imports and deletes nothing.
- **Not notarized**: it's free and I'm not paying for an Apple Developer ID, so you need *Privacy & Security → Open Anyway* on first launch, and to grant Photos access again after each update.
- macOS 14+, Apple Silicon recommended.

**What I need:** people with real, big libraries to run it and tell me what breaks — skipped videos, failed checks, anything confusing. The app makes an anonymous diagnostic report (no file names, dates or places).

GitHub: https://github.com/lustri2002/RollZipper
How to help: [link alla issue fissata]

Happy to answer anything about how the verification works.
```

---

## 3. Post per un gruppo italiano (Facebook, Telegram, forum)

```markdown
Ciao a tutti! Avete lo spazio iCloud pieno di video dell'iPhone?

Ho fatto un'app gratuita e open source per Mac, **RollZipper**, che ricomprime i video della libreria Foto e libera spazio su iCloud **senza perdere date, luoghi e album**. Cerco qualcuno che la provi sulla propria libreria prima della versione 1.0.

**Come funziona**
- Analizza la libreria senza scaricare nulla e stima quanto spazio puoi recuperare.
- Comprime ogni video in HEVC con il codificatore hardware del Mac, scegliendo la qualità video per video: il risultato si vede uguale all'originale.
- Controlla ogni copia (fotogrammi, durata, colori/HDR, metadati) e la rilegge da Foto prima di toccare l'originale.
- Alla fine elimina gli originali con **un'unica conferma**, oppure li raccoglie in un album e li elimini tu.

Nei miei test le copie pesano circa **l'80% in meno**.

**Privacy e sicurezza**
- Tutto avviene sul tuo Mac: niente account, niente dati inviati. L'unica connessione è il controllo degli aggiornamenti su GitHub, ed è disattivabile.
- Si comincia con la **Prova**, che comprime pochi video senza importare né eliminare nulla.
- Gli originali eliminati restano 30 giorni in "Eliminati di recente" (se lo spazio iCloud è pieno Foto può eliminarli subito: liberane un po' prima).

**Da sapere**
- È una **beta**: per questo cerco tester.
- Serve macOS 14 o successivo (meglio un Mac con chip Apple).
- Non è notarizzata da Apple (è gratuita e non pago il programma sviluppatori): al primo avvio va aperta da **Impostazioni di Sistema → Privacy e sicurezza → Apri comunque**.

Download e istruzioni: https://github.com/lustri2002/RollZipper
Se la provate, raccontatemi com'è andata, anche solo nei commenti: mi serve sapere soprattutto cosa non funziona o non è chiaro. 🙏
```
