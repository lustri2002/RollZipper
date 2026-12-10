import SwiftUI

// Library sections: Overview, To Compress, Excluded.

struct OverviewSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SectionHeader("Overview") {
                    HStack {
                        Button { model.navigation.area = .video } label: { Label("Videos", systemImage: "film") }
                            .glassButton()
                        Button { model.navigation.area = .photos } label: { Label("Photos", systemImage: "photo.on.rectangle") }
                            .glassButton()
                    }
                }
                if let r = model.resumable {
                    HStack {
                        Image(systemName: "pause.circle").font(.title2).foregroundStyle(Palette.gold)
                        Text(r.isTest ? "A test was left unfinished." : "A compression job was left unfinished.")
                        Spacer()
                        Button("Resume") { Task { await model.resume() } }
                            .glassButton(prominent: true)
                            .disabled(model.phase != .ready || model.cleaning)
                    }
                    .padding(12)
                    .glassSurface(tint: Palette.gold)
                    // resuming an automatic job may lead straight to the deletion confirmation
                    if !r.isTest, r.deleteMode == .automatic {
                        Text("When the job finishes, the verified originals will be deleted, with a single macOS confirmation.")
                            .font(.callout)
                        SpaceWarning()
                    }
                }
                if let s = model.summary {
                    GlassGroup {
                        HStack(alignment: .top, spacing: 12) {
                            StatTile(title: "Videos in the library", value: "\(s.videoCount)", detail: "\(s.videoBytes.bytes)")
                            StatTile(title: "To Compress", value: "\(s.eligibleCount)", detail: "\(s.eligibleBytes.bytes)")
                            StatTile(title: "Recoverable space (estimate)", value: s.estimatedSavings.bytes,
                                     detail: s.eligibleBytes > 0 ? "−\(Int(Double(s.estimatedSavings) / Double(s.eligibleBytes) * 100))% on the compressed videos" : "",
                                     highlight: true)
                        }
                    }
                }
                if !model.topVideos.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Largest videos").font(.headline)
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
                        Text("Videos: \(s.eligibleCount) · \(s.eligibleBytes.bytes) → about \((s.eligibleBytes - s.estimatedSavings).bytes)")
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
