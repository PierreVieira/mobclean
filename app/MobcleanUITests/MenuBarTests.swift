import XCTest

/// The menu bar panel, in each of its states, on fixtures.
final class MenuBarTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func toggleMenu(_ app: XCUIApplication) {
        let item = app.statusItems.firstMatch
        item.waitToAppear()
        item.click()
    }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    func testScanCompleteThenResults() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        toggleMenu(app)
        el(app, "menubar.scanComplete").waitToAppear()
        XCTAssertTrue(el(app, "menubar.cleanConfirm").exists)
        XCTAssertTrue(app.staticTexts["Safe to clean"].exists)
        toggleMenu(app) // close: the next time it shows the results
        toggleMenu(app)
        el(app, "menubar.clean").waitToAppear()
        XCTAssertTrue(app.staticTexts["Ready to clean"].exists)
        XCTAssertTrue(app.staticTexts["Where the space is"].exists)
        XCTAssertTrue(el(app, "menubar.review").exists)
    }

    @MainActor
    func testCleanFromTheMenuBar() {
        let app = AppHarness.launch(fixture: "standard", delayMs: 300)
        defer { app.terminate() }
        toggleMenu(app)
        el(app, "menubar.scanComplete").waitToAppear(timeout: 20)
        toggleMenu(app)
        toggleMenu(app)
        el(app, "menubar.clean").waitToAppear().click()
        el(app, "menubar.cleaning").waitToAppear()
        el(app, "menubar.cleaned").waitToAppear(timeout: 20)
        XCTAssertTrue(app.staticTexts["Freed 65.6 GB"].exists)
        el(app, "menubar.done").click()
        // What is left needs review: the panel offers no more safe cleaning.
        el(app, "menubar.review").waitToAppear()
        XCTAssertFalse(el(app, "menubar.clean").exists)
    }

    @MainActor
    func testStopAfterThisItem() {
        let app = AppHarness.launch(fixture: "standard", delayMs: 1500)
        defer { app.terminate() }
        toggleMenu(app)
        el(app, "menubar.scanComplete").waitToAppear(timeout: 30)
        toggleMenu(app)
        toggleMenu(app)
        el(app, "menubar.clean").waitToAppear().click()
        el(app, "menubar.stopClean").waitToAppear().click()
        el(app, "menubar.cleaned").waitToAppear(timeout: 20)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value BEGINSWITH 'Stopped.'")).firstMatch.exists)
    }

    @MainActor
    func testScanningAndCancel() {
        let app = AppHarness.launch(fixture: "standard", delayMs: 3000)
        defer { app.terminate() }
        toggleMenu(app)
        el(app, "menubar.scanning").waitToAppear()
        XCTAssertTrue(app.staticTexts["Scanning…"].exists)
        XCTAssertTrue(app.staticTexts["Clean when the scan finishes"].exists || app.buttons["Clean when the scan finishes"].exists)
        el(app, "menubar.cancelScan").click()
        XCTAssertTrue(el(app, "menubar.scanning").waitForNonExistence(timeout: 5))
        XCTAssertTrue(el(app, "menubar.scan").exists)
    }

    @MainActor
    func testScanFailed() {
        let app = AppHarness.launch(fixture: "scan-error")
        defer { app.terminate() }
        toggleMenu(app)
        el(app, "menubar.scanFailed").waitToAppear()
        XCTAssertTrue(app.staticTexts["git is not installed: install the Xcode command line tools"].exists)
        XCTAssertTrue(el(app, "menubar.tryAgain").exists)
    }

    @MainActor
    func testNothingToClean() {
        let app = AppHarness.launch(fixture: "empty")
        defer { app.terminate() }
        toggleMenu(app)
        el(app, "menubar.nothingToClean").waitToAppear()
        XCTAssertTrue(app.staticTexts["Nothing to clean"].exists)
    }

    @MainActor
    func testCleanNeedsAttention() {
        let app = AppHarness.launch(fixture: "clean-errors")
        defer { app.terminate() }
        toggleMenu(app)
        el(app, "menubar.scanComplete").waitToAppear()
        toggleMenu(app)
        toggleMenu(app)
        el(app, "menubar.clean").waitToAppear().click()
        el(app, "menubar.cleanNeedsAttention").waitToAppear(timeout: 20)
        XCTAssertTrue(app.staticTexts["Gradle 9.9.1 caches wasn’t removed"].exists)
        XCTAssertTrue(app.staticTexts["BiblePlanner_watch_page_drag wasn’t removed"].exists)
        el(app, "menubar.done").click()
        el(app, "menubar.clean").waitToAppear()
    }
}
