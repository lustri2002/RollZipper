import SwiftUI

struct MediaLibrarySection<Actions: View, Content: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader(title, subtitle: subtitle) {
                HStack(spacing: 8, content: actions)
                    .fixedSize()
            }
            content()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct MediaAnalysisCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface()
    }
}

struct MediaSortPicker: View {
    @Binding var byDate: Bool

    var body: some View {
        Picker("Sort", selection: $byDate) {
            Text("By Size").tag(false)
            Text("By Date").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }
}

struct VideoSection: View {
    @EnvironmentObject var model: AppModel
    @State private var byDate = false
    @State private var showCompress = false

    var body: some View {
        let items = byDate ? model.eligibleByDate : model.eligibleBySize
        let subtitle = model.summary.map { summary -> LocalizedStringKey in
            "\(summary.eligibleBytes.bytes) → about \((summary.eligibleBytes - summary.estimatedSavings).bytes)"
        }
        MediaLibrarySection(title: "Videos", subtitle: subtitle) {
            Button { Task { await model.scan() } } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .glassButton()
            .disabled(!model.canRescan)
            .help("Analyze photos and videos again")

            Button { showCompress = true } label: {
                Label("Compress…", systemImage: "arrow.down.right.and.arrow.up.left")
            }
            .glassButton(prominent: true)
            .disabled(!model.canStart || items.isEmpty)
        } content: {
            if let summary = model.summary {
                MediaAnalysisCard { VideoAnalysisCounts(summary: summary) }
            }

            HStack(spacing: 10) {
                videoPagePicker
                qualityPicker
                Spacer(minLength: 0)
                if model.navigation.videoPage == .toCompress {
                    MediaSortPicker(byDate: $byDate)
                        .disabled(items.isEmpty)
                }
            }

            switch model.navigation.videoPage {
            case .toCompress: compressibleVideos(items)
            case .excluded: ExcludedSection()
            }
        }
        .sheet(isPresented: $showCompress) { CompressSheet() }
    }

    private var videoPagePicker: some View {
        Picker("Video view", selection: $model.navigation.videoPage) {
            Text("To Compress").tag(AppNavigation.VideoPage.toCompress)
            Text("Excluded").tag(AppNavigation.VideoPage.excluded)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(maxWidth: 234)
    }

    private var qualityPicker: some View {
        Picker("Quality", selection: $model.settings.preset) {
            Text("Balanced").tag(QualityPreset.balanced)
            Text("Maximum").tag(QualityPreset.maximum)
            Text("Savings").tag(QualityPreset.maxSavings)
        }
        .pickerStyle(.menu)
        .fixedSize()
        .disabled(!model.canStart)
        .help("Quality of the compressed copies. Balanced is recommended.")
    }

    @ViewBuilder
    private func compressibleVideos(_ items: [VideoCandidate]) -> some View {
        if items.isEmpty {
            ContentUnavailableView("No videos available to compress.", systemImage: "film")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VideoGrid(items) { c in
                    VStack(alignment: .leading, spacing: 3) {
                        VideoThumbnail(id: c.localIdentifier, duration: c.durationSeconds)
                        Text(verbatim: c.fileSize.bytes).font(.caption.weight(.semibold))
                        Text("saves ~\(c.estimatedSavings.bytes)").font(.caption2).foregroundStyle(Palette.crimson)
                    }
                }
                .padding(2)
            }
        }
    }
}

struct VideoAnalysisCounts: View {
    let summary: LibrarySummary

    var body: some View {
        let excluded = summary.skipped.values.reduce(0, +)
        let reasons = SkipReason.allCases.sorted { summary.skipped[$0, default: 0] > summary.skipped[$1, default: 0] }

        VStack(alignment: .leading, spacing: 4) {
            Text("\(summary.videoCount) videos in the library · \(summary.videoBytes.bytes)")
            Text("\(summary.eligibleCount) videos to compress")
            ExclusionBreakdown(title: "\(excluded) excluded videos · Reasons", reasons: reasons, counts: summary.skipped) { reason in
                Text(verbatim: reason.displayLabel)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }
}

struct ExcludedSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            // VStack, not LazyVStack: a lazy grid inside a lazy stack is not drawn when scrolling to the bottom
            VStack(alignment: .leading, spacing: 16) {
                Text("Videos the app doesn't compress, and why.").foregroundStyle(.secondary)
                ForEach(model.excludedByReason, id: \.reason) { group in
                    Text(verbatim: "\(group.reason.displayLabel) · \(group.videos.count)").font(.title3.bold()).padding(.top, 6)
                    VideoGrid(group.videos) { c in
                        VStack(alignment: .leading, spacing: 3) {
                            VideoThumbnail(id: c.localIdentifier, duration: c.durationSeconds)
                            // shared videos have no known size (Photos gives 0)
                            if c.fileSize > 0 { Text(verbatim: c.fileSize.bytes).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
    }
}
