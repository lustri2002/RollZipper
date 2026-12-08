# OSxPhotoCompressor

**Free up iCloud space by re-compressing the videos in your Apple Photos library — on your Mac, with every date, place and album kept intact.**

> ⚠️ **Public beta (v0.2.0-beta).** It works on real libraries, but it is new software that deletes originals (after verification, and only with your confirmation). Read [Safety](#safety) and start with the **Test run**.

🇮🇹 [Versione italiana più sotto](#italiano)

## What it does

1. **Analyzes** your library without downloading anything and estimates how much space you can recover.
2. **Compresses** each video to HEVC with Apple's hardware encoder (VideoToolbox), choosing the quality **per video**: it encodes three short samples, measures them and picks the smallest file that still looks the same.
3. **Verifies** every copy before trusting it: duration of every track, every displayed frame at the same instant, rotation, HDR/colour, file metadata, and visual quality (PSNR on luma, calibrated against VMAF).
4. **Imports** the copy into Photos with the original's date and time zone, location, file name, favourite, hidden flag and albums — then reads it back from Photos and checks all of them again.
5. **Removes the originals** that passed every check, with **one** system confirmation for the whole run. They go to *Recently Deleted* and stay recoverable for 30 days. **If your iCloud storage is full, Photos may delete items right away, whether the app or you delete them: free up iCloud storage before deleting.** Or choose *manual review*: originals are collected in an album and you delete them yourself.

In our tests the verified copies were **~79 % smaller** (1.97 GB → 0.41 GB on five iPhone videos, SDR and HDR/Dolby Vision).

## Privacy

- All processing happens on your Mac; the app never sends videos, photos or metadata anywhere. The compressed copies are imported into Photos, so iCloud Photos syncs them like any other video if you use it.
- The only network request is a check for new releases on the GitHub API, without cookies or identifiers (GitHub still sees your IP address), never on first launch. Turn it off in **Settings** (⌘,).
- The diagnostic report you can attach to an issue contains only technical data (codec, resolution, fps, HDR, outcome) — no file names, dates, places or identifiers.

## Safety

- Nothing is deleted until the copy has passed every check; the check is repeated right before the system confirmation. If a copy disappears while the confirmation is open, the app tells you which originals to restore from *Recently Deleted* (possible only if they are still there, see iCloud storage above).
- Edited videos, slow-motion, time-lapse, Cinematic mode and Shared Albums are skipped.
- **iCloud Shared Photo Library:** macOS does not let apps tell whether a video belongs to it, and deleting it removes it for every participant. If you use one, choose *manual review* during the beta.
- Titles, captions and keywords typed **only in Photos** are not carried over to the copy by this version; if you use them, choose *manual review* and check the copies.
- Requirements: macOS 14 or later, Apple Silicon recommended, full access to Photos.

## Install (beta)

1. Download `OSxPhotoCompressor-<version>.zip` from [Releases](https://github.com/lustri2002/OSxPhotoCompressor/releases) and unzip it.
2. Optional: check the download against the SHA-256 published in the release notes:
   ```bash
   shasum -a 256 OSxPhotoCompressor-<version>.zip
   ```
3. The app is **not notarized**: it is a free open-source project without a paid Apple Developer ID, so macOS blocks it the first time. Try to open it, then go to **System Settings → Privacy & Security** and click **Open Anyway**. If you prefer, build it yourself from the source.
4. Grant **Full Access** to Photos. Because the app is ad-hoc signed, macOS will ask again after each update.

## Report a problem

In the app: **Help → Copia rapporto diagnostico** (or the button at the end of a run) → **Report a problem…**, and paste the report into the issue. Never attach your videos.

## Build from source

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project OSxPhotoCompressor.xcodeproj -scheme OSxPhotoCompressor -configuration Release build
xcodebuild test -project OSxPhotoCompressor.xcodeproj -scheme OSxPhotoCompressor
```

Integration tests run only if sample videos are present (see `Tests/TranscodeIntegrationTests.swift`); otherwise they are skipped.

To check copies independently of the app, `tools/confronta-metadati.py` compares every field [exiftool](https://exiftool.org) reads in an original and its copy (`brew install exiftool`): pass two files, or `--registro` to check every verified copy in the app's registry against your Photos library (read-only). Values are printed only with `--valori`. The design is in [SPEC.md](SPEC.md) and [docs/](docs/) (in Italian).

## License

[MIT](LICENSE)

---

## Italiano

**OSxPhotoCompressor libera spazio su iCloud ricomprimendo i video della libreria Foto, sul tuo Mac, senza perdere date, luoghi e album.**

- **Beta pubblica:** inizia con la **Prova**, che comprime pochi video e li mette nell'album "OSxPhotoCompressor — Prova" senza eliminare nulla.
- Ogni copia viene verificata (fotogrammi, durata, colore, qualità visiva, metadati) e riletta da Foto prima che l'originale possa essere eliminato, con **un'unica conferma** di sistema. Gli originali restano 30 giorni in "Eliminati di recente" **Se lo spazio iCloud è pieno, Foto può eliminare subito, sia quando elimina l'app sia quando elimini tu: libera spazio iCloud prima di eliminare.**
- L'elaborazione avviene sul tuo Mac e l'app non invia video, foto o metadati; le copie finiscono in Foto e, se usi Foto di iCloud, si sincronizzano come gli altri video. L'unica connessione dell'app è il controllo degli aggiornamenti su GitHub, senza cookie né identificativi (GitHub vede l'indirizzo IP); si disattiva in **Impostazioni** (⌘,).
- **Libreria foto condivisa di iCloud:** le app non possono riconoscerla; se la usi, durante la beta scegli "Raccogli in un album".
- **Installazione:** scarica lo zip dalle Release, verifica lo SHA-256 indicato nelle note di rilascio; al primo avvio macOS la blocca: **Impostazioni di Sistema → Privacy e sicurezza → Apri comunque**; concedi l'accesso completo a Foto (con la beta va ridato a ogni aggiornamento).
- **Segnalazioni:** nell'app, menu **Aiuto → Copia rapporto diagnostico** (o il pulsante a fine lavoro) → "Segnala un problema…". Non allegare mai i video.
