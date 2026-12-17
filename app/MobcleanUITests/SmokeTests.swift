import XCTest

/// The harness itself: the app starts on fixtures, scans them and lists their items.
final class SmokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testScansFixturesAndListsACategory() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        app.descendants(matching: .any)["sidebar.worktrees"].waitToAppear().click()
        app.descendants(matching: .any)["row.wt-watch-page-drag-minimize"].waitToAppear()
        XCTAssertTrue(app.staticTexts["PR #1006 merged"].exists)
    }

    @MainActor
    func testScanFailureIsShown() {
        let app = AppHarness.launch(fixture: "scan-error")
        defer { app.terminate() }
        app.descendants(matching: .any)["main.scanFailed"].waitToAppear()
    }
}
