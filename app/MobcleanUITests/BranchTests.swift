import XCTest

/// Finished branches on fixtures: delete, delete with some kept, restore, restore under
/// another name, delete the saved copies, and the settings.
final class BranchTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func openBranches(_ fixture: String) -> XCUIApplication {
        let app = AppHarness.launch(fixture: fixture)
        el(app, "sidebar.branches").waitToAppear(timeout: 30).click()
        return app
    }

    @MainActor
    private func openHistory(_ fixture: String) -> XCUIApplication {
        let app = AppHarness.launch(fixture: fixture)
        el(app, "sidebar.history").waitToAppear(timeout: 30)
        el(app, "overview.tidyUp").waitToAppear(timeout: 30)
        el(app, "sidebar.history").click()
        el(app, "main.history").waitToAppear()
        return app
    }

    @MainActor
    func testDeleteThenRestore() {
        let app = AppHarness.launch(fixture: "branches")
        defer { app.terminate() }
        // The overview lists them apart from the sizes, which don't change.
        el(app, "overview.tidyUp").waitToAppear(timeout: 30)
        XCTAssertTrue(app.shows("65.6 GB"))
        el(app, "overview.tidyUp").click()
        el(app, "branches.delete").waitToAppear()
        XCTAssertTrue(app.shows("12 local branches in 2 repositories · 5 finished, 3 for review"))
        // A branch for review isn't ticked until the user does it.
        XCTAssertTrue(app.buttons["Delete 5 branches…"].exists)
        el(app, "check.br-web-wasm").click()
        el(app, "branches.delete").click()
        el(app, "branches.confirm").waitToAppear()
        XCTAssertTrue(app.staticTexts["Delete 6 branches?"].exists)
        XCTAssertTrue(app.shows("Branches on GitHub are not touched."))
        XCTAssertTrue(app.shows("spike/web-wasm has 6 commits that exist only on this Mac."))
        el(app, "branches.confirmDelete").click()
        el(app, "branches.done").waitToAppear(timeout: 30)
        XCTAssertTrue(app.staticTexts["6 branches deleted"].exists)
        el(app, "branches.openHistory").click()

        app.buttons.matching(identifier: "history.restore.fix/streak-milestone").firstMatch.waitToAppear().click()
        el(app, "restoreBranch.confirm").waitToAppear()
        el(app, "restore.go").click()
        el(app, "history.branchRestored").waitToAppear()
        XCTAssertTrue(app.shows("git switch fix/streak-milestone"))
        el(app, "history.restored.fix/streak-milestone").waitToAppear()
        // It is back in the list, kept.
        el(app, "sidebar.branches").click()
        el(app, "row.br-streak-milestone").waitToAppear()
        XCTAssertFalse(el(app, "check.br-streak-milestone").exists)
    }

    @MainActor
    func testSomeAreKept() {
        let app = openBranches("branches-skipped")
        defer { app.terminate() }
        el(app, "check.br-web-wasm").waitToAppear().click()
        el(app, "branches.delete").click()
        el(app, "branches.confirmDelete").waitToAppear().click()
        el(app, "branches.partial").waitToAppear(timeout: 30)
        XCTAssertTrue(app.staticTexts["4 of 6 branches deleted"].exists)
        XCTAssertTrue(app.shows("2 changed after the scan, so mobclean kept them."))
        XCTAssertTrue(app.shows("It has a new commit, made"))
        XCTAssertTrue(app.shows("in the worktree currency-tests"))
        el(app, "sheet.doneButton").click()
        el(app, "row.br-web-wasm").waitToAppear()
        XCTAssertFalse(el(app, "row.br-qr-invite").exists)
        // The two kept are not ticked any more: the commit the user saw is an old one.
        XCTAssertTrue(app.buttons["Nothing selected"].exists)
    }

    @MainActor
    func testRestoreUnderAnotherName() {
        let app = openHistory("branches")
        defer { app.terminate() }
        el(app, "history.restore.spike/web-wasm").waitToAppear().click()
        el(app, "restore.go").waitToAppear().click()
        el(app, "restoreBranch.nameTaken").waitToAppear()
        XCTAssertTrue(app.shows("That name is in use"))
        XCTAssertEqual(el(app, "restoreBranch.name").value as? String, "spike/web-wasm-restored")
        el(app, "restoreBranch.go").click()
        el(app, "history.branchRestored").waitToAppear()
        XCTAssertTrue(app.shows("git switch spike/web-wasm-restored"))
    }

    @MainActor
    func testDeleteSavedCopies() {
        let app = openHistory("branches")
        defer { app.terminate() }
        el(app, "history.deleteCopies").waitToAppear().click()
        el(app, "copies.confirm").waitToAppear()
        XCTAssertTrue(app.shows("Delete the saved copies of 3 branches?"))
        XCTAssertTrue(app.shows("2 of them have commits that were only on this Mac."))
        el(app, "copies.delete").click()
        XCTAssertTrue(el(app, "history.deleteCopies").waitForNonExistence(timeout: 10))
        XCTAssertFalse(el(app, "history.restore.spike/skia-charts").exists)
        XCTAssertFalse(app.shows("CAN BE RESTORED"))
    }

    @MainActor
    func testAlwaysKeepAndSettings() {
        let app = openBranches("branches")
        defer { app.terminate() }
        el(app, "row.br-streak-milestone").waitToAppear().click()
        el(app, "detail.alwaysKeep").waitToAppear().click()
        XCTAssertTrue(el(app, "check.br-streak-milestone").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Delete 4 branches…"].exists)

        app.typeKey(",", modifierFlags: .command)
        app.toolbars.buttons["Projects"].waitToAppear().click()
        el(app, "settings.editAlwaysKeep").waitToAppear()
        XCTAssertTrue(app.shows("main, develop, release/*, fix/streak-milestone, and any branch you are on"))
        el(app, "settings.editAlwaysKeep").click()
        let field = el(app, "alwaysKeep.field").waitToAppear()
        field.click()
        field.typeText("hotfix/*")
        el(app, "alwaysKeep.add").click()
        el(app, "alwaysKeep.remove.develop").click()
        el(app, "alwaysKeep.done").click()
        XCTAssertTrue(el(app, "alwaysKeep.done").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.shows("main, release/*, fix/streak-milestone, hotfix/*, and any branch you are on"))
        // Off: the section goes away.
        el(app, "settings.findBranches").click()
        XCTAssertTrue(el(app, "sidebar.branches").waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testWithoutGitHub() {
        let app = AppHarness.launch(fixture: "branches-no-github")
        defer { app.terminate() }
        el(app, "issues.seeResults").waitToAppear(timeout: 30)
        el(app, "sidebar.branches").click()
        el(app, "branches.noGitHub").waitToAppear()
        XCTAssertTrue(app.buttons["Delete 1 branch…"].exists)
        el(app, "branches.connectGitHub").click()
        el(app, "settings.githubStatus").waitToAppear()
    }

    @MainActor
    func testNoFinishedBranches() {
        let app = openBranches("branches-none")
        defer { app.terminate() }
        el(app, "branches.showKept").waitToAppear()
        XCTAssertTrue(app.shows("No finished branches"))
        el(app, "branches.showKept").click()
        el(app, "row.br-shared-audio-cache").waitToAppear()
    }
}
