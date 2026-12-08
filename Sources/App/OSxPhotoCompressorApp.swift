import Photos
import SwiftUI

@main
struct OSxPhotoCompressorApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        // una sola finestra: due finestre potrebbero avviare analisi e lavori in parallelo
        Window("OSxPhotoCompressor", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 760, minHeight: 560)
                .task { if case .scanning = model.phase { await model.scan() } }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .help) {
                Button("Copia rapporto diagnostico") { Task { await model.copyDiagnostics() } }
                Button("Segnala un problema…") { NSWorkspace.shared.open(AppInfo.newIssueURL) }
            }
        }

        // Impostazioni (⌘,) raggiungibili anche senza accesso a Foto
        Settings {
            Form { UpdateToggle() }
                .padding(20)
                .frame(width: 460)
        }
    }
}

struct UpdateToggle: View {
    @AppStorage(UpdateChecker.enabledKey) private var enabled = true
    var body: some View {
        Toggle("Controlla gli aggiornamenti all'avvio (unica connessione di rete: una richiesta senza cookie né identificativi a GitHub, che vede l'indirizzo IP)",
               isOn: $enabled)
            .font(.footnote)
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // visibile in ogni schermata finché resta un originale da recuperare
            if !model.originalsToRecover.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(model.originalsToRecover.count) originali sono in \"Eliminati di recente\" ma la loro copia compressa non è più nella libreria: **non svuotare \"Eliminati di recente\"** e recuperali da lì, se ci sono ancora (con lo spazio iCloud pieno Foto può averli eliminati subito). L'avviso sparisce quando sono di nuovo nella libreria (o, per quelli eliminati da oltre 30 giorni, non è più possibile recuperarli).",
                          systemImage: "exclamationmark.triangle.fill")
                    ScrollView {
                        Text(model.originalsToRecover.map(\.filename).joined(separator: "\n"))
                            .font(.callout.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 90)
                }
                    .foregroundStyle(.white)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red)
            }
            switch model.phase {
            case .needsPermission: PermissionView()
            case .denied: DeniedView()
            case .scanning(let p): ScanningView(progress: p)
            case .ready: AnalysisView()
            case .running(let isTest): RunView(isTest: isTest)
            case .paused(let isTest): PausedView(isTest: isTest)
            case .finished(let isTest): FinishedView(isTest: isTest)
            }
            if let u = model.update {
                HStack {
                    Image(systemName: "arrow.down.circle")
                    Text("È disponibile la versione \(u.version).").font(.callout)
                    Spacer()
                    Button("Apri su GitHub") { NSWorkspace.shared.open(u.url) }
                    Button("Chiudi") { model.update = nil }.buttonStyle(.borderless)
                }
                .padding(10)
                .background(.thinMaterial)
            }
            if let m = model.message {
                HStack {
                    Image(systemName: "info.circle")
                    Text(m).font(.callout)
                    Spacer()
                    Button("Chiudi") { model.message = nil }.buttonStyle(.borderless)
                }
                .padding(10)
                .background(.thinMaterial)
            }
        }
    }
}

// MARK: - permessi

