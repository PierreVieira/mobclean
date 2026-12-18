import XCTest

/// A scan problem set aside with Ignore, and brought back from Settings.
final class IgnoreProblemTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    func testIgnoreAProblemAndStopIgnoringIt() {
        let app = AppHarness.launch(fixture: "problems")
        defer { app.terminate() }
        el(app, "main.scanIssues").waitToAppear(timeout: 20)
        XCTAssertTrue(app.staticTexts["The scan finished, with 3 problems"].exists)
        XCTAssertTrue(el(app, "badge.worktrees").exists)

        // GitHub couldn't be reached for one repository: the only worktrees problem.
        el(app, "issues.ignore.gh_unavailable|/Users/me/StudioProjects/blitz-split").click()
        XCTAssertTrue(app.staticTexts["The scan finished, with 2 problems"].waitForExistence(timeout: 5))
        XCTAssertFalse(el(app, "issues.ignore.gh_unavailable|/Users/me/StudioProjects/blitz-split").exists)
        XCTAssertTrue(el(app, "badge.worktrees").waitForNonExistence(timeout: 5))
        XCTAssertTrue(el(app, "badge.ios").exists)
        // A category that wasn't checked keeps saying so: no Ignore for it.
        XCTAssertFalse(el(app, "issues.ignore.simctl_failed|").exists)

        // Settings > Advanced lists it; Stop Ignoring brings it back.
        app.typeKey(",", modifierFlags: .command)
        app.toolbars.buttons["Advanced"].waitToAppear().click()
        el(app, "settings.ignoredProblems").waitToAppear()
        XCTAssertTrue(app.shows("/Users/me/StudioProjects/blitz-split"))
        el(app, "settings.stopIgnoring.gh_unavailable|/Users/me/StudioProjects/blitz-split").click()
        XCTAssertTrue(app.shows("No problems are ignored."))
        XCTAssertTrue(el(app, "badge.worktrees").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["The scan finished, with 3 problems"].exists)
    }
}
