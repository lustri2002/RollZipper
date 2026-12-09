import SwiftUI

// Sezioni della libreria: Panoramica, Da comprimere, Esclusi.

struct OverviewSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SectionHeader("Panoramica")
                if let r = model.resumable {
                    HStack {
                        Image(systemName: "pause.circle").font(.title2).foregroundStyle(Palette.gold)
                        Text(r.isTest ? "Una prova è rimasta a metà." : "Un lavoro di compressione è rimasto a metà.")
                        Spacer()
                        Button("Riprendi") { Task { await model.resume() } }
                            .glassButton(prominent: true)
                            .disabled(model.phase != .ready || model.cleaning)
                    }
                    .padding(12)
                    .glassSurface(tint: Palette.gold)
                    // riprendere un lavoro automatico può portare dritto alla conferma di eliminazione
                    if !r.isTest, r.deleteMode == .automatic {
                        Text("Alla fine del lavoro gli originali verificati verranno eliminati, con un'unica conferma di macOS.")
                            .font(.callout)
                        SpaceWarning()
                    }
                }
                if let s = model.summary {
                    GlassGroup {
                        HStack(alignment: .top, spacing: 12) {
                            StatTile(title: "Video nella libreria", value: "\(s.videoCount)", detail: "\(s.videoBytes.bytes)")
                            StatTile(title: "Da comprimere", value: "\(s.eligibleCount)", detail: "\(s.eligibleBytes.bytes)")
                            StatTile(title: "Spazio recuperabile (stima)", value: s.estimatedSavings.bytes,
                                     detail: s.eligibleBytes > 0 ? "−\(Int(Double(s.estimatedSavings) / Double(s.eligibleBytes) * 100)) % sui video compressi" : "",
                                     highlight: true)
                        }
                    }
                }
                if !model.topVideos.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("I video più pesanti").font(.headline)
                        ForEach(model.topVideos) { c in
                            HStack(spacing: 10) {
                                VideoThumbnail(id: c.localIdentifier).frame(width: 44)
                                VStack(alignment: .leading) {
                                    Text(verbatim: c.filename).font(.system(.body, design: .monospaced))
                                    Text(verbatim: c.creationDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(verbatim: c.fileSize.bytes)
                                Text(verbatim: "→ ~\(c.estimatedOutputSize.bytes)").foregroundStyle(Palette.crimson)
                            }
                            .font(.callout)
                        }
                    }
                    .padding(14)
                    .glassSurface()
                }
                SafetyWarnings(expanded: false)
            }
            .padding(24)
        }
    }
}

struct ToCompressSection: View {
    @EnvironmentObject var model: AppModel
    @State private var byDate = false

    var body: some View {
        let items = byDate ? model.eligibleByDate : model.eligibleBySize
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Da comprimere",
                              subtitle: model.summary.map { s -> LocalizedStringKey in "\(s.eligibleCount) video · \(s.eligibleBytes.bytes) → circa \((s.eligibleBytes - s.estimatedSavings).bytes)" }) {
                    Picker("Ordina", selection: $byDate) {
                        Text("Per peso").tag(false)
                        Text("Per data").tag(true)
                    }
                    .pickerStyle(.segmented).fixedSize()
                }
                VideoGrid(items) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        VideoThumbnail(id: c.localIdentifier, duration: c.durationSeconds)
                        Text(verbatim: c.fileSize.bytes).font(.caption.weight(.semibold))
                        Text("risparmio ~\(c.estimatedSavings.bytes)").font(.caption2).foregroundStyle(Palette.crimson)
                    }
                }
            }
            .padding(24)
        }
    }
}

struct ExcludedSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            // VStack, non LazyVStack: una griglia pigra dentro una pila pigra non viene disegnata scorrendo in fondo
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Esclusi", subtitle: "Video che l'app non comprime, con il motivo.")
                ForEach(model.excludedByReason, id: \.reason) { group in
                    Text(verbatim: "\(group.reason.displayLabel) · \(group.videos.count)").font(.title3.bold()).padding(.top, 6)
                    VideoGrid(group.videos) { c in
                        VStack(alignment: .leading, spacing: 3) {
                            VideoThumbnail(id: c.localIdentifier, duration: c.durationSeconds)
                            // i video condivisi non hanno una dimensione nota (Foto dà 0)
                            if c.fileSize > 0 { Text(verbatim: c.fileSize.bytes).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .padding(24)
        }
    }
}
