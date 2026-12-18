import Foundation
import Testing
@testable import MobcleanKit

/// The language is set per test task (AppLocale.override), so tests running side by
/// side never see each other's.
@Suite("Localization")
struct LocalizationTests {
    @Test func kitStringsFollowTheAppLanguage() {
        AppLocale.$override.withValue("pt-BR") {
            #expect(ScannerError.cliNotFound.errorDescription == "A ferramenta de linha de comando mobclean não foi encontrada.")
            #expect(TerminalCommandError.shadowed("/x").errorDescription == "/x é outro mobclean, e o Terminal ainda o rodaria primeiro.")
        }
        AppLocale.$override.withValue("es") {
            #expect(ScannerError.cliNotFound.errorDescription == "No se encontró la herramienta de línea de comandos mobclean.")
            #expect(ScannerError.failed(status: 3, message: "").errorDescription == "mobclean terminó con el estado 3.")
        }
        AppLocale.$override.withValue("en") {
            #expect(ScannerError.cliNotFound.errorDescription == "The mobclean command-line tool was not found.")
            #expect(AppLocale.language == "en")
        }
    }

    @Test func systemLanguageComesFromTheSystemsList() {
        #expect(AppLocale.resolve(.system, systemLanguages: ["pt-BR", "en"]) == "pt-BR")
        #expect(AppLocale.resolve(.system, systemLanguages: ["es-MX", "en"]) == "es")
        #expect(AppLocale.resolve(.system, systemLanguages: ["de-DE"]) == "en")
        #expect(AppLocale.resolve(.spanish) == "es")
        #expect(!AppLocale.resolve(.system).isEmpty)
    }

    @Test func theRegionStaysTheUsers() {
        let l = AppLocale.locale(language: "pt-BR")
        #expect(l.language.languageCode?.identifier == "pt")
        #expect(l.region == Locale.current.region)
        #expect(AppLocale.locale(for: .english).language.languageCode?.identifier == "en")
    }

    @MainActor
    @Test func choosingALanguageIsTold() {
        let p = Preferences(defaults: freshDefaults())
        let told = Collector<AppLanguage>()
        p.onLanguageChange = { told.add($0) }
        p.language = .spanish
        #expect(told.values == [.spanish])
    }
}
