# Nuova interfaccia (barra laterale, Liquid Glass, confronto) — piano di implementazione

> **Per chi esegue:** SKILL RICHIESTA: superpowers:subagent-driven-development (consigliata) oppure
> superpowers:executing-plans, un compito alla volta. I passi usano le caselle (`- [ ]`) per tenere il conto.

**Obiettivo:** rifare l'interfaccia dell'app come finestra con barra laterale, vetro (Liquid Glass da macOS 26),
colori dell'icona, miniature dei video e confronto originale/copia nell'app.

**Architettura:** la logica che si può verificare senza Foto e senza finestre (conteggi del lotto, ricostruzione
della prova, geometria e compositore del confronto) va in `Sources/Core`, che è compilato anche nel bersaglio dei
test. Le viste SwiftUI vanno in `Sources/App/Views/`, sopra `AppModel` e uno strato di compatibilità per il vetro.
Il confronto usa un solo `AVPlayer` su una `AVMutableComposition` con un compositore Core Image personalizzato.

**Tecnologie:** SwiftUI (macOS 14+), PhotoKit (`PHCachingImageManager`), AVFoundation (`AVVideoCompositing`),
Core Image, XcodeGen, XCTest.

**Documento di design:** `docs/superpowers/specs/2026-12-08-interfaccia-liquid-glass-design.md`: chi esegue
legge sia quello sia questo piano.

## Vincoli globali

- Versione minima **macOS 14.0** invariata (`project.yml`). SDK di compilazione: macOS 27.
- Le API di vetro (`glassEffect`, `GlassEffectContainer`, `.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`)
  si chiamano **solo** dentro `Sources/App/Views/Glass.swift`, sempre dietro `if #available(macOS 26, *)`.
- Testi dell'interfaccia in italiano; gli avvisi di sicurezza di oggi restano **testualmente identici**
  (vanno copiati da `OSxPhotoCompressorApp.swift`, non riscritti).
- Nessun cambiamento a pipeline, verifica, registro ed eliminazione. In Core si **aggiungono** solo tipi e
  funzioni nuove; l'unica aggiunta dentro un tipo esistente è `OriginalsCleaner.reviewAlbumCount()`.
- Le miniature non scaricano mai da iCloud: `PHImageRequestOptions.isNetworkAccessAllowed = false`.
- Si aggiungono file → `xcodegen generate` prima di compilare.
- Test: `xcodebuild test -project OSxPhotoCompressor.xcodeproj -scheme OSxPhotoCompressor -derivedDataPath build/test -destination 'platform=macOS' CODE_SIGN_IDENTITY=-`.
  I 65 test di oggi devono continuare a passare.
- Compilazione dell'app: `xcodebuild build -project OSxPhotoCompressor.xcodeproj -scheme OSxPhotoCompressor -configuration Debug -derivedDataPath build/check CODE_SIGN_IDENTITY=-`.
- Le prove nell'app restano **locali** (`AppModel.localTests = true`): la sezione Prova gestisce solo la prova
  locale; il ramo "album di prova" di `FinishedView` non viene riportato nelle nuove viste.
- Commit sul ramo `fase2-beta`, uno per compito, con la riga `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
  Niente push.
- La revisione con Codex è rimandata su richiesta dell'utente: non fa parte di questo piano.

## Punti da controllare in revisione

1. **Librerie con migliaia di video:** le griglie "Da comprimere" ed "Esclusi" devono scorrere fluide; le
   miniature si caricano solo per le celle visibili e gli elenchi ordinati non si ricalcolano a ogni disegno →
   verifica a mano al Compito 7, passo 6.
2. **File della prova spariti o a metà** (cartella svuotata, un file cancellato a mano, "Confronta" aperto dopo
   lo svuotamento): l'elemento esce dalla Prova e il confronto mostra un messaggio, senza chiudere l'app →
   test `testLastLocalTestSkipsJobsWithMissingFiles` (Compito 1) e `testMissingFileThrows` (Compito 3).
3. **Video ruotati (verticali dell'iPhone) e video con l'originale più lungo della copia di un fotogramma** nel
   confronto: immagine dritta e stesso istante in entrambi i riquadri → `testRotatedVideoIsShownUpright` e
   `testShorterCopyLimitsTheTimeline` (Compito 3).
4. **Tendina trascinata fuori dal video, spostamento dello zoom oltre il bordo:** valori bloccati ai bordi, mai
   un riquadro vuoto → test di `CompareLayout` (Compito 2).
5. **Fine lavoro con eliminazione automatica e analisi automatica:** l'analisi parte solo dopo la conferma di
   eliminazione; il messaggio sugli originali eliminati resta visibile; durante l'analisi i pulsanti di avvio
   sono disattivati → verifica a mano al Compito 11, passo 4 (dipende da PhotoKit, non si testa in unità).

---

### Compito 1: Conteggi del lotto, prova ricostruita, completati per lotto (Core)

**File:**
- Crea: `Sources/Core/BatchViews.swift`
- Test: `Tests/InterfaceLogicTests.swift` (nuovo)

**Interfacce:**
- Produce:
  - `extension JobState { public var isFinished: Bool }`: vero per `verified`, `originalDeleted`, `skipped`,
    `failed`, `checkedLocally`.
  - `public struct BatchProgress: Equatable` con `public let total: Int, done: Int, compressed: Int, skipped: Int, failed: Int`,
    `public let savedBytes: Int64`, `public var fraction: Double` (0 con `total == 0`), `public init(jobs: [Job])`.
    `compressed` conta `verified` + `originalDeleted` + `checkedLocally`; `savedBytes` è la somma di `Job.savedBytes`.
  - `public enum LastLocalTest { public static func jobs(in all: [Job], fileExists: (String) -> Bool) -> [Job] }`
  - `public enum CompletedBatches { public static func groups(_ all: [Job]) -> [(batch: String, jobs: [Job])] }`

- [ ] **Passo 1: scrivere i test che falliscono**

```swift
final class InterfaceLogicTests: XCTestCase {
    private func job(_ id: String, _ s: JobState, batch: String, bytes: Int64 = 100, new: Int64? = 40,
                     copy: String? = nil, orig: String? = nil, at t: TimeInterval = 0) -> Job {
        var j = Job(originalId: id, filename: "\(id).MOV", originalBytes: bytes, batch: batch)
        j.state = s; j.newBytes = new; j.localCopyPath = copy; j.localOriginalPath = orig
        j.updatedAt = Date(timeIntervalSince1970: t); return j
    }

