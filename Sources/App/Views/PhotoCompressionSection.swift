import SwiftUI

struct PhotoCompressionSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var byDate = false
    @State private var search = ""

    private var available: [PhotoCandidate] {
        let finished = model.photoOverview.verifiedIDs
        let sorted = byDate ? model.photoLibrary.byDate : model.photoLibrary.bySize
        return sorted.filter { !finished.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeader("Photos", subtitle: "JPEG and PNG → HEIC") {
                Button { Task { await model.scanPhotos() } } label: {
                    Label(model.photoScanError == nil ? "Scan Photos" : "Retry Photo Analysis",
                          systemImage: "arrow.clockwise")
                }
                .glassButton()
                .disabled(!model.canUsePhotos)
            }

            if model.photoScanProgress != nil, model.inlineScanStage == nil {
                LibraryScanStatus(stage: .photos, progressWidth: 200)
                    .frame(maxWidth: .infinity)
            } else if model.isPhotoBusy, model.photoProgress == nil, model.photoScanProgress == nil {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Working with Photos")
            }

            if model.photoScanComplete {
                PhotoAnalysisCounts(summary: model.photoOverview)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface()
            }

            candidates
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var candidates: some View {
        let photos = available
        if !model.photoScanComplete {
            if let error = model.photoScanError {
                Text("Photo analysis failed: \(error)").foregroundStyle(.secondary)
            } else {
                Text("Scan Photos to find JPEG and PNG originals.").foregroundStyle(.secondary)
            }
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

                Button { Task { await model.compressPhotos(selected) } } label: {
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

}

struct PhotoAnalysisCounts: View {
    let summary: PhotoOverviewSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(summary.analyzedCount) photos analyzed")
                .help("Includes the images accessible to RollZipper in Photos, including hidden items.")
            Text("\(summary.count) JPEG and PNG photos to compress")
            if summary.excludedCount > 0 {
                DisclosureGroup("\(summary.excludedCount) excluded · Reasons") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(PhotoExclusionReason.allCases, id: \.self) { reason in
                            if let count = summary.exclusions[reason], count > 0 {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(title(for: reason))
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    Text(count, format: .number)
                                        .fontWeight(.medium)
                                        .fixedSize()
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    .font(.caption)
                    .frame(maxWidth: 390, alignment: .leading)
                    .padding(.top, 5)
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .monospacedDigit()
    }

    private func title(for reason: PhotoExclusionReason) -> LocalizedStringKey {
        switch reason {
        case .heif: "HEIC or HEIF"
        case .raw: "RAW"
        case .otherFormat: "Other formats"
        case .livePhoto: "Live Photos"
        case .burst: "Burst photos"
        case .unsupportedResources: "Multiple resources or missing original"
        case .externalSource: "Shared albums or Mac-synced photos"
        case .verifiedCopy: "Originals with a verified copy"
        }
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