struct PermissionView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.stack").font(.system(size: 54)).foregroundStyle(.tint)
            Text("Libera spazio su iCloud comprimendo i tuoi video").font(.title.bold())
            VStack(alignment: .leading, spacing: 8) {
                Label("Data, ora, fuso orario, posizione e album restano identici.", systemImage: "checkmark.seal")
                Label("Tutto avviene sul tuo Mac: nessun video lascia il computer.", systemImage: "lock.shield")
                Label("Gli originali vanno in \"Eliminati di recente\" solo dopo la verifica.", systemImage: "arrow.uturn.backward.circle")
            }
            .font(.callout)
            Button("Consenti l'accesso a Foto") { Task { await model.requestAccess() } }
                .buttonStyle(.borderedProminent).controlSize(.large)
            Text("Scegli \"Accesso completo\": serve per leggere gli originali e sostituirli.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DeniedView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "hand.raised").font(.system(size: 44))
            Text("Serve l'accesso completo a Foto").font(.title2.bold())
            Text("Apri Impostazioni di Sistema → Privacy e sicurezza → Foto e imposta OSxPhotoCompressor su \"Accesso completo\", poi riapri l'app.")
                .multilineTextAlignment(.center).frame(maxWidth: 440)
            Button("Apri Impostazioni") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScanningView: View {
    let progress: Double
    var body: some View {
        VStack(spacing: 14) {
            ProgressView(value: progress).frame(width: 320)
            Text("Analisi della libreria… \(Int(progress * 100)) %").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - analisi

struct AnalysisView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let s = model.summary {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let r = model.resumable {
                        GroupBox {
                            HStack {
                                Image(systemName: "pause.circle").font(.title2)
                                Text(r.isTest ? "Una prova è rimasta a metà." : "Un lavoro di compressione è rimasto a metà.")
                                Spacer()
                                Button("Riprendi") { Task { await model.resume() } }.buttonStyle(.borderedProminent)
                            }
                            .padding(6)
                        }
                    }
                    HStack(alignment: .top, spacing: 14) {
                        StatTile(title: "Video nella libreria", value: "\(s.videoCount)", detail: s.videoBytes.bytes)
                        StatTile(title: "Da comprimere", value: "\(s.eligibleCount)", detail: s.eligibleBytes.bytes)
                        StatTile(title: "Spazio recuperabile (stima)", value: s.estimatedSavings.bytes,
                                 detail: s.eligibleBytes > 0 ? "−\(Int(Double(s.estimatedSavings) / Double(s.eligibleBytes) * 100)) % sui video compressi" : "",
                                 highlight: true)
                    }

                    GroupBox("Impostazioni") {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Qualità", selection: $model.settings.preset) {
                                Text("Massima").tag(QualityPreset.maximum)
                                Text("Bilanciata (consigliata)").tag(QualityPreset.balanced)
                                Text("Massimo risparmio").tag(QualityPreset.maxSavings)
                            }
                            .pickerStyle(.segmented)
                            Picker("Originali", selection: $model.settings.deleteMode) {
                                Text("Elimina automaticamente dopo la verifica").tag(DeleteMode.automatic)
                                Text("Raccogli in un album, li elimino io").tag(DeleteMode.manualReview)
                            }
                            .pickerStyle(.radioGroup)
                            Text("In modalità automatica macOS chiede un'unica conferma a fine lavoro. Gli originali restano recuperabili per 30 giorni in \"Eliminati di recente\", ma **se lo spazio iCloud è pieno Foto può eliminare subito**, anche quando elimini tu dall'album: libera spazio iCloud prima di eliminare.")
                                .font(.footnote).foregroundStyle(.secondary)
                            Label {
                                Text("**Libreria foto condivisa di iCloud:** macOS non permette alle app di sapere se un video fa parte della Libreria condivisa. Eliminarne l'originale lo toglie anche agli altri partecipanti. Se la usi, durante la beta scegli \"Raccogli in un album\" e controlla prima di eliminare.")
                                    .font(.footnote)
                            } icon: { Image(systemName: "person.2.badge.gearshape").foregroundStyle(.orange) }
                            Label {
                                Text("**Titoli, didascalie e parole chiave scritti solo in Foto** non vengono trasferiti alla copia da questa versione dell'app. Se li usi, scegli \"Raccogli in un album\" e controlla le copie prima di eliminare gli originali.")
                                    .font(.footnote)
                            } icon: { Image(systemName: "text.bubble").foregroundStyle(.orange) }
                            UpdateToggle()
                        }
                        .padding(6)
                    }

                    HStack {
                        Button {
                            Task { await model.startTest() }
                        } label: { Label("Prova su \(model.testSet.count) video", systemImage: "testtube.2") }
                        .controlSize(.large)
                        Button {
                            Task { await model.startAll() }
                        } label: { Label("Comprimi \(s.eligibleCount) video", systemImage: "arrow.down.right.and.arrow.up.left") }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(s.eligibleCount == 0)
                        Spacer()
                        Button("Rianalizza") { Task { await model.scan() } }.buttonStyle(.borderless)
                    }
                    Text(AppModel.localTests
                         ? "La prova comprime pochi video rappresentativi e li salva nella cartella \"\(AppModel.localTestFolder.lastPathComponent)\" in Filmati, accanto agli originali: niente entra in Foto né in iCloud. La cartella si svuota a ogni nuova prova."
                         : "La prova comprime pochi video rappresentativi e li mette nell'album \"\(AppModel.testAlbum)\", senza eliminare nulla.")
                        .font(.footnote).foregroundStyle(.secondary)

                    if !s.skipped.isEmpty {
                        GroupBox("Esclusi automaticamente") {
                            HStack(spacing: 16) {
                                ForEach(s.skipped.sorted { $0.value > $1.value }, id: \.key) { k, v in
                                    VStack(alignment: .leading) {
                                        Text("\(v)").font(.headline)
                                        Text(k.label).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .padding(6)
                        }
                    }

                    GroupBox("I video più pesanti") {
                        VStack(spacing: 4) {
                            ForEach(model.topVideos) { c in
                                HStack {
                                    Text(c.filename).font(.system(.body, design: .monospaced))
                                    Text(c.creationDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "").foregroundStyle(.secondary)
                                    Spacer()
                                    Text(c.fileSize.bytes)
                                    Text("→ ~\(c.estimatedOutputSize.bytes)").foregroundStyle(.green)
                                }
                                .font(.callout)
                            }
                        }
                        .padding(6)
                    }
                }
                .padding(24)
            }
        }
    }
}

struct StatTile: View {
    let title: String, value: String, detail: String
    var highlight = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(highlight ? Color.accentColor : .primary)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }
}

