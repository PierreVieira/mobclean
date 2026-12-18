import XCTest

/// The app in Portuguese and Spanish, and a language change that shows at once.
final class LocalizationTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    func testPortugueseThenSpanishWithoutRestart() {
        let app = AppHarness.launch(fixture: "standard", extraEnvironment: ["MOBCLEAN_LANGUAGE": "pt-BR"])
        defer { app.terminate() }
        el(app, "overview.clean").waitToAppear(timeout: 30)
        XCTAssertTrue(app.shows("Visão geral"))
        XCTAssertTrue(app.shows("Limpar tudo que é seguro"))
        app.typeKey(",", modifierFlags: .command)
        app.toolbars.buttons["Geral"].waitToAppear().click()
        let picker = el(app, "settings.language")
        picker.waitToAppear().click()
        app.menuItems["Español"].waitToAppear().click()
        XCTAssertTrue(app.toolbars.buttons["Proyectos"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.shows("Resumen"))
        XCTAssertTrue(app.shows("Limpiar todo lo seguro"))
    }
}
