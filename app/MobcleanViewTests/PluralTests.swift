import MobcleanKit
import Testing
@testable import mobclean

/// Counted strings agree with their count in every language: "1 problem", "3 problems".
@Suite("Plurals")
struct PluralTests {
    func text(_ language: String, _ value: () -> String) -> String {
        AppLocale.$override.withValue(language) { value() }
    }

    @Test func oneAndMany() {
        let cases: [(String, Int, String)] = [
            ("en", 1, "The scan finished, with 1 problem"),
            ("en", 3, "The scan finished, with 3 problems"),
            ("pt-BR", 1, "A análise terminou, com 1 problema"),
            ("pt-BR", 3, "A análise terminou, com 3 problemas"),
            ("es", 1, "El análisis terminó, con 1 problema"),
            ("es", 3, "El análisis terminó, con 3 problemas"),
        ]
        for (language, count, expected) in cases {
            #expect(text(language) { appString("The scan finished, with \(count) problems") } == expected)
        }
        #expect(text("en") { appString("Remove \(1) items?") } == "Remove 1 item?")
        #expect(text("es") { appString("Remove \(2) items?") } == "¿Quitar 2 elementos?")
    }

    /// Two counts in one string: the plural follows the one the noun belongs to.
    @Test func theRightCountDecides() {
        #expect(text("en") { appString("Removed \(1) of \(1) items · freed \("2 GB")") } == "Removed 1 of 1 item · freed 2 GB")
        #expect(text("en") { appString("Removed \(1) of \(4) items · freed \("2 GB")") } == "Removed 1 of 4 items · freed 2 GB")
        #expect(text("pt-BR") { appString("Removed \(2) of \(1) items · freed \("2 GB")") } == "Removidos 2 de 1 item · 2 GB liberados")
        #expect(text("pt-BR") { appString("\(1) safe to remove, \(2) to check") } == "1 seguro para remover, 2 para conferir")
        #expect(text("es") { appString("\(3) safe to remove, \(1) to check") } == "3 seguros para quitar, 1 para revisar")
    }
}
