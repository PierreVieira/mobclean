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

    /// A name before the count: the plural still follows the count.
    @Test func aNameFirst() {
        #expect(text("en") { appString("\("mac-app") has \(1) unpushed commits.") } == "mac-app has 1 unpushed commit.")
        #expect(text("en") { appString("\("mac-app") has \(2) unpushed commits.") } == "mac-app has 2 unpushed commits.")
        #expect(text("pt-BR") { appString("PR \("#4") merged, but \(1) commits were made after it") } == "PR #4 mesclado, mas 1 commit foi feito depois")
        #expect(text("es") { appString("On \("main"), with \(2) files you hadn’t committed, just as they were.") } == "En main, con 2 archivos sin commit, tal como estaban.")
    }

    /// Portuguese counts 0 as "one"; mobclean says "0 itens", like English and Spanish.
    @Test func zeroIsPlural() {
        #expect(text("pt-BR") { appString("\(0) items") } == "0 itens")
        #expect(text("pt-BR") { appString("\(1) items") } == "1 item")
    }

    /// Participles agree with how many were done: "1 de 3 removido", "2 de 3 removidos".
    @Test func participles() {
        #expect(text("pt-BR") { appString("\(1) of \(1) removed") } == "1 de 1 removido")
        #expect(text("pt-BR") { appString("\(2) of \(3) removed") } == "2 de 3 removidos")
        #expect(text("es") { appString("\(1) of \(4) done · \("1 GB") of \("4 GB")") } == "1 de 4 listo · 1 GB de 4 GB")
    }

    /// Two counts in one string: the plural follows the one the noun belongs to.
    @Test func theRightCountDecides() {
        #expect(text("en") { appString("Removed \(1) of \(1) items · freed \("2 GB")") } == "Removed 1 of 1 item · freed 2 GB")
        #expect(text("en") { appString("Removed \(1) of \(4) items · freed \("2 GB")") } == "Removed 1 of 4 items · freed 2 GB")
        #expect(text("pt-BR") { appString("Removed \(2) of \(1) items · freed \("2 GB")") } == "Removidos 2 de 1 item · 2 GB liberados")
        #expect(text("pt-BR") { appString("\(1) safe to remove, \(2) to check") } == "1 seguro para remover, 2 para conferir")
        #expect(text("es") { appString("\(3) safe to remove, \(1) to check") } == "3 seguros para quitar, 1 para revisar")
    }

    @Test func branches() {
        #expect(text("en") { appString("\(1) local branches in \(2) repositories") } == "1 local branch in 2 repositories")
        #expect(text("pt-BR") { appString("\(11) local branches in \(1) repositories") } == "11 branches locais em 1 repositório")
        #expect(text("es") { appString("\(1) finished, \(7) for review") } == "1 terminada, 7 para revisar")
        #expect(text("en") { appString("\(0) of \(1) branches deleted") } == "0 of 1 branch deleted")
        #expect(text("pt-BR") { appString("\(2) for your review and \(1) kept.") } == "2 para sua revisão e 1 mantido.")
        #expect(text("pt-BR") { appString("Delete \(1) branches?") } == "Apagar 1 branch?")
        #expect(text("en") { appString("\("x") has \(1) commits that exist only on this Mac.") } == "x has 1 commit that exists only on this Mac.")
        #expect(text("es") { appString("Show the \(3) kept branches") } == "Mostrar las 3 ramas conservadas")
    }

    @Test func agents() {
        #expect(text("en") { appString("\("Codex") wants to remove \(1) items") } == "Codex wants to remove 1 item")
        #expect(text("pt-BR") { appString("\("Codex") wants to remove \(3) items") } == "O Codex quer remover 3 itens")
        #expect(text("es") { appString("Freed \("2 GB"), \(1) items kept") } == "2 GB liberados, 1 elemento conservado")
        #expect(text("pt-BR") { appString("\(1) of \(4) done") } == "1 de 4 feito")
        #expect(text("en") { appString("Removed \(0) of \(1) items") } == "Removed 0 of 1 item")
        #expect(text("es") { appString("\(2) requests are waiting for you") } == "2 solicitudes te están esperando")
        #expect(text("en") { appString("\("Codex") removed \(1) items without asking, as you chose in Settings.") } == "Codex removed 1 item without asking, as you chose in Settings.")
        #expect(text("es") { appString("\("Codex") asked · you approved \(4) of \(5)") } == "Codex lo pidió · aprobaste 4 de 5")
        // A name with markup or a format in it stays as it is.
        #expect(text("pt-BR") { appString("\("**a** %@ %lld") changed after you approved it.") } == "**a** %@ %lld mudou depois que você aprovou.")
    }
}
