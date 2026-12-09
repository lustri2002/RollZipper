import SwiftUI

// Componenti condivisi dalle sezioni: miniature, griglie, riquadri, barre d'avviso, avvisi di sicurezza.

/// Durata nel formato di Foto (m:ss, h:mm:ss oltre l'ora).
func durationLabel(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Miniatura quadrata di un video di Foto, caricata solo quando la cella è visibile.
struct VideoThumbnail: View {
    let id: String
    var duration: Double?
    var dimmed = false
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    // scaledToFill esce dal quadrato: il ritaglio nasconde l'eccesso ma non lo rende
                    // trasparente ai clic, che finirebbero sui pulsanti delle celle vicine
                    Image(nsImage: image).resizable().scaledToFill().allowsHitTesting(false)
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        Image(systemName: "video").font(.title2).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration {
                    Text(verbatim: durationLabel(duration))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(dimmed ? 0.45 : 1)
            .task(id: id) {
                // una richiesta annullata (cambio di video nella cella) non sovrascrive quella nuova
                let img = await ThumbnailLoader.shared.image(for: id)
                if !Task.isCancelled { image = img }
            }
    }
}

/// Griglia adattiva come in Foto: le celle (e le miniature) esistono solo quando sono visibili.
struct VideoGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    let cell: (Item) -> Cell

    init(_ items: [Item], @ViewBuilder cell: @escaping (Item) -> Cell) {
        self.items = items
        self.cell = cell
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 180), spacing: 8)], spacing: 8) {
            ForEach(items) { cell($0) }
        }
    }
}

/// Riquadro numerico di vetro.
struct StatTile: View {
    let title: LocalizedStringKey, value: String, detail: LocalizedStringKey
    var highlight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(highlight ? Palette.crimson : .primary)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface()
    }
}

/// Barra di vetro per gli avvisi in fondo al contenuto (nuova versione, messaggi).
struct BannerBar: View {
    let systemImage: String
    let text: String
    var actions: [(LocalizedStringKey, () -> Void)] = []

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
            // niente fixedSize verticale: fuori da una vista a scorrimento, per la misura minima della finestra
            // SwiftUI prova larghezza zero, il testo andrebbe a capo a ogni carattere e il contenuto
            // diventerebbe più alto dello schermo (tagliato sopra e sotto). Va a capo da solo.
            Text(verbatim: text).font(.callout)
            Spacer()
            ForEach(actions.indices, id: \.self) { i in
                Button(actions[i].0, action: actions[i].1).glassButton()
            }
        }
        .padding(10)
        .glassSurface(cornerRadius: 14)
    }
}

/// Avviso rosso sugli originali da recuperare: in ogni schermata, finché ce n'è uno.
struct RecoverOriginalsBanner: View {
    let jobs: [Job]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("\(jobs.count) originali sono in \"Eliminati di recente\" ma la loro copia compressa non è più nella libreria: **non svuotare \"Eliminati di recente\"** e recuperali da lì, se ci sono ancora (con lo spazio iCloud pieno Foto può averli eliminati subito). L'avviso sparisce quando sono di nuovo nella libreria (o, per quelli eliminati da oltre 30 giorni, non è più possibile recuperarli).",
                  systemImage: "exclamationmark.triangle.fill")
            ScrollView {
                Text(verbatim: jobs.map(\.filename).joined(separator: "\n"))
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
}

/// Avvisi sulla Libreria condivisa di iCloud e sui testi scritti in Foto (testo identico alla versione precedente).
struct SafetyWarnings: View {
    @State private var expanded: Bool

    init(expanded: Bool) { _expanded = State(initialValue: expanded) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack {
                    Label("Avvertenze", systemImage: "exclamationmark.bubble").font(.headline)
                    if !expanded {
                        Text("Libreria condivisa di iCloud · titoli scritti in Foto").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Label {
                    Text("**Libreria foto condivisa di iCloud:** macOS non permette alle app di sapere se un video fa parte della Libreria condivisa. Eliminarne l'originale lo toglie anche agli altri partecipanti. Se la usi, durante la beta scegli \"Raccogli in un album\" e controlla prima di eliminare.")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "person.2.badge.gearshape").foregroundStyle(.orange) }
                Label {
                    Text("**Titoli, didascalie e parole chiave scritti solo in Foto** non vengono trasferiti alla copia da questa versione dell'app. Se li usi, scegli \"Raccogli in un album\" e controlla le copie prima di eliminare gli originali.")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "text.bubble").foregroundStyle(.orange) }
            }
        }
        .padding(12)
        .glassSurface(tint: .orange)
    }
}

/// Avviso sullo spazio iCloud pieno (testo identico alla versione precedente).
struct SpaceWarning: View {
    var body: some View {
        Label {
            Text("In modalità automatica macOS chiede un'unica conferma a fine lavoro. Gli originali restano recuperabili per 30 giorni in \"Eliminati di recente\", ma **se lo spazio iCloud è pieno Foto può eliminare subito**, anche quando elimini tu dall'album: libera spazio iCloud prima di eliminare.")
                .font(.footnote).fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: "icloud.slash").foregroundStyle(.orange) }
    }
}

/// Segno sopra la miniatura di un video del lotto: fatto, in lavorazione, saltato, fallito, in coda.
struct JobBadge: View {
    let job: Job
    let live: AppModel.LiveItem?

    var body: some View {
        ZStack {
            if let live {
                VStack(spacing: 4) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.35), lineWidth: 5)
                        Circle().trim(from: 0, to: max(0.02, live.progress))
                            .stroke(Palette.gold, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 38, height: 38)
                    caption(Text(verbatim: live.step))
                }
            } else if job.state.isCompressed {
                corner("checkmark", .green)
                if let saved = savedPercent { caption(Text(verbatim: "−\(saved) %")).frame(maxHeight: .infinity, alignment: .bottom) }
            } else if job.state == .skipped {
                corner("minus", .gray)
                // il motivo è lungo e coprirebbe la durata: sta sotto la cella e nei dettagli
                caption(Text("saltato")).frame(maxHeight: .infinity, alignment: .bottom)
            } else if job.state == .failed {
                corner("exclamationmark", .orange)
                caption(Text("errore")).frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .padding(5)
    }

    private var savedPercent: Int? {
        guard let n = job.newBytes, job.originalBytes > 0 else { return nil }
        return Int((Double(job.originalBytes - n) / Double(job.originalBytes) * 100).rounded())
    }

    private func corner(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.caption2.weight(.bold)).foregroundStyle(.white)
            .frame(width: 18, height: 18).background(color, in: Circle())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private func caption(_ text: Text) -> some View {
        text.font(.caption2.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.45), in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