// MARK: - avanzamento

struct RunView: View {
    @EnvironmentObject var model: AppModel
    let isTest: Bool

    var body: some View {
        let batch = model.batchJobs
        let done = batch.filter { [.verified, .originalDeleted, .skipped, .failed].contains($0.state) }
        let total = batch.count
        VStack(alignment: .leading, spacing: 18) {
            Text(isTest ? "Prova in corso" : "Compressione in corso").font(.title.bold())
            HStack(spacing: 14) {
                StatTile(title: "Completati", value: "\(done.count) / \(total)", detail: "")
                StatTile(title: "Risparmio (originali ancora presenti)", value: model.potentialBytes.bytes, detail: "", highlight: true)
                StatTile(title: "Saltati / errori",
                         value: "\(done.filter { $0.state == .skipped }.count) / \(done.filter { $0.state == .failed }.count)", detail: "")
            }
            ProgressView(value: Double(done.count), total: Double(max(1, total)))
            ForEach(model.live.values.sorted { $0.filename < $1.filename }) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.filename).font(.system(.body, design: .monospaced))
                        Spacer()
                        Text(item.step).foregroundStyle(.secondary)
                    }
                    ProgressView(value: item.progress)
                }
            }
            Spacer()
            HStack {
                Text("Il Mac non andrà in stop durante il lavoro. Puoi chiudere l'app: riprenderà da dove si è fermata.")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Pausa") { Task { await model.pause() } }
            }
        }
        .padding(24)
    }
}