    func testProgressCountsLocalTestCopies() {
        let p = BatchProgress(jobs: [job("a", .checkedLocally, batch: "b"), job("b", .checkedLocally, batch: "b"),
                                     job("c", .skipped, batch: "b", new: nil), job("d", .failed, batch: "b", new: nil),
                                     job("e", .pending, batch: "b", new: nil), job("f", .running, batch: "b", new: nil)])
        XCTAssertEqual(p.total, 6); XCTAssertEqual(p.done, 4); XCTAssertEqual(p.compressed, 2)
        XCTAssertEqual(p.skipped, 1); XCTAssertEqual(p.failed, 1); XCTAssertEqual(p.savedBytes, 120)
        XCTAssertEqual(p.fraction, 4.0 / 6.0, accuracy: 1e-9)
        XCTAssertEqual(BatchProgress(jobs: []).fraction, 0)
    }

    func testLastLocalTestIsTheNewestBatchWithFiles() {
        let all = [job("old", .checkedLocally, batch: "B1", copy: "/x/old-c", orig: "/x/old-o", at: 10),
                   job("n1", .checkedLocally, batch: "B2", copy: "/x/n1-c", orig: "/x/n1-o", at: 20),
                   job("n2", .skipped, batch: "B2", new: nil, at: 21),
                   job("n3", .failed, batch: "B2", new: nil, at: 22),
                   job("def", .verified, batch: "B3", at: 30)]
        let present: Set = ["/x/n1-c", "/x/n1-o"]
        let r = LastLocalTest.jobs(in: all, fileExists: present.contains)
        XCTAssertEqual(r.map(\.originalId), ["n1", "n2", "n3"])   // ordine per nome file
    }

    func testLastLocalTestSkipsJobsWithMissingFiles() {
        let all = [job("a", .checkedLocally, batch: "B", copy: "/x/a-c", orig: "/x/a-o"),
                   job("b", .checkedLocally, batch: "B", copy: "/x/b-c", orig: "/x/b-o")]
        XCTAssertEqual(LastLocalTest.jobs(in: all, fileExists: ["/x/a-c", "/x/a-o", "/x/b-c"].contains).map(\.originalId), ["a"])
        XCTAssertTrue(LastLocalTest.jobs(in: all, fileExists: { _ in false }).isEmpty)
    }

