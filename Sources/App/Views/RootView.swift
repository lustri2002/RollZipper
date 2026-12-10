import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.phase {
        case .needsPermission: PermissionCard()
        case .denied: DeniedCard()
        case .scanning(let p) where model.isFirstScan: FirstScanCard(progress: p)
        default: MainSplitView()
        }
    }
}

/// Main window: sidebar and the chosen section. The phase (`model.phase`) decides what is possible,
/// the sidebar only what is being looked at.
struct MainSplitView: View {
    @EnvironmentObject var model: AppModel
    @State private var showCompress = false
    @State private var dismissedRecoveryIDs: Set<String> = []

    var body: some View {
        let recoveryIDs = Set(model.originalsToRecover.map(\.originalId))
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            VStack(spacing: 0) {
                SectionDetail(area: model.navigation.area)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomBanners(recoveryIDs: recoveryIDs)
            }
            .background(Palette.background.ignoresSafeArea())
        }
        .toolbar {
            if model.navigation.area == .video { videoToolbar }
            if model.navigation.area == .overview {
                ToolbarItem(placement: .primaryAction) { rescanButton("Rescan Videos") }
            }
            if let progress = model.inlineScanProgress {
                ToolbarItem(placement: .status) {
                    HStack(spacing: 6) {
                        ProgressView(value: progress).tint(Palette.gold).frame(width: 110)
                        Text("Scanning \(Int(progress * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
        .sheet(isPresented: $showCompress) { CompressSheet() }
        .onChange(of: recoveryIDs) { _, ids in
            // A resolved original should trigger the banner again if it later needs recovery.
            dismissedRecoveryIDs.formIntersection(ids)
        }
    }

    @ToolbarContentBuilder
    private var videoToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("Quality", selection: $model.settings.preset) {
                Text("Balanced").tag(QualityPreset.balanced)
                Text("Maximum").tag(QualityPreset.maximum)
                Text("Savings").tag(QualityPreset.maxSavings)
            }
            .pickerStyle(.segmented)
            .disabled(!model.canStart)
            .help("Quality of the compressed copies. Balanced is recommended.")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            rescanButton("Rescan")
            Button { showCompress = true } label: { Label("Compress…", systemImage: "arrow.down.right.and.arrow.up.left") }
                .labelStyle(.titleAndIcon)
                .glassButton(prominent: true)
                .disabled(!model.canStart || (model.summary?.eligibleCount ?? 0) == 0)
        }
    }

    private func rescanButton(_ title: LocalizedStringKey) -> some View {
        Button { Task { await model.scan() } } label: { Label(title, systemImage: "arrow.clockwise") }
            .disabled(!model.canRescan)
            .help("Scan the video library again")
    }

    @ViewBuilder
    private func bottomBanners(recoveryIDs: Set<String>) -> some View {
        let showRecovery = !model.navigation.isShowingRecovery && !recoveryIDs.isSubset(of: dismissedRecoveryIDs)
        VStack(spacing: 8) {
            if let u = model.update {
                BannerBar(systemImage: "arrow.down.circle", text: String(localized: "Version \(u.version) is available."),
                          actions: [("Open on GitHub", { NSWorkspace.shared.open(u.url) }), ("Close", { model.update = nil })])
            }
            if let m = model.message {
                BannerBar(systemImage: "info.circle", text: m, actions: [("Close", { model.message = nil })])
            }
            if showRecovery {
                BannerBar(systemImage: "exclamationmark.triangle.fill",
                          text: String(localized: "\(recoveryIDs.count) originals to recover. Don’t empty “Recently Deleted”."),
                          actions: [("Details", { model.navigation.showActivity(.recovery) }),
                                    ("Close", { dismissedRecoveryIDs = recoveryIDs })],
                          tint: .orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, showRecovery || model.update != nil || model.message != nil ? 12 : 0)
    }
}

/// Content of the area chosen in the sidebar.
struct SectionDetail: View {
    let area: AppNavigation.Area

    var body: some View {
        switch area {
        case .overview: OverviewSection()
        case .video: VideoSection()
        case .photos: PhotoCompressionSection()
        case .activity: ActivitySection()
        }
    }
}

/// Common section header.
struct SectionHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    var font: Font
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, font: Font = .largeTitle,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.font = font
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(font.bold())
                if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
            }
            Spacer()
            trailing()
        }
    }
}
