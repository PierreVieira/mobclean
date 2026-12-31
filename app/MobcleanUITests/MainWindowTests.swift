import XCTest

/// The main window on fixtures: lists, details, the clean sheet, scanning, problems
/// and the empty state.
final class MainWindowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func text(_ app: XCUIApplication, beginsWith prefix: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "value BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    func testFirstScanThenConfirmThenCleaned() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 20).click()
        el(app, "sheet.confirm").waitToAppear()
        XCTAssertTrue(app.staticTexts["Remove 8 items?"].exists)
        el(app, "sheet.remove").click()
        el(app, "sheet.done").waitToAppear(timeout: 30)
        XCTAssertTrue(app.staticTexts["Freed 65.6 GB"].exists)
        el(app, "sheet.doneButton").click()
        XCTAssertTrue(el(app, "overview.clean").waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testARunningCleanSaysWhatItRemoves() {
        let app = AppHarness.launch(fixture: "standard", delayMs: 3000)
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 60).click()
        el(app, "sheet.remove").waitToAppear().click()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value MATCHES 'Removing [0-9]+ of [0-9]+: .+'")).firstMatch
            .waitForExistence(timeout: 30))
    }

    @MainActor
    func testACleanSaysHowFarMeasuringIs() {
        let app = AppHarness.launch(fixture: "measuring", delayMs: 1500)
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 60).click()
        el(app, "sheet.remove").waitToAppear().click()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value MATCHES 'Measuring sizes · [0-9]+ of 8 · [0-9].+'")).firstMatch
            .waitForExistence(timeout: 30))
        el(app, "sheet.done").waitToAppear(timeout: 60)
    }

    @MainActor
    func testRemoveAReviewItemByItsCheckbox() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        el(app, "sidebar.worktrees").waitToAppear(timeout: 20).click()
        // Only the review item is picked: untick the REMOVE ones, tick mac-app-sandbox.
        for id in ["wt-remove-compose-multiplatform", "wt-watch-page-drag-minimize", "wt-shared-strings", "wt-reader-prefetch"] {
            el(app, "check.\(id)").waitToAppear().click()
        }
        el(app, "check.wt-mac-app-sandbox").click()
        el(app, "category.clean").click()
        el(app, "sheet.confirm").waitToAppear()
        XCTAssertTrue(app.staticTexts["Remove 1 item?"].exists)
        XCTAssertTrue(text(app, beginsWith: "mac-app-sandbox has 3 unpushed commits.").exists)
        el(app, "sheet.remove").click()
        el(app, "sheet.done").waitToAppear(timeout: 30)
        el(app, "sheet.doneButton").click()
        XCTAssertTrue(el(app, "row.wt-mac-app-sandbox").waitForNonExistence(timeout: 5))
        XCTAssertTrue(el(app, "row.wt-shared-strings").exists)
    }

    /// Many items: the lists scroll, so the sheet's buttons stay in reach, and Return
    /// doesn't remove while some of the warnings are out of sight.
    @MainActor
    func testALongCleanScrollsItsLists() {
        let app = AppHarness.launch(fixture: "unsaved-work")
        defer { app.terminate() }
        el(app, "sidebar.worktrees").waitToAppear(timeout: 20).click()
        for n in 1...12 { el(app, "check.wt-task-\(n)").waitToAppear().click() }
        el(app, "category.clean").click()
        el(app, "sheet.confirm").waitToAppear()
        XCTAssertTrue(app.shows("12 worktrees have unsaved work."))
        let warnings = el(app, "sheet.warnings").waitToAppear()
        let last = el(app, "sheet.warning.wt-task-12").waitToAppear()
        last.waitUntil(isInView: false, of: warnings)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertFalse(el(app, "sheet.done").waitForExistence(timeout: 3))
        warnings.scroll(byDeltaX: 0, deltaY: -1000)
        last.waitUntil(isInView: true, of: warnings)

        el(app, "sheet.remove").click()
        el(app, "sheet.done").waitToAppear(timeout: 30)
        let removed = el(app, "sheet.removed").waitToAppear()
        let lastRemoved = removed.staticTexts["task-12"].waitToAppear()
        lastRemoved.waitUntil(isInView: false, of: removed)
        removed.scroll(byDeltaX: 0, deltaY: -1000)
        lastRemoved.waitUntil(isInView: true, of: removed)
        el(app, "sheet.doneButton").click()
        XCTAssertTrue(el(app, "sheet.done").waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testFilterAndDetails() {
        let app = AppHarness.launch(fixture: "standard")
        defer { app.terminate() }
        el(app, "sidebar.worktrees").waitToAppear(timeout: 20).click()
        app.radioButtons["Review"].waitToAppear().click()
        XCTAssertTrue(el(app, "row.wt-shared-strings").waitForNonExistence(timeout: 5))
        el(app, "row.wt-episode-parts").click()
        el(app, "detail.warning").waitToAppear()
        XCTAssertTrue(app.staticTexts["episode-parts"].exists)
    }

    @MainActor
    func testBuildCachesSayWhyOneIsKept() {
        let app = AppHarness.launch(fixture: "caches")
        defer { app.terminate() }
        el(app, "sidebar.caches").waitToAppear(timeout: 20).click()
        el(app, "row.cache-npm").waitToAppear()
        el(app, "row.cache-gradle").waitToAppear().click()
        XCTAssertTrue(text(app, beginsWith: "Its tool, or a program that runs from it").waitForExistence(timeout: 5))
    }

    @MainActor
    func testScanWithProblems() {
        let app = AppHarness.launch(fixture: "problems")
        defer { app.terminate() }
        el(app, "main.scanIssues").waitToAppear(timeout: 20)
        XCTAssertTrue(app.staticTexts["The scan finished, with 3 problems"].exists)
        XCTAssertTrue(app.staticTexts["NOT CHECKED"].exists)
        el(app, "issues.seeResults").click()
        el(app, "overview.clean").waitToAppear()
    }

    @MainActor
    func testEmptyStateAndWhatIsKept() {
        let app = AppHarness.launch(fixture: "empty")
        defer { app.terminate() }
        el(app, "empty.title").waitToAppear(timeout: 20)
        XCTAssertTrue(app.shows("Your Mac is clean"))
        el(app, "empty.keptWhy").click()
        el(app, "kept.title").waitToAppear()
        XCTAssertTrue(el(app, "kept.group.inUse").exists)
        XCTAssertTrue(el(app, "kept.group.taskOpen").exists)
    }

    @MainActor
    func testCleaningThatFails() {
        let app = AppHarness.launch(fixture: "clean-errors")
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 20).click()
        el(app, "sheet.remove").waitToAppear().click()
        el(app, "sheet.errors").waitToAppear(timeout: 30)
        XCTAssertTrue(app.staticTexts["Removed 6 of 8 items · freed 29.7 GB"].exists)
        XCTAssertTrue(app.staticTexts["Gradle 9.9.1 caches"].exists)
    }

    /// A scan that ends while the confirmation waits: what it changed leaves the sheet, and
    /// is not removed. The fixture's second scan finds one safe worktree with work to review.
    @MainActor
    func testAConfirmationDropsWhatANewScanChanged() {
        let app = AppHarness.launch(fixture: "confirm-changed")
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 20).click()
        el(app, "sheet.remove").waitToAppear()
        XCTAssertTrue(app.shows("Remove 8 items?"))
        XCTAssertTrue(app.shows("shared-strings"))

        // The menu bar's scan works while the sheet is open.
        app.statusItems.firstMatch.waitToAppear().click()
        el(app, "menubar.scan").waitToAppear().click()
        let fewer = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "Remove 7 items?", "Remove 7 items?")).firstMatch
        fewer.waitToAppear(timeout: 30)
        XCTAssertFalse(app.shows("Remove 8 items?"))
    }

    /// One big item is measured for long with no item done: the step says the bytes counted so far.
    @MainActor
    func testScanningSaysHowMuchWasMeasured() {
        let app = AppHarness.launch(fixture: "standard", delayMs: 1500)
        defer { app.terminate() }
        el(app, "main.scanning").waitToAppear()
        let count = el(app, "scanning.count")
        let measured = NSPredicate(format: "value MATCHES %@ OR label MATCHES %@", "1[34] of 20 · [0-9.]+ GB", "1[34] of 20 · [0-9.]+ GB")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: measured, object: count)], timeout: 60), .completed,
                       "the measuring step doesn't say the bytes counted:\n\(app.debugDescription)")
        el(app, "scanning.cancel").click()
        XCTAssertTrue(el(app, "main.scanning").waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testScanningScreenAndCancel() {
        let app = AppHarness.launch(fixture: "standard", delayMs: 3000)
        defer { app.terminate() }
        el(app, "main.scanning").waitToAppear()
        XCTAssertTrue(app.staticTexts["Scanning your Mac"].exists)
        el(app, "scanning.cancel").click()
        XCTAssertTrue(el(app, "main.scanning").waitForNonExistence(timeout: 5))
    }
}
