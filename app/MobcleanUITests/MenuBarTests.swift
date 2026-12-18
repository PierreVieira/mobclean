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

    /// Settings can't be minimized, but it can end up behind the main window and other apps.
    @MainActor
    func testSettingsComesToTheFront() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 30)
        app.typeKey(",", modifierFlags: .command)
        app.toolbars.buttons["General"].waitToAppear()
        toggleMenu(app)
        el(app, "menubar.open").waitToAppear().click()
        app.waitForFrontWindow("main")
        // Finder keeps the focus after this test; every test's launch takes it back.
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        if !el(app, "menubar.settings").exists { toggleMenu(app) }
        el(app, "menubar.settings").waitToAppear().click()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "mobclean didn't come to the front")
        app.waitForFrontWindow("com_apple_SwiftUI_Settings_window")
    }

    @MainActor
    func testMainWindowComesBackFromTheDock() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        let clean = el(app, "overview.clean").waitToAppear(timeout: 30)
        app.typeKey("m", modifierFlags: .command)
        clean.waitUntil(isHittable: false)
        toggleMenu(app)
        el(app, "menubar.open").waitToAppear().click()
        clean.waitUntil(isHittable: true)
    }

    /// The menu bar icon and the background scans outlive the window.
    @MainActor
    func testClosingTheMainWindowKeepsTheAppRunning() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        let clean = el(app, "overview.clean").waitToAppear(timeout: 30)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(clean.waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.wait(for: .notRunning, timeout: 3), "closing the main window quit mobclean")
        XCTAssertTrue(app.statusItems.firstMatch.exists, "the menu bar icon went away with the window")
        toggleMenu(app)
        el(app, "menubar.open").waitToAppear().click()
        clean.waitToAppear()
    }

    /// Without the menu bar icon, the Dock is the way back to a closed window.
    @MainActor
    func testMainWindowReopensFromTheDockWithoutTheMenuBarIcon() async throws {
        let app = AppHarness.launch(fixture: "standard", extraArguments: ["-showInMenuBar", "<false/>"])
        defer { app.terminate() }
        let main = app.windows["main"].waitToAppear()
        XCTAssertFalse(app.statusItems.firstMatch.exists)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(main.waitForNonExistence(timeout: 10))
        // Opening a running app sends it what a click on its Dock icon does. Another
        // running copy of mobclean would get it instead.
        let bundle = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("mobclean.app")
        let opened = try await NSWorkspace.shared.openApplication(at: bundle, configuration: .init())
        try XCTSkipIf(opened.bundleURL?.standardizedFileURL != bundle.standardizedFileURL, "another copy of mobclean is running")
        main.waitToAppear()
    }
}
