import XCTest

/// Settings > Agents, on a copy of `Fixtures/agents-home`: the settings of the agents on
/// this Mac are never read or written.
final class AgentSettingsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor
    private func launch(_ environment: [String: String] = [:]) -> XCUIApplication {
        let home = AppHarness.fixturesRoot.appendingPathComponent("agents-home").path
        let app = AppHarness.launch(fixture: "standard", extraEnvironment: ["MOBCLEAN_FIXTURE_AGENTS_HOME": home].merging(environment) { $1 })
        el(app, "overview.clean").waitToAppear(timeout: 30)
        return app
    }

    @MainActor
    private func openAgents(_ app: XCUIApplication) {
        app.typeKey(",", modifierFlags: .command)
        app.toolbars.buttons["Agents"].waitToAppear().click()
        el(app, "agents.row.claude-code").waitToAppear()
    }

    @MainActor
    func testConnectAndDisconnect() {
        let app = launch()
        defer { app.terminate() }
        openAgents(app)
        XCTAssertFalse(el(app, "agents.status.claude-code").exists)
        el(app, "agents.connect.claude-code").click()
        el(app, "agents.sheet.connect").waitToAppear()
        // The lines, the file and where what is read can go, before anything is written.
        XCTAssertTrue(app.shows("~/.claude.json"))
        XCTAssertTrue(app.shows("/Applications/mobclean.app/Contents/Helpers/mobclean"))
        XCTAssertTrue(app.shows("company that runs its model"))
        // Esc connects nothing.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(el(app, "agents.sheet.connect").waitForNonExistence(timeout: 5))
        XCTAssertFalse(el(app, "agents.status.claude-code").exists)

        el(app, "agents.connect.claude-code").click()
        el(app, "agents.sheet.confirm").waitToAppear().click()
        el(app, "agents.sheet.connected").waitToAppear()
        el(app, "agents.sheet.done").click()
        el(app, "agents.status.claude-code").waitToAppear()

        el(app, "agents.disconnect.claude-code").click()
        el(app, "agents.sheet.disconnect").waitToAppear()
        el(app, "agents.sheet.confirm").click()
        XCTAssertTrue(el(app, "agents.status.claude-code").waitForNonExistence(timeout: 5))
        el(app, "agents.connect.claude-code").waitToAppear()
    }

    @MainActor
    func testTheAppMovedAndAFileWithAnError() {
        let app = launch()
        defer { app.terminate() }
        openAgents(app)
        XCTAssertTrue(app.shows("mobclean moved, so Codex can’t find it."))
        el(app, "agents.connect.codex").click()
        el(app, "agents.sheet.connect").waitToAppear()
        XCTAssertTrue(app.shows("/Users/dev/Downloads/mobclean.app"))
        el(app, "agents.sheet.confirm").click()
        el(app, "agents.sheet.done").waitToAppear().click()
        XCTAssertTrue(app.staticTexts["~/.codex/config.toml"].waitForExistence(timeout: 5))

        el(app, "agents.connect.antigravity").click()
        el(app, "agents.sheet.cantConnect").waitToAppear()
        XCTAssertTrue(app.shows("Line 6"))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(el(app, "agents.sheet.cantConnect").waitForNonExistence(timeout: 5))
        XCTAssertFalse(el(app, "agents.status.antigravity").exists)
    }

    @MainActor
    func testAnotherAgentByHand() {
        let app = launch()
        defer { app.terminate() }
        openAgents(app)
        el(app, "agents.setUp").click()
        let name = el(app, "agents.setUp.name").waitToAppear()
        name.click()
        name.typeText("My Cursor")
        XCTAssertTrue(app.shows("mcp --agent my-cursor"))
        el(app, "agents.sheet.confirm").click()
        el(app, "agents.status.my-cursor").waitToAppear()
    }

    /// Scrolls the pane until the element can be clicked.
    @MainActor
    private func reach(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        let element = el(app, id).waitToAppear()
        let pane = app.scrollViews.containing(.any, identifier: id).firstMatch
        for _ in 0..<10 where !element.isHittable { pane.scroll(byDeltaX: 0, deltaY: -120) }
        return element
    }

    /// "Remove without asking": it takes the confirmation to turn it on, safe items then go
    /// by themselves, and the one for review waits unticked.
    @MainActor
    func testRemoveWithoutAsking() {
        // The request arrives once the setting is on, and never before.
        let app = launch(["MOBCLEAN_FIXTURE_REQUESTS": AppHarness.fixturesRoot.appendingPathComponent("agents/mixed.json").path])
        defer { app.terminate() }
        openAgents(app)
        let picker = reach("agents.withoutAsking", app)
        picker.click()
        app.menuItems["Remove without asking"].waitToAppear().click()
        el(app, "agents.withoutAsking.sheet").waitToAppear()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(el(app, "agents.withoutAsking.sheet").waitForNonExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "Ask me every time")
        XCTAssertFalse(el(app, "agent.sidebar").exists)

        picker.click()
        app.menuItems["Remove without asking"].waitToAppear().click()
        el(app, "agents.withoutAsking.confirm").waitToAppear().click()
        el(app, "agent.sidebar").waitToAppear(timeout: 20)
        XCTAssertEqual(picker.value as? String, "Remove without asking")
        app.typeKey("w", modifierFlags: .command)
        el(app, "agent.sidebar.review").waitToAppear().click()
        el(app, "agent.wentAlone").waitToAppear(timeout: 20)
        XCTAssertEqual(el(app, "agent.check.wt-mac-app-sandbox").value as? Int, 0)
        XCTAssertFalse(el(app, "agent.check.wt-shared-strings").exists)
        el(app, "agent.sheet.deny").click()
        el(app, "agent.sheet.over").waitToAppear()

        // History has both parts, and only under the agents' filter.
        el(app, "agent.sheet.history").click()
        el(app, "main.history").waitToAppear()
        XCTAssertTrue(app.staticTexts["Claude Code removed 2 items without asking, as you chose in Settings"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.shows("Claude Code asked for 1 worktree · you didn’t allow it"))
        app.radioButtons["By me"].click()
        XCTAssertTrue(app.staticTexts["Claude Code removed 2 items without asking, as you chose in Settings"].waitForNonExistence(timeout: 5))
        el(app, "sidebar.worktrees").click()
        el(app, "row.wt-mac-app-sandbox").waitToAppear()
        XCTAssertFalse(el(app, "row.wt-shared-strings").exists)
    }

    @MainActor
    func testShowWhatAgentsDid() {
        let home = AppHarness.fixturesRoot.appendingPathComponent("agents-home").path
        let app = AppHarness.launch(fixture: "agents-history", extraEnvironment: ["MOBCLEAN_FIXTURE_AGENTS_HOME": home])
        defer { app.terminate() }
        el(app, "sidebar.history").waitToAppear(timeout: 30)
        openAgents(app)
        reach("agents.history", app).click()
        el(app, "main.history").waitToAppear()
        XCTAssertTrue(app.staticTexts["Claude Code asked · you approved 4 of 5"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.shows("Codex asked for 1 worktree · the request expired"))
        XCTAssertTrue(app.shows("Agents freed 34.8 GB: 21.0 GB you approved, 13.8 GB without asking"))
        XCTAssertFalse(app.shows("900 MB"))
        app.radioButtons["By me"].click()
        XCTAssertTrue(app.staticTexts["Claude Code asked · you approved 4 of 5"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.shows("900 MB"))
        app.radioButtons["Everything"].click()
        XCTAssertTrue(app.staticTexts["Claude Code asked · you approved 4 of 5"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.shows("900 MB"))
    }

    /// With notifications off, the pane says so.
    @MainActor
    func testNotificationsThatAreOff() {
        let app = launch(["MOBCLEAN_NOTIFICATIONS": "denied"])
        defer { app.terminate() }
        app.buttons["notifications.notNow"].firstMatch.waitToAppear().click()
        openAgents(app)
        el(app, "settings.notificationPermission").waitToAppear()
    }

    /// The way there from a request, in the menu bar.
    @MainActor
    func testAgentSettingsFromTheMenuBar() {
        let app = launch(["MOBCLEAN_FIXTURE_REQUESTS": AppHarness.fixturesRoot.appendingPathComponent("agents/request.json").path])
        defer { app.terminate() }
        el(app, "agent.sidebar").waitToAppear(timeout: 30)
        app.statusItems.firstMatch.waitToAppear().click()
        el(app, "agent.panel.settings").waitToAppear().click()
        el(app, "agents.row.claude-code").waitToAppear()
    }
}
