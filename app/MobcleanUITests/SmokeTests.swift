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
        XCTAssertTrue(app.shows("PR #1006 merged"))
    }

    @MainActor
    func testScanFailureIsShown() {
        let app = AppHarness.launch(fixture: "scan-error")
        defer { app.terminate() }
        app.descendants(matching: .any)["main.scanFailed"].waitToAppear()
    }

    /// Sparkle's item is in the app menu; with no updater (fixtures) it's off.
    @MainActor
    func testCheckForUpdatesIsInTheAppMenu() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        app.descendants(matching: .any)["sidebar.worktrees"].waitToAppear()
        let item = app.menuBars.menuBarItems["mobclean"].menuItems["Check for Updates…"]
        XCTAssertTrue(item.exists)
        XCTAssertFalse(item.isEnabled)
    }
}
