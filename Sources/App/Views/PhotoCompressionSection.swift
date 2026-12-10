import SwiftUI

struct PhotoCompressionSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var selected = Set<String>()
    @State private var showingResults = false
    @State private var search = ""

    private var readyToReview: [PhotoJob] { model.photoJobs.filter { $0.status == .verified } }

    private var available: [PhotoCandidate] {
        let finished = Set(readyToReview.map(\.id))
        return model.photoCandidates.filter { !finished.contains($0.id) }
    }

    private var visible: [PhotoCandidate] {
        available.filter { search.isEmpty || $0.filename.localizedStandardContains(search) }
    }

    private var selection: [PhotoCandidate] { available.filter { selected.contains($0.id) } }

    private var pending: [PhotoCandidate] {
        let ids = Set(model.photoJobs.filter { [.queued, .prepared, .imported].contains($0.status) }.map(\.id))
        return available.filter { ids.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader("Photo Compression", subtitle: "JPEG and PNG → HEIC") {
                Button { Task { await model.scanPhotos() } } label: {
                    Label("Scan Photos", systemImage: "arrow.clockwise")
                }
                .disabled(!model.canUsePhotos)
            }

            Picker("Photo compression view", selection: $showingResults) {
                Text("Choose Photos").tag(false)
                Text("Results").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 260)

            if let progress = model.photoProgress {
                HStack(spacing: 12) {
                    ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
                        .tint(Palette.gold)
                    Text("Photos processed: \(progress.done) of \(progress.total)")
                        .monospacedDigit()
                        .font(.callout)
                    Button(model.photoStopRequested ? "Stopping…" : "Stop") { model.stopPhotoCompression() }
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
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            if !model.photoScanComplete { await model.scanPhotos() }
        }
    }

    private var candidates: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.photoScanComplete {
                Text("Scan Photos to find JPEG and PNG originals.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else if available.isEmpty {
                ContentUnavailableView("No photos available to compress.", systemImage: "photo.on.rectangle")
            } else {
                HStack(spacing: 10) {
                    TextField("Find by filename", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 250)
                    Button("Select Visible Photos") { selected.formUnion(visible.map(\.id)) }
                        .disabled(visible.isEmpty || model.isPhotoBusy)
                    Spacer()
                    Text("\(selection.count) selected").monospacedDigit().foregroundStyle(.secondary)
                    Button { compress(selection) } label: {
                        Label("Compress Selected Photos", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .glassButton(prominent: true)
                    .disabled(selection.isEmpty || !model.canUsePhotos)
                }

                List(selection: $selected) {
                    ForEach(visible) { photo in
                        photoRow(photo)
                            .tag(photo.id)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .disabled(model.isPhotoBusy)
            }
        }
    }

    private func compress(_ batch: [PhotoCandidate]) {
        Task {
            await model.compressPhotos(batch)
            selected.removeAll()
            showingResults = true
        }
    }

    private func photoRow(_ photo: PhotoCandidate) -> some View {
        HStack(spacing: 10) {
            VideoThumbnail(id: photo.id, placeholder: "photo")
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: photo.filename).font(.body.weight(.medium)).lineLimit(1)
                Text(verbatim: "\(photo.width) × \(photo.height)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(verbatim: photo.format.rawValue).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.photoJobs.isEmpty {
                ContentUnavailableView("No photo compression results yet.", systemImage: "photo.badge.checkmark")
            } else {
                let eligible = model.photoReview.map { review in readyToReview.filter { review.originalIDs.contains($0.id) } }
                let saved = (eligible ?? readyToReview).compactMap(\.file).reduce(Int64(0)) { $0 + $1.originalBytes - $1.copyBytes }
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
                        Button("Resume Pending Photos") { compress(pending) }
                            .disabled(!model.canUsePhotos)
                    }
                    Button { Task { await model.reviewPhotoOriginals() } } label: {
                        Label("Review Originals in Photos", systemImage: "rectangle.stack.badge.person.crop")
                    }
                    .glassButton(prominent: true)
                    .disabled(readyToReview.isEmpty || !model.canUsePhotos)
                }
                Text("Check the original and the HEIC copy before removing anything in Photos. Titles, captions, keywords and People added only in Photos may need to be restored manually.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                List(model.photoJobs) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            if job.status == .verified, let copy = job.copyID {
                                VideoThumbnail(id: job.id, placeholder: "photo")
                                    .frame(width: 38, height: 38)
                                    .accessibilityLabel("Original photo")
                                VideoThumbnail(id: copy, placeholder: "photo")
                                    .frame(width: 38, height: 38)
                                    .accessibilityLabel("HEIC copy")
                            }
                            Text(verbatim: job.candidate.filename).font(.body.weight(.medium)).lineLimit(1)
                            Spacer()
                            if job.status == .verified, let review = model.photoReview, !review.originalIDs.contains(job.id) {
                                Text("No longer eligible for review").foregroundStyle(.secondary)
                            } else {
                                Text(verbatim: job.status.label).foregroundStyle(.secondary)
                            }
                            if let file = job.file {
                                Text("\(file.originalBytes.bytes) → \(file.copyBytes.bytes)")
                                    .monospacedDigit()
                            }
                        }
                        if let reason = job.message {
                            Text(verbatim: reason).foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
    }
}
