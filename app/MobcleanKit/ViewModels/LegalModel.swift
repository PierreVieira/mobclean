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
        public var anchor: String?
    }

    /// The text the window shows.
    public var text: LegalText = .privacy {
        didSet { if text != oldValue { focus = nil } }
    }
    public private(set) var document: LegalDocument?
    /// Why there is no text at all, not even the copy in the app.
    public private(set) var error: String?
    /// mobclean.app didn't answer: the text is the copy on this Mac.
    public private(set) var isCopy = false
    public private(set) var focus: Focus?

    private let scanner: any ScannerClient

    public init(scanner: any ScannerClient) { self.scanner = scanner }

    /// Shows the copy on this Mac at once, then the site's current text.
    public func load() async {
        let text = text, language = AppLocale.language
        if document?.text != text || document?.language != language { document = nil }
        error = nil
        isCopy = false
        for offline in [true, false] {
            let answer: Result<LegalDocument, any Error>
            do {
                answer = .success(try await scanner.legal(text, language: language, offline: offline))
            } catch {
                answer = .failure(error)
            }
            // The user went to the other text meanwhile, or closed the window.
            guard !Task.isCancelled, text == self.text else { return }
            switch answer {
            case .success(let found):
                document = found
                error = nil
                isCopy = !offline && found.source != .site
            case .failure(let failure):
                if document == nil { error = failure.localizedDescription } else { isCopy = !offline }
            }
        }
    }

    /// Follows a link of the text. False for one that leaves the app.
    public func follow(_ url: URL) -> Bool {
        guard let link = LegalLink(url) else { return false }
        text = link.text
        focus = Focus(anchor: link.anchor)
        return true
    }
}
