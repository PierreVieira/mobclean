import Foundation
import Observation

/// The window with the privacy policy and the terms. Nothing is read, and mobclean.app is
/// not asked, until the window shows a text: the privacy policy promises that.
@MainActor
@Observable
public final class LegalModel {
    /// A section a link asked for. Each request is new, so the same link scrolls again.
    public struct Focus: Equatable {
        let id = UUID()
        public var text: LegalText
        public var anchor: String?
    }

    private struct Loaded {
        var document: LegalDocument
        var isCopy = false
    }

    /// The text the window shows.
    public var text: LegalText = .privacy {
        didSet { if text != oldValue { focus = nil } }
    }
    /// What was read since the app opened, so going back to a text shows it at once.
    private var loaded: [LegalText: Loaded] = [:]
    public var document: LegalDocument? { loaded[text]?.document }
    /// mobclean.app didn't answer: the text is the copy on this Mac.
    public var isCopy: Bool { loaded[text]?.isCopy ?? false }
    /// Why there is no text at all, not even the copy in the app.
    public private(set) var error: String?
    public private(set) var focus: Focus?

    private let scanner: any ScannerClient

    public init(scanner: any ScannerClient) { self.scanner = scanner }

    /// Shows a text from its start, wherever the last link went.
    public func open(_ text: LegalText) {
        self.text = text
        focus = nil
    }

    /// Shows the copy on this Mac at once, then the site's current text.
    public func load() async {
        let text = text, language = AppLocale.language
        if loaded[text]?.document.language != language { loaded[text] = nil }
        error = nil
        if loaded[text] == nil, let copy = try? await scanner.legal(text, language: language, offline: true) {
            guard isCurrent(text) else { return }
            loaded[text] = Loaded(document: copy)
        }
        guard isCurrent(text) else { return }
        do {
            let current = try await scanner.legal(text, language: language, offline: false)
            guard isCurrent(text) else { return }
            loaded[text] = Loaded(document: current, isCopy: current.source != .site)
        } catch {
            guard isCurrent(text) else { return }
            if loaded[text] == nil { self.error = error.localizedDescription } else { loaded[text]?.isCopy = true }
        }
    }

    /// False once the user went to the other text, or closed the window.
    private func isCurrent(_ text: LegalText) -> Bool { !Task.isCancelled && text == self.text }

    /// Follows a link of the text. False for one that leaves the app.
    public func follow(_ url: URL) -> Bool {
        guard let link = LegalLink(url) else { return false }
        text = link.text
        focus = Focus(text: link.text, anchor: link.anchor)
        return true
    }
}
