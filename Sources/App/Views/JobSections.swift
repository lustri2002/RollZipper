import SwiftUI

// Sezioni dei lavori: In corso, Prova, Completati, Originali da rivedere.

private func percentSaved(_ j: Job) -> String? {
    guard let n = j.newBytes, j.originalBytes > 0, j.state.isCompressed else { return nil }
    return "−\(Int((Double(j.originalBytes - n) / Double(j.originalBytes) * 100).rounded())) %"
}

/// Cella di un video del lotto: miniatura, segno di stato e, sotto, il peso.
private struct JobCell<Footer: View>: View {
    @EnvironmentObject var model: AppModel
    let job: Job
    @ViewBuilder var footer: () -> Footer
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            VideoThumbnail(id: job.displayAssetId,
                           duration: (model.candidatesById[job.originalId] ?? model.candidatesById[job.displayAssetId])?.durationSeconds,
                           dimmed: job.state == .pending)
                .overlay { JobBadge(job: job, live: model.live[job.originalId]) }
                .onTapGesture { showDetails = true }
                .popover(isPresented: $showDetails, arrowEdge: .bottom) { JobDetails(job: job).padding(14).frame(width: 300) }
            footer()
        }
    }
}

private struct JobDetails: View {
    let job: Job
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: job.filename).font(.headline.monospaced())
            if let n = job.newBytes, job.state.isCompressed {
                Text(verbatim: "\(job.originalBytes.bytes) → \(n.bytes)  \(percentSaved(job) ?? "")")
            } else {
                Text(verbatim: job.originalBytes.bytes)
            }
            if let q = job.quality { Text("Qualità \(q, specifier: "%.2f")").foregroundStyle(.secondary) }
            if let p = job.meanPSNR { Text("PSNR medio \(p, specifier: "%.1f") dB").foregroundStyle(.secondary) }
            if let note = job.note { Text(verbatim: NoteText.display(note)).foregroundStyle(job.state == .failed ? .orange : .secondary) }
        }
        .font(.callout)
        .textSelection(.enabled)
    }
}

private func sizeLine(_ j: Job) -> some View {
    Group {
        if let n = j.newBytes, j.state.isCompressed {
            Text(verbatim: "\(j.originalBytes.bytes) → \(n.bytes)")
        } else {
            Text(verbatim: j.originalBytes.bytes).foregroundStyle(.secondary)
        }
    }
    .font(.caption)
}

/// Motivo per cui un video non è stato compresso, sotto la cella.
private func leftOutNote(_ j: Job) -> some View {
    (j.note.map { Text(verbatim: NoteText.display($0)) } ?? (j.state == .failed ? Text("errore") : Text("saltato")))
        .font(.caption).foregroundStyle(j.state == .failed ? .orange : .secondary).lineLimit(2)
}

// MARK: - In corso

struct RunningSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let p = model.progress
        let items = model.sortedBatchJobs
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader(model.isRunning ? "In corso" : "In pausa",
                              subtitle: "\(p.done) di \(p.total) · risparmiati finora \(p.savedBytes.bytes)") {
                    if model.isRunning {
                        Button { Task { await model.pause() } } label: { Label("Pausa", systemImage: "pause.fill") }.glassButton()
                    } else if model.isWorking {
                        Button { Task { await model.resume() } } label: { Label("Riprendi", systemImage: "play.fill") }
                            .glassButton(prominent: true).disabled(model.cleaning)
                    }
                }
                ProgressView(value: p.fraction).tint(Palette.gold)
                if p.skipped + p.failed > 0 {
                    Text("Saltati \(p.skipped) · errori \(p.failed)").font(.callout).foregroundStyle(.secondary)
                }
                VideoGrid(items) { j in
                    JobCell(job: j) { sizeLine(j) }
                }
                Text(model.isRunning
                     ? "Il Mac non andrà in stop durante il lavoro. Puoi chiudere l'app: riprenderà da dove si è fermata."
                     : "\(items.filter { $0.state == .pending }.count) video ancora da elaborare. Nessun originale è stato eliminato.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(24)
        }
    }
}

// MARK: - Prova

