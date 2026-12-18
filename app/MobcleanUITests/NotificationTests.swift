import XCTest

/// The main window asks once, after onboarding, to turn notifications on.
final class NotificationTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAsksOnceAndNotNowIsForGood() {
        let suite = ["MOBCLEAN_DEFAULTS_SUITE": "mobclean-e2e-\(UUID().uuidString)", "MOBCLEAN_NOTIFICATIONS": "notDetermined"]
        let app = AppHarness.launch(fixture: "standard", extraEnvironment: suite)
        let question = app.staticTexts["Turn on notifications?"]
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        app.buttons["notifications.notNow"].firstMatch.click()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        app.terminate()

        // The same preferences on the next launch: not asked again.
        let again = AppHarness.launch(fixture: "standard", extraEnvironment: suite)
        defer { again.terminate() }
        again.descendants(matching: .any)["sidebar.worktrees"].waitToAppear(timeout: 20)
        XCTAssertFalse(again.staticTexts["Turn on notifications?"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testDeniedOffersSystemSettings() {
        let app = AppHarness.launch(fixture: "standard", extraEnvironment: ["MOBCLEAN_NOTIFICATIONS": "denied"])
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Notifications are off for mobclean"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["notifications.allow"].firstMatch.exists)
        XCTAssertTrue(app.shows("Open System Settings"))
        // Not clicked: it would open the real System Settings.
        app.buttons["notifications.notNow"].firstMatch.click()
    }

    @MainActor
    func testNotAskedWhenNotificationsAreOn() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        app.descendants(matching: .any)["sidebar.worktrees"].waitToAppear(timeout: 20)
        XCTAssertFalse(app.staticTexts["Turn on notifications?"].waitForExistence(timeout: 3))
    }
}
