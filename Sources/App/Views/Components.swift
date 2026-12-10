import SwiftUI

// Components shared by the sections: thumbnails, grids, tiles, warning bars, safety warnings.

/// Duration in Photos' format (m:ss, h:mm:ss past one hour).
func durationLabel(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Square thumbnail of a Photos asset, loaded only when the cell is visible.
struct VideoThumbnail: View {
    let id: String
    var duration: Double?
    var dimmed = false
    var placeholder = "video"
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    // scaledToFill overflows the square: clipping hides the excess but does not make it
                    // transparent to clicks, which would land on the buttons of nearby cells
                    Image(nsImage: image).resizable().scaledToFill().allowsHitTesting(false)
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        Image(systemName: placeholder).font(.title2).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration {
                    Text(verbatim: durationLabel(duration))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(dimmed ? 0.45 : 1)
            .task(id: id) {
                // a cancelled request (video changed in the cell) does not overwrite the new one
                let img = await ThumbnailLoader.shared.image(for: id)
                if !Task.isCancelled { image = img }
            }
    }
}

/// Adaptive grid as in Photos: cells (and thumbnails) exist only while visible.
struct VideoGrid<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    let cell: (Item) -> Cell

    init(_ items: [Item], @ViewBuilder cell: @escaping (Item) -> Cell) {
        self.items = items
        self.cell = cell
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 180), spacing: 8)], spacing: 8) {
            ForEach(items) { cell($0) }
        }
    }
}

/// Glass number tile.
struct StatTile: View {
    let title: LocalizedStringKey, value: String, detail: LocalizedStringKey
    var highlight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(highlight ? Palette.crimson : .primary)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface()
    }
}

struct ExclusionBreakdown<Reason: Hashable>: View {
    let title: LocalizedStringKey
    let reasons: [Reason]
    let counts: [Reason: Int]
    let label: (Reason) -> Text

    var body: some View {
        if !counts.isEmpty {
            DisclosureGroup(title) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(reasons, id: \.self) { reason in
                        if let count = counts[reason], count > 0 {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                label(reason)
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
}

/// Glass bar for the warnings at the bottom of the content (new version, messages).
struct BannerBar: View {
    let systemImage: String
    let text: String
    var actions: [(LocalizedStringKey, () -> Void)] = []
    var tint: Color?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint ?? .primary)
            // no vertical fixedSize: outside a scroll view, to measure the window's minimum size
            // SwiftUI tries zero width, the text would wrap at every character and the content
            // would become taller than the screen (cut at top and bottom). It wraps by itself.
            Text(verbatim: text).font(.callout)
            Spacer()
            ForEach(actions.indices, id: \.self) { i in
                Button(actions[i].0, action: actions[i].1).glassButton()
            }
        }
        .padding(10)
        .glassSurface(cornerRadius: 14, tint: tint)
    }
}

/// Warnings about the iCloud Shared Library and about text typed in Photos (text identical to the previous version).
struct SafetyWarnings: View {
    @State private var expanded: Bool

    init(expanded: Bool) { _expanded = State(initialValue: expanded) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack {
                    Label("Warnings", systemImage: "exclamationmark.bubble").font(.headline)
                    if !expanded {
                        Text("iCloud Shared Library · titles typed in Photos").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                Label {
                    Text("**iCloud Shared Photo Library:** macOS doesn't let apps know whether a video is part of the Shared Library. Deleting its original removes it for the other participants too. If you use it, choose \"Collect them in an album\" during the beta and check before deleting.")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "person.2.badge.gearshape").foregroundStyle(.orange) }
                Label {
                    Text("**Titles, captions and keywords typed only in Photos** are not carried over to the copy by this version of the app. If you use them, choose \"Collect them in an album\" and check the copies before deleting the originals.")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "text.bubble").foregroundStyle(.orange) }
            }
        }
        .padding(12)
        .glassSurface(tint: .orange)
    }
}

/// Warning about full iCloud storage (text identical to the previous version).
struct SpaceWarning: View {
    var body: some View {
        Label {
            Text("In automatic mode macOS asks for a single confirmation when the job ends. Originals stay recoverable for 30 days in \"Recently Deleted\", but **if iCloud storage is full, Photos may delete them right away**, even when you delete them from the album yourself: free up iCloud space before deleting.")
                .font(.footnote).fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: "icloud.slash").foregroundStyle(.orange) }
    }
}

/// Mark over the thumbnail of a batch video: done, in progress, skipped, failed, queued.
struct JobBadge: View {
    let job: Job
    let live: AppModel.LiveItem?

    var body: some View {
        ZStack {
            if let live {
                VStack(spacing: 4) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.35), lineWidth: 5)
                        Circle().trim(from: 0, to: max(0.02, live.progress))
                            .stroke(Palette.gold, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 38, height: 38)
                    caption(Text(verbatim: live.step))
                }
            } else if job.state.isCompressed {
                corner("checkmark", .green)
                if let saved = savedPercent { caption(Text(verbatim: "−\(saved) %")).frame(maxHeight: .infinity, alignment: .bottom) }
            } else if job.state == .skipped {
                corner("minus", .gray)
                // the reason is long and would cover the duration: it sits below the cell and in the details
                caption(Text("skipped")).frame(maxHeight: .infinity, alignment: .bottom)
            } else if job.state == .failed {
                corner("exclamationmark", .orange)
                caption(Text("error")).frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .padding(5)
    }

    private var savedPercent: Int? {
        guard let n = job.newBytes, job.originalBytes > 0 else { return nil }
        return Int((Double(job.originalBytes - n) / Double(job.originalBytes) * 100).rounded())
    }

    private func corner(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.caption2.weight(.bold)).foregroundStyle(.white)
            .frame(width: 18, height: 18).background(color, in: Circle())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    private func caption(_ text: Text) -> some View {
        text.font(.caption2.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.45), in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
