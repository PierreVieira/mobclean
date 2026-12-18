import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite("Privacy policy and terms")
struct LegalTests {
    private func document(_ source: LegalDocument.Source, _ title: String = "A") -> LegalDocument {
        LegalDocument(text: .privacy, language: "en", source: source, title: title, updated: "2026-12-18", blocks: [])
    }

    @Test func theCLIIsAskedForTheTextAndItsJSONIsRead() async throws {
        let runner = FakeRunner(stdout: String(decoding: try Fixtures.data("standard", "privacy.json"), as: UTF8.self))
        let scanner = CLIScanner(locator: .fake, runner: runner)
        let d = try await scanner.legal(.privacy, language: "pt-BR", offline: true)
        _ = try await scanner.legal(.terms, language: "es", offline: false)
        #expect(runner.calls.map(\.arguments) == [["privacy", "--json", "--lang", "pt-BR", "--offline"], ["terms", "--json", "--lang", "es"]])
        #expect(d.blocks.map(\.type) == [.callout, .section, .paragraph])
        #expect(d.blocks[0].items?.first?[1] == .init(text: "your Mac", bold: true))
        #expect(d.blocks[1].anchor == "who")
        #expect(d.blocks[2].content?[3].link == "/terms#license")
    }

    @Test func aFailureOrUnreadableOutputIsAnError() async {
        let failed = CLIScanner(locator: .fake, runner: FakeRunner(status: 2, stdout: #"{"error":"no text"}"#))
        await #expect(throws: ScannerError.failed(status: 2, message: "no text")) { try await failed.legal(.terms, language: "x", offline: false) }
        let odd = CLIScanner(locator: .fake, runner: FakeRunner(stdout: "{}"))
        await #expect(throws: ScannerError.self) { try await odd.legal(.terms, language: "en", offline: false) }
        let none = FixtureScanner(directory: Fixtures.url("empty"))
        await #expect(throws: ScannerError.self) { try await none.legal(.terms, language: "en", offline: false) }
    }

    @Test func nothingIsAskedUntilTheWindowLoadsAText() async {
        let stub = StubScanner()
        await stub.set(legalCopy: document(.release), legalSite: document(.site, "B"))
        let model = LegalModel(scanner: stub)
        model.text = .terms
        #expect(await stub.legalCalls.isEmpty)
        await AppLocale.$override.withValue("es") { await model.load() }
        #expect(await stub.legalCalls == ["terms es offline", "terms es site"])
        #expect(model.document?.title == "B")
        #expect(!model.isCopy && model.error == nil)
    }

    @Test func offlineTheCopyStaysAndSaysSo() async {
        let stub = StubScanner()
        let model = LegalModel(scanner: stub)
        await stub.set(legalCopy: document(.release), legalSite: document(.saved))
        await model.load()
        #expect(model.isCopy && model.document?.source == .saved)
        await stub.set(legalCopy: document(.release), legalSite: nil)
        await model.load()
        #expect(model.isCopy && model.document?.source == .saved, "the text on screen stays")
        let another = LegalModel(scanner: stub)
        await another.load()
        #expect(another.isCopy && another.document?.source == .release && another.error == nil)
    }

    @Test func withNoTextAtAllThereIsAnErrorThenARetry() async {
        let stub = StubScanner()
        let model = LegalModel(scanner: stub)
        await model.load()
        #expect(model.document == nil && model.error != nil)
        await stub.set(legalCopy: nil, legalSite: document(.site))
        await model.load()
        #expect(model.document != nil && model.error == nil && !model.isCopy)
    }

    @Test func goingBackToATextShowsItAtOnceAndOnlyAsksTheSite() async {
        let stub = StubScanner()
        await stub.set(legalCopy: document(.release), legalSite: document(.site))
        let model = LegalModel(scanner: stub)
        await model.load()
        model.text = .terms
        #expect(model.document == nil)
        await model.load()
        model.text = .privacy
        #expect(model.document?.text == .privacy)
        await model.load()
        #expect(await stub.legalCalls == ["privacy en offline", "privacy en site", "terms en offline", "terms en site", "privacy en site"])
        await AppLocale.$override.withValue("es") { await model.load() }
        #expect(model.document?.language == "es")
    }

    @Test func openingATextForgetsTheLastLink() throws {
        let model = LegalModel(scanner: StubScanner())
        #expect(model.follow(try #require(LegalLink.url("/terms#license"))))
        #expect(model.focus?.text == .terms)
        model.open(.terms)
        #expect(model.text == .terms && model.focus == nil)
    }

    @Test func linksBetweenTheTextsStayInTheApp() throws {
        let model = LegalModel(scanner: StubScanner())
        #expect(model.follow(try #require(LegalLink.url("/terms#license"))))
        #expect(model.text == .terms && model.focus?.anchor == "license")
        let first = model.focus
        #expect(model.follow(try #require(LegalLink.url("/terms#license"))))
        #expect(model.focus != first)
        #expect(model.follow(try #require(LegalLink.url("/privacy"))))
        #expect(model.text == .privacy && model.focus != nil && model.focus?.anchor == nil)
        model.text = .terms
        #expect(model.focus == nil)
        for outside in ["https://github.com/privacy", "https://mobclean.app/download", "mailto:a@mobclean.app", "http://mobclean.app/terms"] {
            #expect(!model.follow(try #require(LegalLink.url(outside))))
        }
        #expect(model.text == .terms)
    }

    @Test func theDateIsWrittenOut() {
        let d = document(.site)
        #expect(d.updatedDate(locale: Locale(identifier: "pt-BR")) == "18 de dezembro de 2026")
        #expect(d.updatedDate(locale: Locale(identifier: "en_US")) == "December 18, 2026")
        var odd = d
        odd.updated = "soon"
        #expect(odd.updatedDate() == "soon")
    }
}
