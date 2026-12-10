import SwiftUI

struct VideoSection: View {
    @EnvironmentObject var model: AppModel
    @State private var byDate = false

    var body: some View {
        VStack(spacing: 16) {
            SectionHeader("Videos") {
                Picker("Video view", selection: $model.navigation.videoPage) {
                    Text("To Compress").tag(AppNavigation.VideoPage.toCompress)
                    Text("Excluded").tag(AppNavigation.VideoPage.excluded)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)

            if let summary = model.summary {
                VideoAnalysisCounts(summary: summary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface()
                    .padding(.horizontal, 24)
            }

            switch model.navigation.videoPage {
            case .toCompress: compressibleVideos
            case .excluded: ExcludedSection()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var compressibleVideos: some View {
        let items = byDate ? model.eligibleByDate : model.eligibleBySize
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    if let s = model.summary {
                        Text("\(s.eligibleBytes.bytes) → about \((s.eligibleBytes - s.estimatedSavings).bytes)")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Sort", selection: $byDate) {
                        Text("By Size").tag(false)
                        Text("By Date").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                if items.isEmpty {
                    ContentUnavailableView("No videos available to compress.", systemImage: "film")
                } else {
                    VideoGrid(items) { c in
                        VStack(alignment: .leading, spacing: 3) {
                            VideoThumbnail(id: c.localIdentifier, duration: c.durationSeconds)
                            Text(verbatim: c.fileSize.bytes).font(.caption.weight(.semibold))
                            Text("saves ~\(c.estimatedSavings.bytes)").font(.caption2).foregroundStyle(Palette.crimson)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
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
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }
}
