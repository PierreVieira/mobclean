import XCTest

/// History: restore saved work, a restore that fails, recreate a device, What's New.
final class HistoryTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func openHistory(_ fixture: String) -> XCUIApplication {
        let app = AppHarness.launch(fixture: fixture)
        el(app, "overview.clean").waitToAppear(timeout: 30)
        el(app, "sidebar.history").click()
        el(app, "main.history").waitToAppear()
        return app
    }

    @MainActor
    func testRestoreFromHistory() {
        let app = openHistory("standard")
        defer { app.terminate() }
        el(app, "history.restore.bp-hero").waitToAppear().click()
        el(app, "restore.confirm").waitToAppear()
        el(app, "restore.go").click()
        el(app, "restore.done").waitToAppear()
        XCTAssertTrue(app.shows("bp-hero is back"))
        el(app, "history.done").click()
        XCTAssertTrue(app.shows("RESTORED"))
    }

    @MainActor
    func testRestoreFailsThenNewBranch() {
        let app = openHistory("restore-errors")
        defer { app.terminate() }
        el(app, "history.restore.bp-hero").waitToAppear().click()
        el(app, "restore.go").waitToAppear().click()
        el(app, "restore.failed").waitToAppear()
        XCTAssertTrue(app.shows("Couldn’t restore bp-hero"))
        el(app, "restore.newBranch").click()
        el(app, "restore.done").waitToAppear()
        XCTAssertTrue(app.shows("feature/bp-hero-restored"))
    }

    @MainActor
    func testRecreateADevice() {
        let app = openHistory("standard")
        defer { app.terminate() }
        el(app, "history.recreate.BiblePlanner_bp_hero").waitToAppear().click()
        el(app, "recreate.confirm").waitToAppear()
        el(app, "recreate.go").click()
        el(app, "recreate.done").waitToAppear()
        el(app, "history.done").click()
        XCTAssertTrue(app.shows("RECREATED"))
    }

    @MainActor
    func testRecreateFails() {
        let app = openHistory("restore-errors")
        defer { app.terminate() }
        el(app, "history.recreate.BiblePlanner_bp_hero").waitToAppear().click()
        el(app, "recreate.go").waitToAppear().click()
        el(app, "recreate.failed").waitToAppear()
        XCTAssertTrue(app.shows("its system image is not installed"))
    }

    @MainActor
    func testWhatsNew() {
        let notes = AppHarness.fixturesRoot.appendingPathComponent("whats-new/notes.md").path
        let app = AppHarness.launch(fixture: "standard", extraEnvironment: ["MOBCLEAN_WHATS_NEW": notes])
        defer { app.terminate() }
        el(app, "whatsNew").waitToAppear(timeout: 20)
        XCTAssertTrue(app.shows("A live disk ring in the menu bar"))
        el(app, "whatsNew.later").click()
        XCTAssertTrue(el(app, "whatsNew").waitForNonExistence(timeout: 5))
    }
}
