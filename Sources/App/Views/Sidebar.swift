import SwiftUI

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: Binding<AppNavigation.Area?>(get: { model.navigation.area }, set: select)) {
            Label("Overview", systemImage: "square.grid.2x2")
                .tag(AppNavigation.Area.overview)
            Label("Videos", systemImage: "film")
                .badge(model.summary?.eligibleCount ?? 0)
                .tag(AppNavigation.Area.video)
            Label("Photos", systemImage: "photo.on.rectangle")
                .badge(model.selectedPhotoIDs.count)
                .tag(AppNavigation.Area.photos)
            activityRow
        }
        .listStyle(.sidebar)
    }

    private func select(_ area: AppNavigation.Area?) {
        guard let area else { return }
        model.navigation.area = area
    }

    @ViewBuilder
    private var activityRow: some View {
        let label = Label("Activity", systemImage: "clock")
        if let progress = model.photoProgress {
            label.badge(Text(verbatim: "\(progress.done)/\(progress.total)").monospacedDigit())
                .tag(AppNavigation.Area.activity)
        } else if model.isWorking {
            let progress = model.progress
            label.badge(Text(verbatim: "\(progress.done)/\(progress.total)").monospacedDigit())
                .tag(AppNavigation.Area.activity)
        } else {
            label.badge(model.originalsToRecover.count)
                .tag(AppNavigation.Area.activity)
        }
    }
}
