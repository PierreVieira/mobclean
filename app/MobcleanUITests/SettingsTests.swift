import XCTest

/// Settings: its panes, and onboarding again from Advanced.
final class SettingsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    func testSidebarOpensSettings() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        el(app, "sidebar.settings").waitToAppear(timeout: 30).click()
        app.toolbars.buttons["General"].waitToAppear()
    }

    @MainActor
    func testPanesAndOnboardingAgain() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 30)
        app.typeKey(",", modifierFlags: .command)
        // Settings opens on the pane used last.
        app.toolbars.buttons["General"].waitToAppear().click()
        el(app, "settings.menuBar").waitToAppear()
        // On until the user turns it off.
        XCTAssertEqual(el(app, "settings.usageData").waitToAppear().value as? Int, 1)
        app.toolbars.buttons["Projects"].click()
        el(app, "settings.addFolder").waitToAppear()
        app.toolbars.buttons["GitHub"].click()
        el(app, "settings.githubStatus").waitToAppear()
        XCTAssertTrue(el(app, "settings.github.connected").waitForExistence(timeout: 10))
        // Without fixtures of agents, it only says so.
        app.toolbars.buttons["Agents"].click()
        XCTAssertTrue(app.staticTexts["This build has no mobclean inside it."].waitForExistence(timeout: 10))
        app.toolbars.buttons["Notifications"].click()
        el(app, "settings.notifyAgents").waitToAppear()
        el(app, "settings.lowSpace").waitToAppear()
        app.toolbars.buttons["Advanced"].click()
        el(app, "settings.scanner").waitToAppear()
        XCTAssertTrue(app.shows("Version 1.0.0."))
        el(app, "settings.onboardingAgain").click()
        el(app, "onboarding.welcome").waitToAppear()
    }
}
