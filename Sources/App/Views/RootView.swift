import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // visibile in ogni schermata finché resta un originale da recuperare
            if !model.originalsToRecover.isEmpty {
                RecoverOriginalsBanner(jobs: model.originalsToRecover)
            }
            switch model.phase {
            case .needsPermission: PermissionCard()
            case .denied: DeniedCard()
            case .scanning(let p) where model.isFirstScan: FirstScanCard(progress: p)
            default: MainSplitView()
            }
        }
    }
}

/// Finestra principale: barra laterale e sezione scelta. La fase (`model.phase`) decide cosa è possibile,
/// la barra laterale solo cosa si guarda.
struct MainSplitView: View {
    @EnvironmentObject var model: AppModel
    @State private var showCompress = false

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            VStack(spacing: 0) {
                SectionDetail(section: model.section)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomBanners
            }
            .background(Palette.background.ignoresSafeArea())
        }
        .toolbar { toolbar }
        .sheet(isPresented: $showCompress) { CompressSheet() }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("Qualità", selection: $model.settings.preset) {
                Text("Bilanciata").tag(QualityPreset.balanced)
                Text("Massima").tag(QualityPreset.maximum)
                Text("Risparmio").tag(QualityPreset.maxSavings)
            }
            .pickerStyle(.segmented)
            .disabled(!model.canStart)
            .help("Qualità delle copie compresse. Bilanciata è quella consigliata.")
        }
        if let p = model.inlineScanProgress {
            ToolbarItem(placement: .status) {
                HStack(spacing: 6) {
                    ProgressView(value: p).tint(Palette.gold).frame(width: 110)
                    Text("Analisi \(Int(p * 100)) %").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { Task { await model.scan() } } label: { Label("Rianalizza", systemImage: "arrow.clockwise") }
                .disabled(!model.canRescan)
                .help("Analizza di nuovo la libreria")
            if model.isRunning {
                Button { Task { await model.pause() } } label: { Label("Pausa", systemImage: "pause.fill") }
            } else if model.isWorking {
                Button { Task { await model.resume() } } label: { Label("Riprendi", systemImage: "play.fill") }
                    .disabled(model.cleaning)
            }
            Button { Task { await model.startTest() } } label: { Label("Prova", systemImage: "testtube.2") }
                .labelStyle(.titleAndIcon)
                .disabled(!model.canStart)
                .help(AppModel.localTests
                      ? "Comprime pochi video rappresentativi nella cartella \"\(CompressionPipeline.currentLanguageTestFolder.lastPathComponent)\" in Filmati: niente entra in Foto né in iCloud."
                      : "Comprime pochi video rappresentativi nell'album \"\(AppModel.testAlbumDisplayTitle)\", senza eliminare nulla.")
            Button { showCompress = true } label: { Label("Comprimi…", systemImage: "arrow.down.right.and.arrow.up.left") }
                .labelStyle(.titleAndIcon)
                .glassButton(prominent: true)
                .disabled(!model.canStart || (model.summary?.eligibleCount ?? 0) == 0)
        }
    }

    @ViewBuilder
    private var bottomBanners: some View {
        VStack(spacing: 8) {
            if let u = model.update {
                BannerBar(systemImage: "arrow.down.circle", text: String(localized: "È disponibile la versione \(u.version)."),
                          actions: [("Apri su GitHub", { NSWorkspace.shared.open(u.url) }), ("Chiudi", { model.update = nil })])
            }
            if let m = model.message {
                BannerBar(systemImage: "info.circle", text: m, actions: [("Chiudi", { model.message = nil })])
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, model.update == nil && model.message == nil ? 0 : 12)
    }
}

/// Contenuto della sezione scelta nella barra laterale.
struct SectionDetail: View {
    let section: SidebarSection

    var body: some View {
        switch section {
        case .overview: OverviewSection()
        case .toCompress: ToCompressSection()
        case .excluded: ExcludedSection()
        case .test: TestSection()
        case .running: RunningSection()
        case .completed: CompletedSection()
        case .review: ReviewSection()
        }
    }
}

/// Intestazione comune delle sezioni.
struct SectionHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title; self.subtitle = subtitle; self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.largeTitle.bold())
                if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing()
        }
    }
}
