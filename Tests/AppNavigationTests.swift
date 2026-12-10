import XCTest

final class AppNavigationTests: XCTestCase {
    func testMediaAndActivityPagesKeepTheirSelectionAcrossSidebarChanges() {
        var navigation = AppNavigation()
        XCTAssertEqual(navigation.area, .overview)

        navigation.area = .video
        navigation.videoPage = .excluded
        navigation.showActivity(.photoResults)
        XCTAssertEqual(navigation.area, .activity)
        XCTAssertEqual(navigation.activityPage, .photoResults)

        navigation.area = .video
        XCTAssertEqual(navigation.videoPage, .excluded)
        XCTAssertEqual(navigation.activityPage, .photoResults)
    }

    func testFinishingPhotoRunUpdatesTheRunningPageWithoutLeavingTheCurrentArea() {
        var navigation = AppNavigation()
        navigation.showActivity(.running)
        navigation.area = .photos

        navigation.finishPhotoRun()

        XCTAssertEqual(navigation.area, .photos)
        XCTAssertEqual(navigation.activityPage, .photoResults)
    }

    func testFinishingPhotoRunKeepsTheRecoveryPageOpen() {
        var navigation = AppNavigation()
        navigation.showActivity(.recovery)
        navigation.finishPhotoRun()

        XCTAssertTrue(navigation.isShowingRecovery)
        navigation.area = .overview
        XCTAssertFalse(navigation.isShowingRecovery)
        XCTAssertEqual(navigation.activityPage, .recovery)
    }
}
