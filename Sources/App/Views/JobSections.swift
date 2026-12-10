import SwiftUI

// Job sections: In Progress, Test, Completed, Originals to Review.

private func percentSaved(_ j: Job) -> String? {
    guard let n = j.newBytes, j.originalBytes > 0, j.state.isCompressed else { return nil }
    return "−\(Int((Double(j.originalBytes - n) / Double(j.originalBytes) * 100).rounded())) %"
}

/// Cell of a batch video: thumbnail, state mark and, below, the size.
private struct JobCell<Footer: View>: View {
    @EnvironmentObject var model: AppModel
    let job: Job
    @ViewBuilder var footer: () -> Footer
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            VideoThumbnail(id: job.displayAssetId,
                           duration: (model.candidatesById[job.originalId] ?? model.candidatesById[job.displayAssetId])?.durationSeconds,
                           dimmed: job.state == .pending)
                .overlay { JobBadge(job: job, live: model.live[job.originalId]) }
                .onTapGesture { showDetails = true }
                .popover(isPresented: $showDetails, arrowEdge: .bottom) { JobDetails(job: job).padding(14).frame(width: 300) }
            footer()
        }
    }
}

private struct JobDetails: View {
    let job: Job
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: job.filename).font(.headline.monospaced())
            if let n = job.newBytes, job.state.isCompressed {
                Text(verbatim: "\(job.originalBytes.bytes) → \(n.bytes)  \(percentSaved(job) ?? "")")
            } else {
                Text(verbatim: job.originalBytes.bytes)
            }
            if let q = job.quality { Text("Quality \(q, specifier: "%.2f")").foregroundStyle(.secondary) }
            if let p = job.meanPSNR { Text("Mean PSNR \(p, specifier: "%.1f") dB").foregroundStyle(.secondary) }
            if let note = job.note { Text(verbatim: NoteText.display(note)).foregroundStyle(job.state == .failed ? .orange : .secondary) }
        }
        .font(.callout)
        .textSelection(.enabled)
    }
}

private func sizeLine(_ j: Job) -> some View {
    Group {
        if let n = j.newBytes, j.state.isCompressed {
            Text(verbatim: "\(j.originalBytes.bytes) → \(n.bytes)")
        } else {
            Text(verbatim: j.originalBytes.bytes).foregroundStyle(.secondary)
        }
    }
    .font(.caption)
}

/// Reason a video was not compressed, below the cell.
private func leftOutNote(_ j: Job) -> some View {
    (j.note.map { Text(verbatim: NoteText.display($0)) } ?? (j.state == .failed ? Text("error") : Text("skipped")))
        .font(.caption).foregroundStyle(j.state == .failed ? .orange : .secondary).lineLimit(2)
}

// MARK: - In corso

struct RunningSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let p = model.progress
        let items = model.sortedBatchJobs
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader(model.isRunning ? "In Progress" : "Paused",
                              subtitle: "\(p.done) of \(p.total) · saved so far \(p.savedBytes.bytes)", font: .title2) {
                    if model.isRunning {
                        Button { Task { await model.pause() } } label: { Label("Pause", systemImage: "pause.fill") }.glassButton()
                    } else if model.isWorking {
                        Button { Task { await model.resume() } } label: { Label("Resume", systemImage: "play.fill") }
                            .glassButton(prominent: true).disabled(model.cleaning)
                    }
                }
                ProgressView(value: p.fraction).tint(Palette.gold)
                if p.skipped + p.failed > 0 {
                    Text("Skipped \(p.skipped) · errors \(p.failed)").font(.callout).foregroundStyle(.secondary)
                }
                VideoGrid(items) { j in
                    JobCell(job: j) { sizeLine(j) }
                }
                Text(model.isRunning
                     ? "Your Mac won't sleep during the job. You can quit the app: it will pick up where it left off."
                     : "\(items.filter { $0.state == .pending }.count) videos still to process. No original has been deleted.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }
}

// MARK: - Test