    func testCompletedGroupsNewestBatchFirst() {
        let all = [job("a", .verified, batch: "B1", at: 10), job("b", .originalDeleted, batch: "B2", at: 50),
                   job("c", .verified, batch: "B2", at: 40), job("d", .checkedLocally, batch: "B3", at: 99),
                   job("e", .skipped, batch: "B1", new: nil, at: 11)]
        let g = CompletedBatches.groups(all)
        XCTAssertEqual(g.map(\.batch), ["B2", "B1"])
        XCTAssertEqual(g[0].jobs.map(\.originalId), ["b", "c"])  // più recente prima
        XCTAssertEqual(g[1].jobs.map(\.originalId), ["a"])
    }
}
```

- [ ] **Passo 2:** `xcodegen generate`, poi il comando dei test con `-only-testing:OSxPhotoCompressorTests/InterfaceLogicTests`.
  Atteso: errore di compilazione (`BatchProgress` non esiste).
- [ ] **Passo 3: implementare in `Sources/Core/BatchViews.swift`.**
  - `LastLocalTest.jobs`: tra i job `checkedLocally` i cui **due** percorsi esistono, si prende quello con
    `updatedAt` più recente e il suo `batch`. Si restituiscono i job di quel lotto, tolti i `checkedLocally` senza
    entrambi i file, ordinati per `filename`. Se non ce n'è nessuno, `[]`.
  - `CompletedBatches.groups`: solo `verified` e `originalDeleted` con `batch` non nil. Lotti ordinati per
    l'`updatedAt` massimo, decrescente; dentro ogni lotto, `updatedAt` decrescente.
- [ ] **Passo 4:** si rieseguono gli stessi test. Atteso: PASS.
- [ ] **Passo 5:** commit `Conteggi del lotto, prova ricostruita dal registro, completati per lotto`.

### Compito 2: Geometria del confronto (Core)

**File:**
- Crea: `Sources/Core/CompareLayout.swift`
- Test: `Tests/InterfaceLogicTests.swift`

**Interfacce:**
- Produce:
  - `public enum CompareMode: String, CaseIterable, Sendable { case sideBySide, wipe }`
  - `public enum CompareLayout`, con:
    - `public static let maxRenderDimension: CGFloat = 4096`
    - `public static func renderSize(source: CGSize, mode: CompareMode) -> CGSize`: `source` è la dimensione
      già ruotata. In affiancata è (2·w, h), nella tendina (w, h). Se il lato più lungo supera 4096 si riduce in
      proporzione; le dimensioni si arrotondano al numero pari più vicino.
    - `public static func viewport(source: CGSize, zoom: CGFloat, center: CGPoint) -> CGRect`: la zona di
      `source` da mostrare, in coordinate **con l'origine in alto a sinistra**. `center` è normalizzato (0…1) e
      la zona si blocca dentro l'immagine.
    - `public static func clampedCenter(_ c: CGPoint, zoom: CGFloat) -> CGPoint`: ogni coordinata in [1/(2z), 1−1/(2z)].
    - `public static func pannedCenter(from c: CGPoint, drag: CGSize, paneSize: CGSize, zoom: CGFloat) -> CGPoint`:
      `c − drag / (paneSize · zoom)`, poi `clampedCenter`.
    - `public static func displayedRect(content: CGSize, in bounds: CGRect) -> CGRect`: `AVMakeRect` (aspect fit).
    - `public static func wipeFraction(x: CGFloat, in displayed: CGRect) -> CGFloat`: (x − minX) / width,
      bloccata in 0…1.

- [ ] **Passo 1: scrivere i test che falliscono** (`testRenderSize`, `testViewport`, `testPanAndWipeAreClamped`)

```swift
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 1920, height: 1080), mode: .sideBySide), .init(width: 3840, height: 1080))
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 3840, height: 2160), mode: .sideBySide), .init(width: 4096, height: 1152))
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 3840, height: 2160), mode: .wipe), .init(width: 3840, height: 2160))
XCTAssertEqual(CompareLayout.renderSize(source: .init(width: 1080, height: 1920), mode: .sideBySide), .init(width: 2160, height: 1920))
let s = CGSize(width: 1920, height: 1080)
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 1, center: .init(x: 0.5, y: 0.5)), CGRect(x: 0, y: 0, width: 1920, height: 1080))
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 2, center: .init(x: 0.5, y: 0.5)), CGRect(x: 480, y: 270, width: 960, height: 540))
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 4, center: .zero), CGRect(x: 0, y: 0, width: 480, height: 270))
XCTAssertEqual(CompareLayout.viewport(source: s, zoom: 2, center: .init(x: 1, y: 1)), CGRect(x: 960, y: 540, width: 960, height: 540))
XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.5, y: 0.5), drag: .init(width: 300, height: 0), paneSize: .init(width: 1000, height: 500), zoom: 1), .init(x: 0.5, y: 0.5))
XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.5, y: 0.5), drag: .init(width: 100, height: 0), paneSize: .init(width: 1000, height: 500), zoom: 2).x, 0.45, accuracy: 1e-9)
XCTAssertEqual(CompareLayout.pannedCenter(from: .init(x: 0.3, y: 0.5), drag: .init(width: 5000, height: 0), paneSize: .init(width: 1000, height: 500), zoom: 2).x, 0.25, accuracy: 1e-9)
let d = CGRect(x: 100, y: 0, width: 800, height: 450)
XCTAssertEqual(CompareLayout.wipeFraction(x: 50, in: d), 0)
XCTAssertEqual(CompareLayout.wipeFraction(x: 500, in: d), 0.5)
XCTAssertEqual(CompareLayout.wipeFraction(x: 2000, in: d), 1)
```

- [ ] **Passo 2:** si eseguono i test. Atteso: errore di compilazione.
- [ ] **Passo 3:** si implementa `CompareLayout` con le firme indicate sopra.
- [ ] **Passo 4:** si eseguono i test. Atteso: PASS.
- [ ] **Passo 5:** commit `Geometria del confronto: dimensioni, zoom, tendina`.

### Compito 3: Compositore e composizione del confronto (Core)

**File:**
- Crea: `Sources/Core/ComparisonCompositor.swift` (impostazioni, istruzione, compositore)
- Crea: `Sources/Core/ComparisonComposition.swift` (costruzione)
- Test: `Tests/ComparisonIntegrationTests.swift` (nuovo)

**Interfacce:**
- Usa: `CompareMode`, `CompareLayout` (Compito 2); `VideoTranscoder.probe(url:)` per il colore e l'HDR (`isHDR`,
  `colorPrimaries`, `transferFunction`, `yCbCrMatrix`).
- Produce:
  - `public final class ComparisonSettings: @unchecked Sendable`, con stato protetto da `OSAllocatedUnfairLock`:
    `mode: CompareMode = .sideBySide`, `wipe: CGFloat = 0.5`, `zoom: CGFloat = 1`, `center: CGPoint = (0.5, 0.5)`,
    letti e scritti con `public func update(_ body: (inout Snapshot) -> Void)` e `public var snapshot: Snapshot`
    (`public struct Snapshot: Sendable` con gli stessi quattro campi).
  - `public final class ComparisonCompositor: NSObject, AVVideoCompositing`
  - `public enum ComparisonError: Error, CustomStringConvertible { case missingFile(String), noVideoTrack(String) }`
  - `public final class ComparisonComposition`, con:
    - `public static func make(original: URL, copy: URL, settings: ComparisonSettings) async throws -> ComparisonComposition`
    - `public let asset: AVComposition`, `public let isHDR: Bool`, `public let orientedSize: CGSize`
    - `public func videoComposition() -> AVVideoComposition`: ne crea una **nuova** a ogni chiamata, con
      `renderSize` dalla modalità corrente. Assegnarla di nuovo all'`AVPlayerItem` fa ridisegnare il fotogramma
      in pausa.

**Scelte già prese:**
- Nella composizione, la prima traccia video dell'originale e quella della copia partono entrambe da `.zero`.
  La durata è la più corta delle due tracce. Le tracce audio vengono solo dall'originale.
- L'istruzione (`ComparisonInstruction: NSObject, AVVideoCompositionInstructionProtocol`, interna) porta gli ID
  delle due tracce, il loro `preferredTransform` e il riferimento a `ComparisonSettings`. Ha
  `containsTweening = true`.
- Il compositore usa un solo `CIContext` (lo crea una volta). Per ogni fotogramma:
  1. raddrizza le due immagini con l'orientamento ricavato dal transform: 90° → `.right`, 180° → `.down`,
     270° → `.left`;
  2. ritaglia la stessa `CompareLayout.viewport` su entrambe (convertita in coordinate Core Image, con l'origine
     in basso a sinistra);
  3. scala alla dimensione del riquadro;
  4. **affiancati**: originale a x = 0, copia a x = larghezza del riquadro. **Tendina**: la copia piena, sopra
     l'originale ritagliato a x < `wipe` · larghezza.
  La linea d'oro **non** fa parte del fotogramma: la disegna la vista.
- Formato dei pixel e colore:
  - **HDR:** `kCVPixelFormatType_64RGBAHalf` per le immagini sorgente e per l'uscita; la `AVVideoComposition`
    prende `colorPrimaries`, `colorTransferFunction` e `colorYCbCrMatrix` dal sorgente;
    `supportsHDRSourceFrames` e `supportsWideColorSourceFrames` sono `true`; si disegna nello spazio colore
    `CGColorSpace.itur_2100_HLG` (o `.itur_2100_PQ`, secondo il sorgente).
  - **SDR:** `kCVPixelFormatType_32BGRA` e `CGColorSpace.itur_709`. Se il sorgente non ha etichette di colore,
    la composizione non le imposta.

- [ ] **Passo 1: scrivere i test che falliscono.** Un aiutante nel file di test genera video sintetici:
  `func synthVideo(_ url: URL, size: CGSize = .init(width: 320, height: 180), frames: Int = 30, fps: Int32 = 30, background: (UInt8, UInt8, UInt8), transform: CGAffineTransform = .identity) async throws`.
  Usa H.264 e BGRA. In ogni fotogramma `i`, il riquadro 40×40 in alto a sinistra ha il grigio `i*8`, in modo che
  un fotogramma sfasato si veda. Un secondo aiutante, `func frame(_ asset: AVAsset, _ vc: AVVideoComposition?, at: Double) async throws -> CGImage`,
  usa `AVAssetImageGenerator` con tolleranza zero e `appliesPreferredTrackTransform = true`. Un terzo,
  `meanAbsDiff(_ a: CGImage, _ b: CGImage, region: CGRect...) -> Double`, confronta su scala 0–255 dopo aver
  ridotto le immagini a 64 px di larghezza.
  L'originale è rosso (200, 30, 30) e la copia blu (30, 30, 200). Tutti i confronti sono al tempo 0,5 s.
  - `testSideBySideShowsBothAtSameInstant`: la metà sinistra del fotogramma composto va confrontata con il
    fotogramma dell'originale, la metà destra con quello della copia. Differenza < 6 per entrambe, e la metà
    sinistra confrontata con la copia > 40.
  - `testWipeSplitsAtFraction`: con `wipe = 0.25`, la fascia 0–20 % uguale all'originale e la fascia 30–100 %
    uguale alla copia (< 6).
  - `testZoomShowsSameRegionInBothPanes`: con `zoom = 2` e `center = (0.25, 0.25)`, il riquadro sinistro va
    confrontato con il quarto in alto a sinistra dell'originale ingrandito, il destro con lo stesso quarto della
    copia (< 8).
  - `testRotatedVideoIsShownUpright`: transform di 90° su entrambi. `orientedSize` = 180×320, `renderSize` in
    affiancata = 360×320, e il riquadro sinistro uguale al fotogramma dell'originale raddrizzato (< 6).
  - `testShorterCopyLimitsTheTimeline`: originale di 30 fotogrammi, copia di 29. La durata della composizione è
    29/30 s, e all'ultimo istante disponibile il grigio dei due riquadri coincide.
  - `testMissingFileThrows`: `make` con una copia che non esiste lancia `ComparisonError.missingFile`.
  - `testHDRCompositionKeepsHLG`: usa il video di esempio `hdr-4k60-hlg` con la regola dei test esistenti
    (`XCTSkip` se manca), come originale e come copia. `isHDR` vale vero, `colorTransferFunction` vale
    `AVVideoTransferFunction_ITU_R_2100_HLG`, e un fotogramma a 5 s si genera senza errori.
- [ ] **Passo 2:** si eseguono i test (`-only-testing:OSxPhotoCompressorTests/ComparisonIntegrationTests`).
  Atteso: errore di compilazione.
- [ ] **Passo 3:** si implementano compositore e composizione con le scelte sopra.
- [ ] **Passo 4:** si eseguono i test. Atteso: PASS, salvo lo skip HDR se il video di esempio manca.
- [ ] **Passo 5:** si esegue la suite completa. Atteso: i 65 test di prima più quelli nuovi passano.
- [ ] **Passo 6:** commit `Compositore del confronto: stesso fotogramma, affiancati, tendina, zoom, HDR`.

### Compito 4: Palette e strato di vetro (App)

**File:**
- Crea: `Sources/App/Assets.xcassets/AccentColor.colorset`, `Gold.colorset`, `BackgroundTop.colorset`,
  `BackgroundBottom.colorset` (ognuno con le varianti chiara e scura)
- Crea: `Sources/App/Views/Glass.swift`
- Modifica: `project.yml`, nelle impostazioni del bersaglio `OSxPhotoCompressor`:
  `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME: AccentColor`

**Interfacce:**
- Produce:
  - `enum Palette { static let crimson = Color.accentColor; static let gold = Color("Gold"); static var background: LinearGradient }`
    (`background`: da `BackgroundTop` a `BackgroundBottom`, dall'alto a sinistra al basso a destra)
  - `extension View { func glassSurface(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View; func glassCapsule(tint: Color? = nil) -> some View; func glassButton(prominent: Bool = false) -> some View }`
  - `struct GlassGroup<Content: View>: View`, con `init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content)`:
    su macOS 26 avvolge `GlassEffectContainer`, sotto restituisce il contenuto com'è.

**Colori:**

| Colore | Chiaro | Scuro |
|---|---|---|
| AccentColor | `#9E1B2A` | `#D8394B` |
| Gold | `#E0A526` | `#F0C25A` |
| BackgroundTop | `#F3E6D3` | `#3A1C21` |
| BackgroundBottom | `#E8CFB3` | `#1A0E10` |

