import Foundation
import Testing
@testable import MobcleanKit

/// AppLocale is global: these tests run one at a time and put it back.
@Suite("Localization", .serialized)
struct LocalizationTests {
    func with<T>(_ id: String, _ body: () -> T) -> T {
        let before = AppLocale.current
        AppLocale.current = Locale(identifier: id)
        defer { AppLocale.current = before }
        return body()
    }

    @Test func kitStringsFollowTheAppLanguage() {
        #expect(with("pt-BR") { ScannerError.cliNotFound.errorDescription } == "A ferramenta de linha de comando mobclean não foi encontrada.")
        #expect(with("es") { ScannerError.cliNotFound.errorDescription } == "No se encontró la herramienta de línea de comandos mobclean.")
        #expect(with("en") { ScannerError.cliNotFound.errorDescription } == "The mobclean command-line tool was not found.")
        #expect(with("es") { ScannerError.failed(status: 3, message: "").errorDescription } == "mobclean terminó con el estado 3.")
        #expect(with("pt-BR") { TerminalCommandError.shadowed("/x").errorDescription } == "/x é outro mobclean, e o Terminal ainda o rodaria primeiro.")
    }

    @Test func sizesFollowTheAppLanguage() {
        #expect(with("pt-BR") { ByteFormat.string(2_100_000_000) } == "2,1 GB")
        #expect(with("en") { ByteFormat.string(2_100_000_000) } == "2.1 GB")
    }

    @MainActor
    @Test func choosingALanguageSetsIt() {
        let before = AppLocale.current
        defer { AppLocale.current = before }
        let p = Preferences(defaults: freshDefaults())
        p.language = .spanish
        #expect(AppLocale.current.identifier == "es")
        #expect(AppLocale.locale(for: .portuguese).identifier == "pt-BR")
        #expect(!AppLocale.locale(for: .system).identifier.isEmpty)
    }
}
