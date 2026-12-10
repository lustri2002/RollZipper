/// The areas of the main window and the detail pages that remain selected while switching areas.
struct AppNavigation: Equatable {
    enum Area: Hashable { case overview, video, photos, activity }
    enum VideoPage: Hashable { case toCompress, excluded }
    enum ActivityPage: Hashable { case running, videoResults, photoResults, test, review, recovery }

    var area: Area = .overview
    var videoPage: VideoPage = .toCompress
    var activityPage: ActivityPage = .videoResults

    var isShowingRecovery: Bool { area == .activity && activityPage == .recovery }

    mutating func showActivity(_ page: ActivityPage) {
        activityPage = page
        area = .activity
    }

    mutating func finishPhotoRun() {
        if activityPage == .running { activityPage = .photoResults }
    }
}