**Strato di compatibilità:**
- **Da macOS 26:**
  - `glassSurface`: `.glassEffect(.regular.tint(tint?.opacity(0.12)), in: .rect(cornerRadius:))`;
  - `glassButton`: `.buttonStyle(.glass)`, oppure `.glassProminent` con `prominent: true`.
- **Su macOS 14 e 15:**
  - `glassSurface`: `.background(.regularMaterial, in: RoundedRectangle(cornerRadius:, style: .continuous))`
    più un bordo `.white.opacity(0.35)` largo 0,5;
  - `glassButton`: `.bordered`, oppure `.borderedProminent` con `prominent: true`.

- [ ] **Passo 1:** si creano i colorset e `Glass.swift`, poi `xcodegen generate` e la compilazione dell'app.
  Atteso: `BUILD SUCCEEDED`, senza nuovi avvisi di disponibilità.
- [ ] **Passo 2:** `grep -rn "glassEffect\|GlassEffectContainer\|\.glass" Sources/App | grep -v Views/Glass.swift`.
  Atteso: nessun risultato.
- [ ] **Passo 3:** commit `Palette dell'icona e strato di vetro compatibile con macOS 14`.

### Compito 5: Stato della finestra in AppModel

**File:**
- Modifica: `Sources/App/AppModel.swift`
- Modifica: `Sources/Core/CompressionPipeline.swift` (solo `OriginalsCleaner.reviewAlbumCount()`)