struct TestSection: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let items = model.lastTestJobs
        let p = BatchProgress(jobs: items)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Test", subtitle: items.isEmpty ? nil : LocalizedStringKey("Videos compressed: \(p.compressed) · saved \(p.savedBytes.bytes)"),
                              font: .title2) {
                    HStack {
                        if !items.isEmpty {
                            Button { NSWorkspace.shared.open(model.lastTestFolder) } label: {
                                Label("Show in Finder", systemImage: "folder")
                            }
                            .glassButton()
                        }
                        Button { Task { await model.startTest() } } label: {
                            Label("Start Test", systemImage: "testtube.2")
                        }
                        .glassButton(prominent: true)
                        .disabled(!model.canStart)
                    }
                }
                if items.isEmpty {
                    Text(AppModel.localTests
                         ? "The test compresses a few representative videos and saves them in the \"\(CompressionPipeline.currentLanguageTestFolder.lastPathComponent)\" folder in Movies, next to the originals: nothing goes into Photos or iCloud. The folder is emptied at every new test."
                         : "The test compresses a few representative videos and puts them in the album \"\(AppModel.testAlbumDisplayTitle)\", without deleting anything.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Copies and originals are in the \"\(model.lastTestFolder.lastPathComponent)\" folder in Movies. The folder is emptied at the next test. Nothing has changed in Photos.")
                        .font(.callout).foregroundStyle(.secondary)
                    VideoGrid(items) { j in
                        JobCell(job: j) {
                            if j.state == .checkedLocally {
                                HStack {
                                    sizeLine(j)
                                    Spacer(minLength: 2)
                                    Button("Compare") { openWindow(id: "compare", value: j.originalId) }
                                        .controlSize(.small).glassButton()
                                }
                            } else {
                                leftOutNote(j)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }
}

// MARK: - Completed

struct CompletedSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let groups = model.completedGroups
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if groups.isEmpty {
                    ContentUnavailableView("No videos compressed in Photos yet.", systemImage: "film")
                }
                if let n = model.lastDeletedCount, n > 0 {
                    // never an invitation to empty "Recently Deleted": it may hold the only copy of a video
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Originals moved to \"Recently Deleted\": \(n). Photos deletes them permanently after 30 days, and until then they can usually be recovered (not if iCloud storage is full). Before emptying \"Recently Deleted\" yourself, check in Photos that the compressed copies are there.")
                        Button("Open Photos") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }.glassButton()
                    }
                    .padding(12).glassSurface()
                }
                ForEach(groups, id: \.batch) { g in
                    let isCurrent = g.batch == model.currentBatch
                    let date = g.date.formatted(date: .abbreviated, time: .shortened)
                    Text("Job on \(date) · videos compressed: \(g.jobs.count)").font(.title3.bold()).padding(.top, 6)
                    if isCurrent, !model.batchJobs.contains(where: \.isTest), !model.currentBatchIsComplete {
                        Text("Job paused: the originals can be deleted once every video in the job has been processed.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if isCurrent, !model.batchJobs.contains(where: \.isTest), model.currentBatchIsComplete {
                        HStack(spacing: 12) {
                            if model.freedBytes > 0 {
                                StatTile(title: "Space freed", value: model.freedBytes.bytes, detail: "", highlight: true)
                            } else {
                                StatTile(title: "Potential savings", value: model.potentialBytes.bytes,
                                         detail: "freed by deleting the originals", highlight: true)
                            }
                            if !model.verifiedJobs.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Button("Delete \(model.verifiedJobs.count) Verified Originals…") { Task { await model.deleteOriginals() } }
                                        .glassButton(prominent: true)
                                        .disabled(!model.canStart)
                                    SpaceWarning()
                                }
                                .frame(maxWidth: 380, alignment: .leading)
                            }
                        }
                    }
                    VideoGrid(g.jobs) { j in
                        JobCell(job: j) {
                            HStack {
                                sizeLine(j)
                                if j.state == .originalDeleted {
                                    Image(systemName: "trash").font(.caption2).foregroundStyle(.secondary).help("Original deleted")
                                }
                            }
                        }
                    }
                    let left = model.leftOutByBatch[g.batch] ?? []
                    if !left.isEmpty {
                        Text("Not compressed · \(left.count)").font(.headline).padding(.top, 4)
                        VideoGrid(left) { j in
                            JobCell(job: j) { leftOutNote(j) }
                        }
                    }
                }
                HStack {
                    Button("Copy Diagnostic Report") { Task { await model.copyDiagnostics() } }.glassButton()
                    Button("Report a Problem…") { NSWorkspace.shared.open(AppInfo.newIssueURL) }.glassButton()
                    Spacer()
                    Text("Version \(AppInfo.version) · beta").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }
}

// MARK: - Originals to Review

struct ReviewSection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Originals to Review", font: .title2)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Videos").font(.headline)
                    Text("Originals in the album \"\(OriginalsCleaner.reviewAlbumDisplayTitle)\": \(model.reviewAlbumCount)").font(.title3.bold())
                    if model.reviewAlbumCheckFailed {
                        Label("The last check of the album failed: don't delete its videos until another scan (\"Rescan\") succeeds.",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Button { Task { await model.scan() } } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                            .glassButton()
                            .disabled(!model.canRescan)
                    }
                    Text("With \"Collect them in an album, I'll delete them myself\", the originals of the compressed and verified videos go into this album. Check the compressed copies in Photos, then delete the originals from the album whenever you like.")
                    SpaceWarning()
                    Button("Open Photos") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }
                        .glassButton(prominent: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Photos").font(.headline)
                    if model.photoJobsLoaded {
                        let count = model.photoJobs.filter { $0.status == .verified }.count
                        Text("\(count) photos verified at import").monospacedDigit()
                        Button { Task { await model.reviewPhotoOriginals() } } label: {
                            Label("Review Originals in Photos", systemImage: "rectangle.stack.badge.person.crop")
                        }
                        .glassButton(prominent: true)
                        .disabled(count == 0 || !model.canUsePhotos)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface()
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .task { await model.refreshPhotoJobs() }
    }
}

// MARK: - Originals to Recover

struct RecoverySection: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let jobs = model.originalsToRecover
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SectionHeader("Originals to Recover", font: .title2)
                if jobs.isEmpty {
                    Text("No originals to recover.").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Text("Don’t empty “Recently Deleted”.").font(.headline)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text("These videos and their compressed copies are missing from your library. In Photos, open “Recently Deleted”, find the originals listed below and click “Recover”.")
                        Text("Photos usually keeps deleted videos for 30 days. If your iCloud storage is full, Photos may remove them immediately.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Open Photos") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Photos.app")) }
                            .glassButton()
                    }
                    .padding(16)
                    .frame(maxWidth: 620, alignment: .leading)
                    .glassSurface(tint: .orange)
                    Text(verbatim: jobs.map(\.filename).joined(separator: "\n"))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