struct TestSection: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let items = model.lastTestJobs
        let p = BatchProgress(jobs: items)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Prova", subtitle: items.isEmpty ? nil : LocalizedStringKey("\(p.compressed) video compressi · risparmio \(p.savedBytes.bytes)")) {
                    Button { NSWorkspace.shared.open(model.lastTestFolder) } label: { Label("Mostra nel Finder", systemImage: "folder") }
                        .glassButton()
                }
                if items.isEmpty {
                    Text(AppModel.localTests
                         ? "La prova comprime pochi video rappresentativi e li salva nella cartella \"\(CompressionPipeline.currentLanguageTestFolder.lastPathComponent)\" in Filmati, accanto agli originali: niente entra in Foto né in iCloud. La cartella si svuota a ogni nuova prova. Premi \"Prova\" nella barra in alto."
                         : "La prova comprime pochi video rappresentativi e li mette nell'album \"\(AppModel.testAlbumDisplayTitle)\", senza eliminare nulla.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Copie e originali sono nella cartella \"\(model.lastTestFolder.lastPathComponent)\" in Filmati. La cartella si svuota alla prova successiva. In Foto non è cambiato nulla.")
                        .font(.callout).foregroundStyle(.secondary)
                    VideoGrid(items) { j in
                        JobCell(job: j) {
                            if j.state == .checkedLocally {
                                HStack {
                                    sizeLine(j)
                                    Spacer(minLength: 2)
                                    Button("Confronta") { openWindow(id: "compare", value: j.originalId) }
                                        .controlSize(.small).glassButton()
                                }
                            } else {
                                leftOutNote(j)
                            }
                        }
                    }
                }
            }
            .padding(24)
        }
    }
}

// MARK: - Completati

struct CompletedSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let groups = model.completedGroups
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Completati", subtitle: groups.isEmpty ? LocalizedStringKey("Ancora nessun video compresso in Foto.") : nil)
                if let n = model.lastDeletedCount, n > 0 {
                    // mai un invito a svuotare "Eliminati di recente": lì può esserci l'unica copia di un video
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(n) originali spostati in \"Eliminati di recente\": Foto li elimina definitivamente dopo 30 giorni e fino ad allora di norma si possono recuperare (non se lo spazio iCloud è pieno). Prima di svuotare \"Eliminati di recente\" a mano, controlla in Foto che le copie compresse ci siano.")
                        Button("Apri Foto") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }.glassButton()
                    }
                    .padding(12).glassSurface()
                }
                ForEach(groups, id: \.batch) { g in
                    let isCurrent = g.batch == model.currentBatch
                    let date = g.date.formatted(date: .abbreviated, time: .shortened)
                    Text("Lavoro del \(date) · \(g.jobs.count) video compressi").font(.title3.bold()).padding(.top, 6)
                    if isCurrent, !model.batchJobs.contains(where: \.isTest), !model.currentBatchIsComplete {
                        Text("Lavoro in pausa: gli originali si potranno eliminare quando tutti i video del lavoro saranno elaborati.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if isCurrent, !model.batchJobs.contains(where: \.isTest), model.currentBatchIsComplete {
                        HStack(spacing: 12) {
                            if model.freedBytes > 0 {
                                StatTile(title: "Spazio liberato", value: model.freedBytes.bytes, detail: "", highlight: true)
                            } else {
                                StatTile(title: "Risparmio potenziale", value: model.potentialBytes.bytes,
                                         detail: "si ottiene eliminando gli originali", highlight: true)
                            }
                            if !model.verifiedJobs.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Button("Elimina \(model.verifiedJobs.count) originali verificati…") { Task { await model.deleteOriginals() } }
                                        .glassButton(prominent: true)
                                        .disabled(!model.canStart)
                                    SpaceWarning()
                                }
                                .frame(maxWidth: 380, alignment: .leading)
                            }
                        }
                    }
                    VideoGrid(g.jobs) { j in
                        JobCell(job: j) {
                            HStack {
                                sizeLine(j)
                                if j.state == .originalDeleted {
                                    Image(systemName: "trash").font(.caption2).foregroundStyle(.secondary).help("Originale eliminato")
                                }
                            }
                        }
                    }
                    let left = model.leftOutByBatch[g.batch] ?? []
                    if !left.isEmpty {
                        Text("Non compressi · \(left.count)").font(.headline).padding(.top, 4)
                        VideoGrid(left) { j in
                            JobCell(job: j) { leftOutNote(j) }
                        }
                    }
                }
                HStack {
                    Button("Copia rapporto diagnostico") { Task { await model.copyDiagnostics() } }.glassButton()
                    Button("Segnala un problema…") { NSWorkspace.shared.open(AppInfo.newIssueURL) }.glassButton()
                    Spacer()
                    Text("Versione \(AppInfo.version) · beta").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 8)
            }
            .padding(24)
        }
    }
}

// MARK: - Originali da rivedere

struct ReviewSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Originali da rivedere")
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(model.reviewAlbumCount) originali nell'album \"\(OriginalsCleaner.reviewAlbumDisplayTitle)\"").font(.title3.bold())
                    if model.reviewAlbumCheckFailed {
                        Label("L'ultimo controllo dell'album non è riuscito: non eliminarne i video finché un'altra analisi (\"Rianalizza\") non riesce.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Text("Con la scelta \"Raccogli in un album, li elimino io\" gli originali dei video compressi e verificati finiscono in questo album. Controlla in Foto le copie compresse, poi elimina gli originali dall'album quando vuoi.")
                    SpaceWarning()
                    Button("Apri Foto") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }
                        .glassButton(prominent: true)
                }
                .padding(16)
                .glassSurface()
            }
            .padding(24)
        }
    }
}
