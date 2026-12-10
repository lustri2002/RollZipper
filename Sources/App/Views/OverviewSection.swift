import SwiftUI

struct OverviewSection: View {
    @EnvironmentObject private var model: AppModel

    private var photos: PhotoOverviewSummary? { model.photoScanComplete ? model.photoOverview : nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Overview")
                savings
                GlassGroup {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 255), spacing: 12, alignment: .top)], spacing: 12) {
                        videosCard
                        photosCard
                    }
                }
                activity
                SafetyWarnings(expanded: false)
            }
            .padding(24)
        }
    }

    private var savings: some View {
        let video = model.summary
        let photoSavings = photos?.estimatedSavings
        let total = (video?.estimatedSavings ?? 0) + (photoSavings ?? 0)
        let bytes = (video?.eligibleBytes ?? 0) + (photos?.estimate.originalBytes ?? 0)

        return VStack(alignment: .leading, spacing: 6) {
            Label("Recoverable space (estimate)", systemImage: "internaldrive")
                .font(.subheadline.weight(.medium))
            if video != nil || photoSavings != nil {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(verbatim: total.bytes)
                        .font(.system(size: 36, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Palette.crimson)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    if bytes > 0 {
                        Text("\(bytes.bytes) → about \((bytes - total).bytes)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if photoSavings != nil, video != nil {
                    Text("Estimate for videos and scanned JPEG and PNG photos.")
                } else if photoSavings != nil {
                    Text("Estimate for scanned JPEG and PNG photos.")
                } else if model.photoScanComplete {
                    Text("Video estimate. Photo sizes are unavailable.")
                } else {
                    Text("Video estimate. Photo analysis is unavailable.")
                }
            } else {
                Text("Analyze media to estimate recoverable space.")
            }
        }
        .font(.callout)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface()
    }

    private var videosCard: some View {
        mediaCard("Videos", icon: "film") {
            if let summary = model.summary {
                Text("\(summary.videoCount) videos in the library · \(summary.videoBytes.bytes)")
                Text("\(summary.eligibleCount) videos to compress")
                Text("Estimated savings: \(summary.estimatedSavings.bytes)")
                    .foregroundStyle(Palette.crimson)
            } else {
                Text("No video analysis yet.")
            }
        } action: {
            Button {
                model.navigation.videoPage = .toCompress
                model.navigation.area = .video
            } label: {
                Label("View Videos", systemImage: "arrow.right")
            }
            .glassButton()
        }
    }

    private var photosCard: some View {
        mediaCard("Photos", icon: "photo.on.rectangle") {
            if let photos {
                Text("\(photos.count) JPEG and PNG photos to compress")
                if let estimate = photos.estimatedSavings {
                    Text("Estimated savings: \(estimate.bytes)")
                        .foregroundStyle(Palette.crimson)
                }
                if photos.estimate.unmeasuredCount > 0 {
                    Text("Size unavailable for \(photos.estimate.unmeasuredCount) photos.")
                        .font(.caption)
                } else if photos.estimate.estimatedSourceCount > 0 {
                    Text("Original file sizes estimated for \(photos.estimate.estimatedSourceCount) photos.")
                        .font(.caption)
                }
            } else if let error = model.photoScanError {
                Text("Photo analysis failed: \(error)")
            } else {
                Text("Scan JPEG and PNG originals to estimate photo savings.")
            }
        } action: {
            if model.photoScanProgress != nil, model.inlineScanStage == nil {
                LibraryScanStatus(stage: .photos, progressWidth: 140).font(.caption)
            } else if model.photoScanComplete {
                Button { model.navigation.area = .photos } label: {
                    Label("Choose Photos", systemImage: "arrow.right")
                }
                .glassButton()
            } else if model.isPhotoBusy, model.photoProgress == nil {
                ProgressView("Working with Photos").controlSize(.small)
            } else {
                Button { Task { await model.scanPhotos() } } label: {
                    Label(model.photoScanError == nil ? "Scan Photos" : "Retry Photo Analysis",
                          systemImage: "arrow.clockwise")
                }
                .glassButton(prominent: true)
                .disabled(!model.canUsePhotos)
            }
        }
    }

    private func mediaCard<Content: View, Action: View>(
        _ title: LocalizedStringKey, icon: String, @ViewBuilder content: () -> Content,
        @ViewBuilder action: () -> Action
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            VStack(alignment: .leading, spacing: 4, content: content)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            action()
                .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 133, alignment: .topLeading)
        .glassSurface()
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Activity", systemImage: "clock").font(.headline)
                Spacer()
                if model.reviewAlbumCount > 0 || model.photoJobs.contains(where: { $0.status == .verified }) {
                    Button("Review Originals") { model.navigation.showActivity(.review) }.glassButton()
                }
                Button("Open Activity") {
                    if model.isWorking || model.photoProgress != nil {
                        model.navigation.showActivity(.running)
                    } else {
                        model.navigation.area = .activity
                    }
                }
                .glassButton()
            }

            if let progress = model.photoProgress {
                Text("Photos processed: \(progress.done) of \(progress.total)").monospacedDigit()
                ProgressView(value: Double(progress.done), total: Double(max(1, progress.total))).tint(Palette.gold)
            } else if model.isWorking {
                let progress = model.progress
                Text(model.isRunning ? "Video job in progress" : "Paused")
                ProgressView(value: progress.fraction).tint(Palette.gold)
            } else if let resumable = model.resumable {
                HStack {
                    Label(resumable.isTest ? "A test was left unfinished." : "A compression job was left unfinished.",
                          systemImage: "pause.circle")
                    Spacer()
                    Button("Resume") { Task { await model.resume() } }
                        .glassButton(prominent: true)
                        .disabled(!model.canStart)
                }
                if !resumable.isTest, resumable.deleteMode == .automatic {
                    Text("When the job finishes, the verified originals will be deleted, with a single macOS confirmation.")
                    SpaceWarning()
                }
            } else {
                Text("No compression jobs in progress.").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(14)
        .glassSurface()
    }
}