struct PausedView: View {
    @EnvironmentObject var model: AppModel
    let isTest: Bool
    var body: some View {
        let batch = model.batchJobs
        VStack(spacing: 16) {
            Image(systemName: "pause.circle").font(.system(size: 48))
            Text(isTest ? "Prova in pausa" : "Compressione in pausa").font(.title2.bold())
            Text("\(batch.filter { $0.state == .pending }.count) video ancora da elaborare. Nessun originale è stato eliminato.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Riprendi") { Task { await model.resume() } }.buttonStyle(.borderedProminent)
                Button("Torna all'analisi") { Task { await model.scan() } }.disabled(model.cleaning)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - fine

struct FinishedView: View {
    @EnvironmentObject var model: AppModel
    let isTest: Bool

    var body: some View {
        let relevant = model.batchJobs
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(isTest ? "Prova completata" : "Lavoro completato").font(.title.bold())
                HStack(spacing: 14) {
                    StatTile(title: "Compressi e verificati", value: "\(relevant.filter { [.verified, .originalDeleted, .checkedLocally].contains($0.state) }.count)", detail: "")
                    if model.freedBytes > 0 {
                        StatTile(title: "Spazio liberato", value: model.freedBytes.bytes, detail: "", highlight: true)
                    } else {
                        StatTile(title: "Risparmio potenziale", value: model.potentialBytes.bytes,
                                 detail: isTest && AppModel.localTests ? "sui video della prova" : "si ottiene eliminando gli originali", highlight: true)
                    }
                    StatTile(title: "Saltati / errori",
                             value: "\(relevant.filter { $0.state == .skipped }.count) / \(relevant.filter { $0.state == .failed }.count)", detail: "")
                }

                if let n = model.lastDeletedCount, n > 0 {
                    // mai un invito a svuotare "Eliminati di recente": lì può esserci l'unica copia di un video
                    Text("\(n) originali spostati in \"Eliminati di recente\": Foto li elimina definitivamente dopo 30 giorni e fino ad allora di norma si possono recuperare (non se lo spazio iCloud è pieno). Prima di svuotare \"Eliminati di recente\" a mano, controlla in Foto che le copie compresse ci siano.")
                    Button("Apri Foto") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }
                }
                if isTest, AppModel.localTests {
                    Text("Copie e originali sono nella cartella \"\(AppModel.localTestFolder.lastPathComponent)\" in Filmati: confrontali con QuickTime o nel Finder. In Foto non è cambiato nulla.")
                    HStack {
                        Button("Mostra nel Finder") { NSWorkspace.shared.open(AppModel.localTestFolder) }
                        Button("Torna all'analisi") { Task { await model.scan() } }.disabled(model.cleaning).buttonStyle(.borderedProminent)
                    }
                } else if isTest {
                    if model.lastDeletedCount == nil {
                        Text("Apri Foto e guarda l'album \"\(AppModel.testAlbum)\": confronta qualità, data, ora e luogo con gli originali. Gli originali non sono stati toccati.")
                    }
                    HStack {
                        Button("Elimina gli originali della prova…") { Task { await model.deleteOriginals() } }
                            .disabled(model.verifiedJobs.isEmpty || model.cleaning)
                        Button("Torna all'analisi") { Task { await model.scan() } }.disabled(model.cleaning).buttonStyle(.borderedProminent)
                    }
                } else if !model.verifiedJobs.isEmpty {
                    Button("Elimina \(model.verifiedJobs.count) originali verificati…") { Task { await model.deleteOriginals() } }
                        .disabled(model.cleaning)
                        .buttonStyle(.borderedProminent)
                }

                GroupBox("Dettaglio") {
                    VStack(spacing: 4) {
                        ForEach(relevant.sorted { $0.updatedAt > $1.updatedAt }) { j in
                            HStack {
                                Image(systemName: icon(j.state)).foregroundStyle(color(j.state))
                                Text(j.filename).font(.system(.body, design: .monospaced))
                                Spacer()
                                if let n = j.newBytes, [.verified, .originalDeleted, .checkedLocally].contains(j.state) {
                                    Text("\(j.originalBytes.bytes) → \(n.bytes)")
                                    if let q = j.quality, let p = j.meanPSNR {
                                        Text(String(format: "q %.2f · %.1f dB", q, p)).foregroundStyle(.secondary)
                                    }
                                } else if let note = j.note {
                                    Text(note).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .font(.callout)
                        }
                    }
                    .padding(6)
                }
                HStack {
                    Button("Torna all'analisi") { Task { await model.scan() } }.disabled(model.cleaning)
                    Spacer()
                    Button("Copia rapporto diagnostico") { Task { await model.copyDiagnostics() } }
                    Button("Segnala un problema…") { NSWorkspace.shared.open(AppInfo.newIssueURL) }
                }
                Text("Versione \(AppInfo.version) · beta").font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
        }
    }

    private func icon(_ s: JobState) -> String {
        switch s {
        case .verified, .originalDeleted, .checkedLocally: return "checkmark.circle.fill"
        case .skipped: return "arrow.uturn.right.circle"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "circle"
        }
    }
    private func color(_ s: JobState) -> Color {
        switch s {
        case .verified, .originalDeleted, .checkedLocally: return .green
        case .skipped: return .secondary
        case .failed: return .orange
        default: return .secondary
        }
    }
}
