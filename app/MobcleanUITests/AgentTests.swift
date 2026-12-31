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

    /// Waits for the sheet to have this title. It is a header, and XCTest has no element type
    /// for one: it goes by its identifier, not among the texts. When it isn't there, the log
    /// says what is on screen.
    @MainActor
    private func waitForTitle(_ app: XCUIApplication, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let shown = el(app, "agent.sheet.title")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if shown.exists, shown.label == title || shown.value as? String == title { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("the sheet's title isn't “\(title)”:\n\(app.debugDescription)", file: file, line: line)
    }

    /// The scan of a request's items takes long on a big one: the card says the bytes counted so far.
    @MainActor
    func testACheckSaysHowMuchWasMeasured() {
        let file = AppHarness.fixturesRoot.appendingPathComponent("agents/request.json").path
        let app = AppHarness.launch(fixture: "standard", delayMs: 1500, extraEnvironment: ["MOBCLEAN_FIXTURE_REQUESTS": file])
        defer { app.terminate() }
        el(app, "agent.sidebar").waitToAppear(timeout: 90)
        openPanel(app)
        let count = el(app, "agent.checking.count")
        let measured = NSPredicate(format: "value MATCHES %@ OR label MATCHES %@", "1[34] of 20 · [0-9.]+ GB", "1[34] of 20 · [0-9.]+ GB")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: measured, object: count)], timeout: 120), .completed,
                       "the check doesn't say the bytes counted:\n\(app.debugDescription)")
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
        waitForTitle(app, "Freed 19.2 GB")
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

    /// One brought back and one not: each takes its own answer, in the sheet.
    @MainActor
    func testARestoreApprovedAndARecreateDenied() {
        let app = launch("bring-back")
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["2 requests of agents"].waitForExistence(timeout: 10))
        openPanel(app)
        el(app, "agent.panel.review.codex").waitToAppear().click()
        el(app, "agent.sheet.waiting").waitToAppear()
        waitForTitle(app, "Codex wants to restore 1 worktree")
        XCTAssertTrue(app.shows("Restoring always asks, whatever you chose for safe items."))
        let restore = el(app, "agent.sheet.restore")
        waitUntilEnabled(restore)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(el(app, "agent.sheet.waiting").exists)
        restore.click()
        el(app, "agent.sheet.done").waitToAppear(timeout: 20)
        waitForTitle(app, "bp-hero is back")
        el(app, "agent.sheet.close").click()

        el(app, "agent.sidebar.review").waitToAppear().click()
        el(app, "agent.sheet.waiting").waitToAppear()
        waitForTitle(app, "Claude Code wants to recreate 1 emulator")
        el(app, "agent.sheet.deny").click()
        el(app, "agent.sheet.over").waitToAppear()
        el(app, "agent.sheet.history").click()
        el(app, "main.history").waitToAppear()
        XCTAssertTrue(app.staticTexts["Codex asked to restore it · you approved"].waitForExistence(timeout: 10)
            || app.shows("Codex asked to restore it · you approved"))
        XCTAssertTrue(app.shows("Claude Code asked to recreate BiblePlanner_bp_hero · you didn’t allow it"))
        // Denied: History still offers it.
        app.radioButtons["Everything"].click()
        el(app, "history.recreate.BiblePlanner_bp_hero").waitToAppear()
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
