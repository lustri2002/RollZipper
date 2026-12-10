import SwiftUI

struct PhotoCompressionSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingResults = false
    @State private var byDate = false
    @State private var search = ""

    private var readyToReview: [PhotoJob] { model.photoJobs.filter { $0.status == .verified } }

    private var available: [PhotoCandidate] {
        let finished = Set(readyToReview.map(\.id))
        let sorted = byDate ? model.photoLibrary.byDate : model.photoLibrary.bySize
        return sorted.filter { !finished.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader("Photo Compression", subtitle: "JPEG and PNG → HEIC") {
                Button { Task { await model.scanPhotos() } } label: {
                    Label("Scan Photos", systemImage: "arrow.clockwise")
                }
                .glassButton()
                .disabled(!model.canUsePhotos)
            }

            Picker("Photo compression view", selection: $showingResults) {
                Text("Choose Photos").tag(false)
                Text("Results").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()

            if let progress = model.photoProgress {
                HStack(spacing: 12) {
                    ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                        .tint(Palette.gold)
                    Text("Photos processed: \(progress.done) of \(progress.total)")
                        .monospacedDigit()
                        .font(.callout)
                    Button(model.photoStopRequested ? "Stopping…" : "Stop") { model.stopPhotoCompression() }
                        .glassButton()
                        .disabled(model.photoStopRequested)
                }
                .padding(12)
                .glassSurface()
            } else if model.isPhotoBusy {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Working with Photos")
            }

            if showingResults { results }
            else { candidates }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            if !model.photoScanComplete { await model.scanPhotos() }
        }
    }

    @ViewBuilder
    private var candidates: some View {
        let photos = available
        if !model.photoScanComplete {
            Text("Scan Photos to find JPEG and PNG originals.").foregroundStyle(.secondary)
            Spacer()
        } else if photos.isEmpty {
            ContentUnavailableView("No photos available to compress.", systemImage: "photo.on.rectangle")
        } else {
            let selected = photos.filter { model.selectedPhotoIDs.contains($0.id) }
            let visible = search.isEmpty ? photos : photos.filter { $0.filename.localizedStandardContains(search) }

            if !selected.isEmpty {
                PhotoSavingsSummary(selectionCount: selected.count, estimate: model.photoLibrary.estimate(for: selected))
            }

            HStack(spacing: 10) {
                TextField("Find by filename", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 250)

                Picker("Sort", selection: $byDate) {
                    Text("By Size").tag(false)
                    Text("By Date").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                Menu {
                    Button("Select Visible Photos") { model.selectedPhotoIDs.formUnion(visible.map(\.id)) }
                        .disabled(visible.isEmpty)
                    Button("Clear Selection") { model.selectedPhotoIDs.removeAll() }
                        .disabled(selected.isEmpty)
                } label: {
                    Label("\(selected.count) selected", systemImage: "checkmark.circle")
                }
                .fixedSize()
                .disabled(model.isPhotoBusy)

                Spacer(minLength: 4)

                Button { compress(selected) } label: {
                    Label("Compress Selected Photos", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .glassButton(prominent: true)
                .disabled(selected.isEmpty || !model.canUsePhotos)
            }

            if visible.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ScrollView {
                    VideoGrid(visible) { photo in
                        photoTile(photo)
                    }
                    .padding(2)
                }
                .disabled(model.isPhotoBusy)
            }
        }
    }

    private func photoTile(_ photo: PhotoCandidate) -> some View {
        let selected = model.selectedPhotoIDs.contains(photo.id)
        let estimate = model.photoLibrary.estimate(for: [photo])
        return Button {
            if selected { model.selectedPhotoIDs.remove(photo.id) }
            else { model.selectedPhotoIDs.insert(photo.id) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                VideoThumbnail(id: photo.id, placeholder: "photo")
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(selected ? Palette.crimson : .black.opacity(0.52), in: Circle())
                            .padding(6)
                    }
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.crimson, lineWidth: 2)
                        }
                    }
                    .accessibilityHidden(true)
                Text(verbatim: photo.filename)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 5) {
                    Text(verbatim: photo.format.rawValue)
                    if estimate.originalBytes > 0 {
                        Text(verbatim: (estimate.estimatedSourceCount > 0 ? "≈ " : "") + estimate.originalBytes.bytes)
                            .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                if estimate.savedBytes > 0 {
                    Text("saves ~\(estimate.savedBytes.bytes)")
                        .font(.caption2)
                        .foregroundStyle(Palette.crimson)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func compress(_ batch: [PhotoCandidate]) {
        model.selectedPhotoIDs.subtract(batch.map(\.id))
        showingResults = true
        Task { await model.compressPhotos(batch) }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.photoJobs.isEmpty {
                if model.photoProgress == nil {
                    ContentUnavailableView("No photo compression results yet.", systemImage: "photo.badge.checkmark")
                } else {
                    Spacer()
                }
            } else {
                let ready = readyToReview
                let eligible = model.photoReview.map { review in ready.filter { review.originalIDs.contains($0.id) } }
                let saved = (eligible ?? ready).compactMap(\.file).reduce(Int64(0)) { $0 + $1.originalBytes - $1.copyBytes }
                let pendingIDs = Set(model.photoJobs.filter { [.queued, .prepared, .imported].contains($0.status) }.map(\.id))
                let pending = available.filter { pendingIDs.contains($0.id) }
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
                        Button("Resume Pending Photos") { compress(pending) }.glassButton()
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

private struct PhotoSavingsSummary: View {
    let selectionCount: Int
    let estimate: PhotoSavingsEstimate

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if estimate.originalBytes > 0 {
                GlassGroup {
                    HStack(alignment: .top, spacing: 12) {
                        StatTile(title: "Estimated savings", value: "≈ " + estimate.savedBytes.bytes,
                                 detail: "\(selectionCount) selected", highlight: true)
                        VStack(spacing: 8) {
                            sizeLine("Before", bytes: estimate.originalBytes, color: .secondary, estimated: estimate.estimatedSourceCount > 0)
                            sizeLine("After (estimate)", bytes: estimate.outputBytes, color: Palette.crimson, estimated: true)
                        }
                        .padding(14)
                        .glassSurface()
                    }
                }
                Text("Estimated space after verification and manual removal of originals.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if estimate.estimatedSourceCount > 0 {
                    Text("Original file sizes estimated for \(estimate.estimatedSourceCount) photos.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if estimate.unmeasuredCount > 0 {
                    Text("\(estimate.unmeasuredCount) photos excluded from the estimate because their size is unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Savings estimate unavailable for this selection.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func sizeLine(_ title: LocalizedStringKey, bytes: Int64, color: Color, estimated: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(minWidth: 108, alignment: .leading)
            ProgressView(value: Double(bytes), total: Double(max(estimate.originalBytes, 1)))
                .tint(color)
                .accessibilityHidden(true)
            Text(verbatim: (estimated ? "≈ " : "") + bytes.bytes)
                .monospacedDigit()
                .frame(minWidth: 76, alignment: .trailing)
        }
        .font(.caption)
    }
}
