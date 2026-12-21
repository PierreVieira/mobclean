import XCTest

/// Requests of agents, delivered from a fixture and answered by clicking, as the user does.
/// The scanner is the fixtures' one: nothing on this Mac is read or removed.
final class AgentTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func launch(_ requests: String) -> XCUIApplication {
        let file = AppHarness.fixturesRoot.appendingPathComponent("agents/\(requests).json").path
        let app = AppHarness.launch(fixture: "standard", extraEnvironment: ["MOBCLEAN_FIXTURE_REQUESTS": file])
        // It arrived: the panel shows it from its first moment.
        el(app, "agent.sidebar").waitToAppear(timeout: 30)
        return app
    }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor
    private func openPanel(_ app: XCUIApplication) { app.statusItems.firstMatch.waitToAppear().click() }

    @MainActor
    private func waitUntilEnabled(_ element: XCUIElement) {
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == YES AND enabled == YES"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "\(element) isn't enabled")
    }

    @MainActor
    func testARequestApprovedInPart() {
        let app = launch("request")
        defer { app.terminate() }
        openPanel(app)
        el(app, "agent.panel.waiting").waitToAppear()
        el(app, "agent.panel.review").click()
        el(app, "agent.sheet.waiting").waitToAppear()
        let remove = el(app, "agent.sheet.remove")
        waitUntilEnabled(remove)
        // Return approves nothing, and the item for review arrives unticked.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(el(app, "agent.sheet.waiting").exists)
        XCTAssertEqual(el(app, "agent.check.wt-mac-app-sandbox").value as? Int, 0)
        XCTAssertEqual(el(app, "agent.check.wt-shared-strings").value as? Int, 1)
        el(app, "agent.check.wt-shared-strings").click()
        XCTAssertTrue(app.buttons["Remove 3 Items · 19.2 GB"].waitForExistence(timeout: 5))
        remove.click()
        el(app, "agent.sheet.done").waitToAppear(timeout: 20)
        XCTAssertTrue(app.shows("Freed 19.2 GB"))
        XCTAssertTrue(app.shows("You kept it"))
        el(app, "agent.sheet.close").click()
        // What was left out is still in the lists.
        el(app, "sidebar.worktrees").waitToAppear().click()
        el(app, "row.wt-shared-strings").waitToAppear()
        XCTAssertFalse(el(app, "row.wt-remove-compose-multiplatform").exists)
        XCTAssertFalse(el(app, "agent.sidebar").exists)
    }

    @MainActor
    func testADeniedRequestRemovesNothing() {
        let app = launch("request")
        defer { app.terminate() }
        openPanel(app)
        el(app, "agent.panel.waiting").waitToAppear()
        el(app, "agent.panel.deny").click()
        el(app, "agent.panel.over").waitToAppear()
        XCTAssertTrue(app.shows("You didn’t allow it"))
        el(app, "agent.panel.ok").click()
        XCTAssertTrue(el(app, "agent.panel.over").waitForNonExistence(timeout: 5))
        openPanel(app) // close it
        el(app, "sidebar.worktrees").waitToAppear().click()
        for id in ["wt-shared-strings", "wt-remove-compose-multiplatform", "wt-watch-page-drag-minimize", "wt-mac-app-sandbox"] {
            el(app, "row.\(id)").waitToAppear()
        }
    }

    /// Opened by a request it can't notify about, it shows its window.
    @MainActor
    func testOpenedForAnAgentWithoutNotifications() {
        let file = AppHarness.fixturesRoot.appendingPathComponent("agents/request.json").path
        let app = AppHarness.launch(fixture: "standard", extraArguments: ["--opened-for-agent"],
                                    extraEnvironment: ["MOBCLEAN_FIXTURE_REQUESTS": file, "MOBCLEAN_NOTIFICATIONS": "denied"])
        defer { app.terminate() }
        el(app, "agent.sidebar").waitToAppear(timeout: 30)
    }

    /// Each is answered on its own, and a kept item can't be ticked.
    @MainActor
    func testSeveralRequests() {
        let app = launch("queue")
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["2 requests of agents"].waitForExistence(timeout: 10))
        openPanel(app)
        el(app, "agent.panel.list").waitToAppear()
        XCTAssertTrue(el(app, "agent.panel.review.codex").exists)
        el(app, "agent.panel.review.claude-code").click()
        el(app, "agent.sheet.waiting").waitToAppear()
        XCTAssertTrue(el(app, "agent.check.wt-shared-strings").exists)
        XCTAssertFalse(el(app, "agent.check.avd-Pixel_9").exists)
        // Esc puts it off: both still wait.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(el(app, "agent.sheet.waiting").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2 requests of agents"].exists)
    }
}
