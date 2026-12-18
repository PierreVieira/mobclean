import XCTest

/// The privacy policy and the terms: from Settings, through a link between them.
final class LegalTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// Waits for the window to show the text with this title. It reads the title's label: a
    /// predicate finds nothing in a selectable Text.
    @MainActor
    private func waitForText(_ app: XCUIApplication, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let shown = el(app, "legal.title")
        shown.waitToAppear(file: file, line: line)
        let deadline = Date().addingTimeInterval(10)
        while shown.label != title, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(shown.label, title, file: file, line: line)
    }

    @MainActor
    func testBothTextsInTheAppsWindow() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 30)
        XCTAssertFalse(el(app, "legal.title").exists)
        app.typeKey(",", modifierFlags: .command)
        app.toolbars.buttons["General"].waitToAppear().click()
        el(app, "settings.legal.privacy").waitToAppear().click()
        waitForText(app, "Privacy policy (fixture)")
        app.links["the license"].firstMatch.waitToAppear().click()
        waitForText(app, "Terms of use (fixture)")
        // The terms' fixture is the copy in the app: the window says so.
        el(app, "legal.isCopy").waitToAppear()
        app.menuBars.menuBarItems["Help"].click()
        app.menuItems["Privacy Policy"].waitToAppear().click()
        waitForText(app, "Privacy policy (fixture)")
    }
}
