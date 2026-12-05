import XCTest

final class StorageNavigationTests: XCTestCase {
    @MainActor func testHomeOpensSpacePlanAndCleanOpensFolderReview() {
        let app = XCUIApplication()
        app.launchArguments = ["-settings.hasCompletedOnboarding", "YES"]
        app.launch()

        let plan = app.descendants(matching: .any)["open-space-plan"].firstMatch
        guard plan.waitForExistence(timeout: 15) else { return XCTFail("The Home screen did not show Free Up Space.") }
        if !plan.isHittable { app.swipeUp() }
        plan.tap()
        XCTAssertTrue(app.navigationBars["Free Up Space"].waitForExistence(timeout: 8))

        let clean = app.tabBars.buttons["Clean"]
        guard clean.waitForExistence(timeout: 8) else { return XCTFail("The Clean tab was unavailable.") }
        clean.tap()
        let files = app.descendants(matching: .any)["open-files-cleanup"].firstMatch
        guard files.waitForExistence(timeout: 8) else { return XCTFail("The Clean tab did not show Files review.") }
        files.tap()
        XCTAssertTrue(app.buttons["Choose Folder"].waitForExistence(timeout: 8))

        app.tabBars.buttons["Compress"].tap()
        let folderCompression = app.descendants(matching: .any)["open-folder-compression"].firstMatch
        guard folderCompression.waitForExistence(timeout: 8) else { return XCTFail("Compress did not offer the Files workflow.") }
        folderCompression.tap()
        XCTAssertTrue(app.navigationBars["Compress Files"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Choose Folder"].exists)
    }
}
