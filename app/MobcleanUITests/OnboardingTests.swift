import XCTest

/// Onboarding, then the first scan, then the clean confirmation, then cleaned.
final class OnboardingTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    func testOnboardingThenFirstScanThenCleaned() {
        let app = AppHarness.launch(fixture: "standard", onboarding: true)
        defer { app.terminate() }
        el(app, "onboarding.welcome").waitToAppear()
        XCTAssertTrue(app.shows("Welcome to mobclean"))
        // Sharing is on until the user turns it off, and the texts are one click away.
        let sharing = el(app, "onboarding.usageData").waitToAppear()
        XCTAssertEqual(sharing.value as? Int, 1)
        sharing.click()
        XCTAssertEqual(sharing.value as? Int, 0)
        el(app, "onboarding.agreement").waitToAppear()
        el(app, "onboarding.legal.terms").waitToAppear()
        el(app, "onboarding.legal.privacy").waitToAppear()
        el(app, "onboarding.next").click()

        // Folders: the usual folders found, and a device prefix as a chip.
        el(app, "onboarding.folders").waitToAppear()
        XCTAssertTrue(app.shows("~/StudioProjects"))
        XCTAssertTrue(app.shows("Found 20 git repositories"))
        let field = el(app, "prefixes.field")
        field.click()
        field.typeText("BiblePlanner_")
        el(app, "prefixes.add").click()
        el(app, "prefix.BiblePlanner_").waitToAppear()
        el(app, "onboarding.next").click()

        // GitHub: sign in with the browser (answered by fixtures).
        el(app, "onboarding.github").waitToAppear()
        el(app, "github.browser").click()
        el(app, "github.signIn").waitToAppear().click()
        el(app, "github.signedIn").waitToAppear()
        el(app, "onboarding.next").click()

        el(app, "onboarding.permissions").waitToAppear()
        XCTAssertTrue(app.shows("Xcode 27.3"))
        el(app, "onboarding.next").click()

        el(app, "onboarding.menuBar").waitToAppear()
        XCTAssertTrue(app.buttons["Start First Scan"].exists)
        el(app, "onboarding.next").click()

        // The first scan, its confirmation and the result.
        el(app, "overview.clean").waitToAppear(timeout: 30).click()
        el(app, "sheet.confirm").waitToAppear()
        el(app, "sheet.remove").click()
        el(app, "sheet.done").waitToAppear(timeout: 30)
        el(app, "sheet.doneButton").click()
    }

    @MainActor
    func testSkipAndBack() {
        let app = AppHarness.launch(fixture: "standard", onboarding: true)
        defer { app.terminate() }
        el(app, "onboarding.next").waitToAppear().click()
        el(app, "onboarding.skip").waitToAppear().click()
        el(app, "onboarding.github").waitToAppear()
        el(app, "onboarding.back").click()
        el(app, "onboarding.folders").waitToAppear()
        el(app, "prefixes.tie").click()
        XCTAssertTrue(app.shows("Off: task emulators and simulators are left alone."))
    }
}