**Interfacce:**
- Usa: `BatchProgress`, `LastLocalTest`, `CompletedBatches` (Compito 1).
- Produce:
  - `enum SidebarSection: Hashable, CaseIterable { case overview, toCompress, excluded, test, running, completed, review }`
  - in `AppModel`:
    - `@Published var section: SidebarSection = .overview`
    - `var isFirstScan: Bool`: fase `.scanning` e `summary == nil`
    - `var inlineScanProgress: Double?`: l'avanzamento se la fase è `.scanning` e `summary != nil`, altrimenti nil
    - `var isWorking: Bool`: `.running` o `.paused`
    - `var canStart: Bool`: `phase == .ready && !cleaning`
    - `var progress: BatchProgress { BatchProgress(jobs: batchJobs) }`
    - `@Published private(set) var lastTestJobs: [Job]`: ricalcolato nel `didSet` di `jobs` con
      `LastLocalTest.jobs(in:fileExists: FileManager.default.fileExists(atPath:))`
    - `var completedGroups: [(batch: String, jobs: [Job])]`
    - `@Published private(set) var reviewAlbumCount = 0`
    - `private(set) var candidatesById: [String: VideoCandidate]`: ricalcolato nel `didSet` di `candidates`
    - `private(set) var eligibleBySize: [VideoCandidate]` ed `excludedByReason: [(SkipReason, [VideoCandidate])]`:
      ricalcolati nel `didSet` di `candidates`, così le griglie non riordinano a ogni disegno
  - `public static func reviewAlbumCount() -> Int` in `OriginalsCleaner`: i video nell'album degli originali
    sostituiti, 0 se l'album non c'è.

**Comportamento:**
- `start()`: subito dopo `phase = .running`, si imposta `section = .running`.
- `run()`, solo per il lavoro **completato**:
  1. `phase = .finished`;
  2. eliminazione o raccolta degli originali, come oggi;
  3. `section = isTest ? .test : .completed`;
  4. `await scan()`.
  Con la pausa non cambia nulla rispetto a oggi.
- `scan()`, alla fine:
  1. `reviewAlbumCount = OriginalsCleaner.reviewAlbumCount()`;
  2. se `section == .running` e `!isWorking`, si imposta `section = .overview`.
  Non tocca `lastDeletedCount` né `message`.

- [ ] **Passo 1:** si implementa quanto sopra, poi si compilano l'app e la suite dei test. Atteso:
  `BUILD SUCCEEDED`, tutti i test passano. Le viste vecchie compilano ancora: questo compito non le tocca.
- [ ] **Passo 2:** commit `AppModel: sezione scelta, analisi dentro la finestra e a fine lavoro, avanzamento che conta la prova locale`.

### Compito 6: Miniature e componenti condivisi (App)

**File:**
- Crea: `Sources/App/ThumbnailLoader.swift`
- Crea: `Sources/App/Views/Components.swift`

