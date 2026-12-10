import SwiftUI

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding<SidebarSection?>(get: { model.section }, set: { if let s = $0 { model.section = s } })) {
            Section("Library") {
                row("Overview", "square.grid.2x2", .overview)
                row("To Compress", "arrow.down.right.and.arrow.up.left", .toCompress, count: model.summary?.eligibleCount)
                row("Photo Compression", "photo.on.rectangle.angled", .photos)
                row("Excluded", "nosign", .excluded, count: model.summary.map { $0.skipped.values.reduce(0, +) })
            }
            Section("Jobs") {
                row("Test", "testtube.2", .test, count: model.lastTestJobs.filter(\.state.isCompressed).count)
                if model.isWorking {
                    let p = model.progress
                    Label("In Progress", systemImage: model.isRunning ? "gearshape.2" : "pause.circle")
                        .badge(Text(verbatim: "\(p.done)/\(p.total)").monospacedDigit())
                        .tag(SidebarSection.running)
                }
                row("Completed", "checkmark.circle", .completed,
                    count: model.jobs.filter { $0.state == .verified || $0.state == .originalDeleted }.count)
                row("Originals to Review", "rectangle.stack.badge.person.crop", .review, count: model.reviewAlbumCount)
                if !model.originalsToRecover.isEmpty || model.section == .recovery {
                    row("Originals to Recover", "exclamationmark.triangle", .recovery, count: model.originalsToRecover.count)
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func row(_ title: LocalizedStringKey, _ icon: String, _ section: SidebarSection, count: Int? = nil) -> some View {
        if let count, count > 0 {
            Label(title, systemImage: icon).badge(count).tag(section)
        } else {
            Label(title, systemImage: icon).tag(section)
        }
    }
}
