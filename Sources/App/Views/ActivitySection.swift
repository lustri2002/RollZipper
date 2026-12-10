import SwiftUI

struct ActivitySection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("Activity")
                ViewThatFits(in: .horizontal) {
                    pagePicker
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    pagePicker
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .fixedSize()
                    pagePicker
                        .pickerStyle(.menu)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)

            Group {
                switch model.navigation.activityPage {
                case .running: running
                case .videoResults: CompletedSection()
                case .photoResults: PhotoResultsSection()
                case .test: TestSection()
                case .review: ReviewSection()
                case .recovery: RecoverySection()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var pagePicker: some View {
        Picker("Activity view", selection: $model.navigation.activityPage) {
            Text("In Progress").tag(AppNavigation.ActivityPage.running)
            Text("Video Results").tag(AppNavigation.ActivityPage.videoResults)
            Text("Photo Results").tag(AppNavigation.ActivityPage.photoResults)
            Text("Test").tag(AppNavigation.ActivityPage.test)
            Text("Review").tag(AppNavigation.ActivityPage.review)
            if !model.originalsToRecover.isEmpty || model.navigation.isShowingRecovery {
                Text("Recovery").tag(AppNavigation.ActivityPage.recovery)
            }
        }
    }

    @ViewBuilder
    private var running: some View {
        if let progress = model.photoProgress {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("Compressing Photos", subtitle: "Photos processed: \(progress.done) of \(progress.total)", font: .title2) {
                    Button(model.photoStopRequested ? "Stopping…" : "Stop") { model.stopPhotoCompression() }
                        .glassButton()
                        .disabled(model.photoStopRequested)
                }
                ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                    .tint(Palette.gold)
            }
            .padding(.horizontal, 24)
        } else if model.isWorking {
            RunningSection()
        } else {
            ContentUnavailableView {
                Label("No compression jobs in progress.", systemImage: "clock")
            } actions: {
                if model.resumable != nil {
                    Button("Resume") { Task { await model.resume() } }
                        .glassButton(prominent: true)
                        .disabled(!model.canStart)
                }
            }
        }
    }
}

private struct PhotoResultsSection: View {
    @EnvironmentObject private var model: AppModel

    private var readyToReview: [PhotoJob] { model.photoJobs.filter { $0.status == .verified } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.photoJobsLoaded {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.photoJobs.isEmpty {
                ContentUnavailableView("No photo compression results yet.", systemImage: "photo.badge.checkmark")
            } else {
                let ready = readyToReview
                let eligible = model.photoReview.map { review in ready.filter { review.originalIDs.contains($0.id) } }
                let saved = (eligible ?? ready).compactMap(\.file).reduce(Int64(0)) { $0 + $1.originalBytes - $1.copyBytes }
                let pending = model.photoJobs.filter { [.queued, .prepared, .imported].contains($0.status) }.map(\.candidate)
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        if let eligible {
                            Text("Potential savings: \(saved.bytes)").monospacedDigit()
                            Text("\(eligible.count) originals eligible for review").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Potential savings at verification: \(saved.bytes)").monospacedDigit()
                        }
                    }
                    Spacer()
                    if !pending.isEmpty {
                        Button("Resume Pending Photos") { Task { await model.compressPhotos(pending) } }.glassButton()
                            .disabled(!model.canUsePhotos)
                    }
                    Button { Task { await model.reviewPhotoOriginals() } } label: {
                        Label("Review Originals in Photos", systemImage: "rectangle.stack.badge.person.crop")
                    }
                    .glassButton(prominent: true)
                    .disabled(ready.isEmpty || !model.canUsePhotos)
                }

                Text("Check the original and the HEIC copy before removing anything in Photos. Titles, captions, keywords and People added only in Photos may need to be restored manually.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                ScrollView {
                    VideoGrid(model.photoJobs) { job in
                        resultTile(job)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .task { await model.refreshPhotoJobs() }
    }

    private func resultTile(_ job: PhotoJob) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                VideoThumbnail(id: job.id, placeholder: "photo")
                    .accessibilityLabel("Original photo")
                if job.status == .verified, let copy = job.copyID {
                    VideoThumbnail(id: copy, placeholder: "photo")
                        .accessibilityLabel("HEIC copy")
                }
            }
            Text(verbatim: job.candidate.filename)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if let file = job.file {
                Text("\(file.originalBytes.bytes) → \(file.copyBytes.bytes)")
                    .font(.caption.monospacedDigit())
            }
            if job.status == .verified, let review = model.photoReview, !review.originalIDs.contains(job.id) {
                Text("No longer eligible for review").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(verbatim: job.status.label).font(.caption).foregroundStyle(.secondary)
            }
            if let reason = job.message {
                Text(verbatim: reason).foregroundStyle(.secondary).font(.caption)
            }
        }
        .padding(.bottom, 8)
    }
}