**Interfacce:**
- Produce:
  - `@MainActor final class ThumbnailLoader { static let shared; func image(for localIdentifier: String) async -> NSImage? }`
    - usa `PHCachingImageManager`, con `targetSize` 360×360 px e `.aspectFill`;
    - opzioni: `isNetworkAccessAllowed = false`, `deliveryMode = .highQualityFormat`, `resizeMode = .fast`;
    - una `NSCache` (500 immagini) e un dizionario che tiene i `PHAsset` già trovati;
    - se il `Task` viene annullato, annulla la richiesta con `cancelImageRequest`
      (`withTaskCancellationHandler`);
    - un risultato nil non va in cache.
  - `struct VideoThumbnail: View`, con `init(id: String, duration: Double?, dimmed: Bool = false)`:
    - quadrata, angoli di 10 pt;
    - carica con `.task(id: id)`;
    - senza immagine mostra un riquadro neutro con `video`;
    - la durata `m:ss` sta in basso a destra, su una capsula scura.
  - `struct VideoGrid<Item: Identifiable, Cell: View>: View`, con `init(_ items: [Item], @ViewBuilder cell: @escaping (Item) -> Cell)`:
    una `LazyVGrid` con `GridItem(.adaptive(minimum: 130, maximum: 180), spacing: 8)`.
  - `struct StatTile: View`, con `init(title:value:detail:highlight:)`: come oggi, su `glassSurface`; con
    `highlight` il valore è in `Palette.crimson`.
  - `struct BannerBar: View`, con `init(systemImage: String, text: String, actions: [(String, () -> Void)])`:
    una barra di vetro per gli avvisi in fondo.
  - `struct RecoverOriginalsBanner: View`: l'avviso rosso di oggi sugli originali da recuperare, con lo stesso
    testo e l'elenco scorrevole.
  - `struct SafetyWarnings: View`, con `init(expanded: Bool)`: i due avvisi di oggi (Libreria condivisa di
    iCloud; titoli, didascalie e parole chiave), testo identico.
  - `struct SpaceWarning: View`: l'avviso di oggi sullo spazio iCloud pieno, testo identico.
  - `struct JobBadge: View`, con `init(job: Job, live: AppModel.LiveItem?)`, il segno sopra la miniatura:
    - `isFinished` compresso: ✓ verde e `−NN %`;
    - in lavorazione (`live`): anello `Palette.gold` con `live.progress` e il nome della fase;
    - `skipped`: segno grigio e la nota breve;
    - `failed`: segno arancione;
    - `pending`: nessun segno (la cella è sbiadita).

- [ ] **Passo 1:** si scrivono i due file, poi `xcodegen generate` e la compilazione. Atteso: `BUILD SUCCEEDED`.
- [ ] **Passo 2:** `grep -n "isNetworkAccessAllowed" Sources/App/ThumbnailLoader.swift`. Atteso: una riga con `= false`.
- [ ] **Passo 3:** commit `Miniature da Foto senza download e componenti condivisi`.

### Compito 7: Finestra con barra laterale e sezioni della libreria (App)

**File:**
- Crea: `Sources/App/Views/RootView.swift`, `Sources/App/Views/WelcomeCards.swift`,
  `Sources/App/Views/Sidebar.swift`, `Sources/App/Views/LibrarySections.swift`
- Modifica: `Sources/App/OSxPhotoCompressorApp.swift`. Rimangono solo `OSxPhotoCompressorApp`, `UpdateToggle` e
  le Impostazioni; `RootView`, `PermissionView`, `DeniedView`, `ScanningView`, `AnalysisView`, `StatTile`,
  `RunView`, `PausedView` e `FinishedView` si tolgono da qui. I testi di sicurezza si copiano prima nei
  componenti del Compito 6.

**Interfacce:**
- Usa: AppModel (Compito 5), componenti e vetro (Compiti 4 e 6).
- Produce:
  - `struct RootView: View`. Con `.needsPermission`, `.denied` o `isFirstScan` mostra le schede a tutta
    finestra: `PermissionCard`, `DeniedCard`, `FirstScanCard`. In tutti gli altri casi mostra `MainSplitView`.
    L'avviso rosso (`RecoverOriginalsBanner`) resta sopra entrambe.
  - `struct MainSplitView: View`: `NavigationSplitView` con `Sidebar` e `SectionDetail(section:)`.
    - La toolbar contiene:
      - il `Picker` della qualità, segmentato, disabilitato se `!canStart`;
      - l'avanzamento dell'analisi, se `inlineScanProgress` non è nil;
      - "Rianalizza", abilitato in `ready`, `paused` e `finished` se `!cleaning`;
      - "Prova" (`glassButton`);
      - "Comprimi…" (`glassButton(prominent: true)`): apre il foglio del Compito 8; per ora è un segnaposto
        disabilitato;
      - "Pausa" se la fase è `running`, "Riprendi" se è `paused`.
    - In fondo al contenuto ci sono le `BannerBar` per `model.update` e `model.message`.
    - Lo sfondo del dettaglio è `Palette.background`.
  - `struct Sidebar: View`: due sezioni, "Libreria" e "Lavori", con i conteggi del documento. "In corso" compare
    solo se `isWorking` e mostra `"\(progress.done)/\(progress.total)"`. "Prova" mostra il numero dei
    `lastTestJobs` compressi.
  - `struct OverviewSection`, dall'alto in basso:
    - una barra di vetro "Riprendi" se `resumable` non è nil (testo di oggi);
    - tre `StatTile`: video nella libreria, da comprimere, spazio recuperabile in cremisi;
    - "I più pesanti" (`topVideos`) con miniatura, nome e peso → peso stimato;
    - il riquadro "Avvertenze", cioè `SafetyWarnings`, chiuso con i titoli e aperto con un clic.
  - `ToCompressSection`: ordinamento per peso o per data, con un `Picker`.
  - `ExcludedSection`: `excludedByReason`, con il motivo come intestazione.

