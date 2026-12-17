import XCTest

/// The screenshots for the release page and the README, taken on the `standard` fixture in each
/// language the app ships in. They only run when asked for: `scripts/screenshots.sh` sets
/// `MOBCLEAN_SCREENSHOTS=1` and exports the attachments to `app/build/screenshots`.
final class ScreenshotTests: XCTestCase {
    static let languages = [("en", "en_US"), ("pt-BR", "pt_BR"), ("es", "es_ES")]

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MOBCLEAN_SCREENSHOTS"] == "1",
                          "screenshots run only from scripts/screenshots.sh")
    }

    @MainActor
    private func launch(language: String, locale: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["MOBCLEAN_FIXTURES"] = AppHarness.fixturesRoot.appendingPathComponent("standard").path
        app.launchEnvironment["MOBCLEAN_FIXTURE_DELAY_MS"] = "0"
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES",
                                "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launch()
        return app
    }

    @MainActor
    private func keep(_ shot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testScreenshots() {
        for (language, locale) in Self.languages {
            let app = launch(language: language, locale: locale)
            let window = app.windows.firstMatch
            app.descendants(matching: .any)["sidebar.overview"].waitToAppear(timeout: 20).click()
            keep(window.screenshot(), "\(language)-1-overview")

            app.descendants(matching: .any)["sidebar.worktrees"].waitToAppear().click()
            app.descendants(matching: .any)["row.wt-watch-page-drag-minimize"].waitToAppear()
            keep(window.screenshot(), "\(language)-2-worktrees")

            app.statusItems.firstMatch.waitToAppear().click()
            let panel = app.descendants(matching: .any)["menubar.scanComplete"].waitToAppear()
            keep(panel.screenshot(), "\(language)-3-menu-bar")
            app.terminate()
        }
    }
}
