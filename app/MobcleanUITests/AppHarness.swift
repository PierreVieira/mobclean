import XCTest

/// Launches the app on a fixture folder of app/Fixtures, never on the real CLI.
enum AppHarness {
    static var fixturesRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    @MainActor
    static func launch(fixture: String, delayMs: Int = 0, onboarding: Bool = false, language: String = "en",
                       locale: String = "en_US", extraArguments: [String] = [],
                       extraEnvironment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["MOBCLEAN_FIXTURES"] = fixturesRoot.appendingPathComponent(fixture).path
        app.launchEnvironment["MOBCLEAN_FIXTURE_DELAY_MS"] = String(delayMs)
        // A fresh set of preferences per launch: no run sees another's choices.
        app.launchEnvironment["MOBCLEAN_DEFAULTS_SUITE"] = "mobclean-e2e-\(UUID().uuidString)"
        if !onboarding { app.launchEnvironment["MOBCLEAN_SKIP_ONBOARDING"] = "1" }
        for (k, v) in extraEnvironment { app.launchEnvironment[k] = v }
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(\(language))", "-AppleLocale", locale] + extraArguments
        app.launch()
        return app
    }
}

extension XCUIElement {
    /// Waits for the element, and fails the test with its name if it never comes.
    @MainActor
    @discardableResult
    func waitToAppear(timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !waitForExistence(timeout: timeout) {
            XCTFail("\(self) did not appear", file: file, line: line)
        }
        return self
    }

    /// Waits until the element can be clicked, or until it's covered, minimized or gone.
    @MainActor
    func waitUntil(isHittable: Bool, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let hittable = NSPredicate(format: "exists == YES AND hittable == YES")
        let expected = isHittable ? hittable : NSCompoundPredicate(notPredicateWithSubpredicate: hittable)
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: self)], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(self) hittable should be \(isHittable)", file: file, line: line)
    }

    /// Waits until the element is inside what a scroll shows, or out of it. A row out of
    /// view is still hittable to XCTest, which would scroll to it.
    @MainActor
    func waitUntil(isInView: Bool, of scroll: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date.now.addingTimeInterval(timeout)
        while scroll.frame.intersects(frame) != isInView, Date.now < end { RunLoop.current.run(until: .now + 0.2) }
        XCTAssertEqual(scroll.frame.intersects(frame), isInView, "\(self) in view should be \(isInView)", file: file, line: line)
    }
}

extension XCUIApplication {
    /// Waits until this window is in front of the app's others, wherever they are on the screen.
    @MainActor
    func waitForFrontWindow(_ id: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        // Windows are listed from front to back.
        let front = windows.element(boundBy: 0)
        let expected = NSPredicate(format: "exists == YES AND identifier == %@", id)
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: front)], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(id) isn't the front window", file: file, line: line)
    }

    /// Any element that shows this text in its value or its label.
    @MainActor
    func shows(_ text: String) -> Bool {
        // Text, then buttons and groups: a query over every element is too slow on CI.
        let predicate = NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)
        return staticTexts.matching(predicate).firstMatch.exists
            || buttons.matching(predicate).firstMatch.exists
            || groups.matching(predicate).firstMatch.exists
    }
}