- [ ] **Passo 1:** si scrivono le viste; per Prova, In corso, Completati e Originali da rivedere, `SectionDetail`
  mostra per ora un `Text` segnaposto. Poi `xcodegen generate`, compilazione e suite dei test. Atteso: tutto verde.
- [ ] **Passo 2:** si avvia l'app (`open build/check/Build/Products/Debug/OSxPhotoCompressor.app`). Dopo una
  ricompilazione Foto può chiedere di nuovo il permesso: si controlla subito la schermata e, se serve, si chiede
  all'utente di concederlo.
- [ ] **Passo 3:** screenshot di Panoramica, Da comprimere ed Esclusi, nell'aspetto chiaro e in quello scuro
  (si cambia l'aspetto di sistema). Si controlla che ci siano vetro, colori e miniature.
- [ ] **Passo 4:** "Rianalizza": la finestra resta con la barra laterale e l'avanzamento compare nella toolbar.
- [ ] **Passo 5:** si verifica che nel registro di Foto non sia partito nessun download: in Panoramica le
  miniature dei video solo su iCloud restano segnaposto.
- [ ] **Passo 6:** si scorre "Da comprimere" (centinaia di video) dall'inizio alla fine: lo scorrimento è fluido
  e la CPU torna a riposo appena ci si ferma.
- [ ] **Passo 7:** commit `Finestra con barra laterale, schede iniziali e sezioni della libreria`.

### Compito 8: Foglio "Comprimi…" (App)

**File:**
- Crea: `Sources/App/Views/CompressSheet.swift`
- Modifica: `Sources/App/Views/RootView.swift` (collega il pulsante della toolbar)

**Interfacce:**
- Produce: `struct CompressSheet: View`, aperto con `.sheet(isPresented:)` da "Comprimi…". Contiene:
  - il titolo `"Comprimere \(n) video?"`;
  - il peso prima → dopo stimato (`eligibleBytes` → `eligibleBytes − estimatedSavings`) e il nome della qualità;
  - il `Picker` `.radioGroup` su `model.settings.deleteMode`, con le stesse due etichette di oggi;
  - subito sotto, `SpaceWarning` e `SafetyWarnings(expanded: true)`;
  - "Annulla" (`.cancelAction`) e "Comprimi" (prominente, **senza** scorciatoia Invio), che chiude il foglio e
    chiama `startAll()`.
  "Comprimi" è disabilitato se `!canStart` o se non c'è nessun video idoneo.

- [ ] **Passo 1:** si scrive il foglio e lo si collega, poi si compila. Atteso: `BUILD SUCCEEDED`.
- [ ] **Passo 2:** si apre il foglio nell'app e si fa uno screenshot: si controlla che i tre avvisi siano visibili
  insieme alla scelta degli originali. Si chiude con Annulla, **senza avviare** il lavoro definitivo.
- [ ] **Passo 3:** commit `Foglio di conferma con la scelta degli originali e tutti gli avvisi`.

### Compito 9: Sezioni dei lavori (App)

**File:**
- Crea: `Sources/App/Views/JobSections.swift`
- Modifica: `Sources/App/Views/RootView.swift` (toglie i segnaposto)

**Interfacce:**
- Produce:
  - **`RunningSection`:**
    - in alto: titolo, `"\(done) di \(total) · risparmiati finora …"`, "Pausa" (o "Riprendi" in pausa) e
      `ProgressView(value: progress.fraction)` tinta d'oro;
    - la griglia di `batchJobs` nell'ordine di accodamento, con `VideoThumbnail(id:, duration: candidatesById[id]?.durationSeconds, dimmed: state == .pending)`
      e `JobBadge(job:, live: model.live[id])`;
    - clic su una cella: un popover con peso prima/dopo, qualità, PSNR (`"%.1f dB"`) e la nota.
  - **`TestSection`:**
    - in alto: "Mostra nel Finder" su `AppModel.localTestFolder` e la riga
      "La cartella si svuota alla prova successiva.";
    - la griglia dei `lastTestJobs` con peso prima → dopo e percentuale; i saltati e i falliti con la nota;
    - "Confronta" su ogni elemento `checkedLocally`, che apre il confronto con
      `openWindow(id: "compare", value: job.originalId)`;
    - se `lastTestJobs` è vuoto, un testo che spiega come fare una prova.
  - **`CompletedSection`:**
    - una sezione per ogni `completedGroups`;
    - per il lotto `currentBatch` non di prova:
      - "Elimina \(n) originali verificati…" se `verifiedJobs` non è vuoto (disabilitato se `cleaning`);
      - il riquadro "Spazio liberato" (`freedBytes`) oppure "Risparmio potenziale" (`potentialBytes`);
      - il testo di oggi su `lastDeletedCount`, identico, con "Apri Foto";
    - in fondo: "Copia rapporto diagnostico", "Segnala un problema…" e la versione.
  - **`ReviewSection`:** `"\(reviewAlbumCount) originali nell'album \"\(OriginalsCleaner.reviewAlbumTitle)\""`,
    "Apri Foto" e il testo di oggi sulla modalità "Raccogli in un album" e sullo spazio iCloud pieno.

- [ ] **Passo 1:** si scrivono le sezioni, poi compilazione e suite dei test. Atteso: tutto verde.
- [ ] **Passo 2:** si avvia una prova locale con l'app compilata:
  `open build/check/Build/Products/Debug/OSxPhotoCompressor.app --args --autotest --prova-ampia 8`. La cartella
  della prova si svuota da sola.
  - **Durante il lavoro:** si sceglie "In corso". La griglia mostra gli anelli d'oro e i conteggi salgono con i
    video della prova locale (prima restavano a 0). Uno screenshot.
  - **A lavoro finito:** la selezione passa a "Prova", parte l'analisi automatica nella toolbar e la griglia
    mostra i video con "Confronta". Uno screenshot.
- [ ] **Passo 3:** commit `Sezioni In corso, Prova, Completati e Originali da rivedere`.

### Compito 10: Finestra del confronto (App)

**File:**
- Crea: `Sources/App/Views/Compare/CompareView.swift`, `ComparePlayerModel.swift`, `PlayerLayerView.swift`
- Modifica: `Sources/App/OSxPhotoCompressorApp.swift`, aggiunge
  `WindowGroup("Confronto", id: "compare", for: String.self) { $id in CompareView(jobId: id).environmentObject(model) }`

**Interfacce:**
- Usa: `ComparisonComposition`, `ComparisonSettings`, `CompareLayout` (Compiti 2 e 3).
- Produce:
  - `@MainActor final class ComparePlayerModel: ObservableObject`, con:
    - `init(original: URL, copy: URL)`; `func load() async` (gli errori vanno in `@Published var error: String?`);
    - `let player = AVPlayer()`;
    - `@Published` per `mode`, `wipe`, `zoom` (1, 2 o 4), `center`, `isPlaying`, `currentTime`, `duration`;
    - `func setMode(_:)`, `setWipe(_:)`, `setZoom(_:)`, `pan(by: CGSize, paneSize: CGSize)`,
      `togglePlay()`, `step(_ n: Int)` (con `player.currentItem?.step(byCount:)`), `seek(to: Double)`.
    Ogni cambio di modalità, tendina, zoom o centro aggiorna `ComparisonSettings` e riassegna
    `item.videoComposition = composition.videoComposition()`, così anche in pausa il fotogramma si ridisegna.
  - `struct PlayerLayerView: NSViewRepresentable`: un `NSView` con un `AVPlayerLayer` (`videoGravity = .resizeAspect`),
    senza i controlli di sistema. Il livello viene esposto alla vista per calcolare `videoRect`.
  - `struct CompareView: View`, con `init(jobId: String)`:
    - in alto: il nome, `"A → B · −NN %"` e `"PSNR %.1f dB"` (dal job), in capsule di vetro;
    - al centro: il player, con le etichette "Originale"/"Copia" in capsule di vetro;
    - nella tendina: la linea `Palette.gold` larga 2 pt con la maniglia ⇔, trascinabile
      (`CompareLayout.wipeFraction`);
    - con zoom > 1: il trascinamento sul video sposta il centro;
    - in basso, una barra di vetro con ⏮ ⏯ ⏭, la barra del tempo, il selettore dello zoom e quello
      Affiancati/Tendina;
    - tastiera: spazio = play/pausa, ←/→ = un fotogramma.
    La finestra è ridimensionabile, con dimensione minima 900×600.
    Se il job non c'è più o mancano i file, un messaggio al posto del player.

- [ ] **Passo 1:** si scrivono le viste, poi `xcodegen generate` e la compilazione. Atteso: `BUILD SUCCEEDED`.
- [ ] **Passo 2:** dalla sezione Prova si apre "Confronta" su un video SDR e su uno HDR, se ce n'è uno nella
  prova. Si controlla:
  - play e pausa;
  - fotogramma avanti e indietro;
  - la tendina trascinata in pausa si ridisegna subito;
  - zoom 4× con spostamento, sulla stessa zona in entrambi i riquadri;
  - un video verticale appare dritto;
  - il video HDR, sullo schermo del Mac, ha luci più brillanti del bianco dell'interfaccia (EDR), non spente
    come un video SDR.
  Uno screenshot per vista.
- [ ] **Passo 3:** con la prova successiva la cartella si svuota: un confronto aperto su un file sparito mostra il
  messaggio, e l'app non si chiude.
- [ ] **Passo 4:** commit `Confronto originale/copia: affiancati, tendina, zoom, fotogramma per fotogramma`.

### Compito 11: Verifica finale e note

**File:**
- Modifica: `CHANGELOG.md` (una voce: nuova interfaccia, miniature, confronto, avanzamento della prova locale
  corretto)

- [ ] **Passo 1:** suite completa dei test. Atteso: tutti verdi, compresi i 65 di prima.
- [ ] **Passo 2:** `grep -rn "glassEffect\|GlassEffectContainer\|\.glass\b\|\.glassProminent" Sources/App | grep -v Views/Glass.swift`.
  Atteso: nessun risultato. La compilazione con `MACOSX_DEPLOYMENT_TARGET` 14.0 non dà errori di disponibilità.
- [ ] **Passo 3:** si confrontano i testi degli avvisi con quelli del commit `0c8e8d5`:
  `git show 0c8e8d5:Sources/App/OSxPhotoCompressorApp.swift | grep -c "spazio iCloud è pieno"` e lo stesso
  `grep` su `Sources/App/Views`. Atteso: ogni frase di avviso di prima è ancora presente.
- [ ] **Passo 4:** si legge `AppModel.run()` e si controlla l'ordine: eliminazione o raccolta, poi cambio di
  sezione, poi `scan()`. Che `scan()` non azzeri `lastDeletedCount` né `message` è un controllo sul codice,
  perché l'eliminazione vera non si prova durante la beta.
- [ ] **Passo 5:** non si può avviare l'app su macOS 14/15 da qui. Lo si scrive nel CHANGELOG come "da
  provare", e il ripiego `.regularMaterial` si controlla leggendo `Glass.swift`.
- [ ] **Passo 6:** commit `Note della nuova interfaccia`.
