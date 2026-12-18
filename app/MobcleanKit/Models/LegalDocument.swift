import Foundation

/// The legal texts, by the name the CLI and the site give them.
public enum LegalText: String, CaseIterable, Hashable, Sendable, Codable, Identifiable {
    case privacy, terms

    public var id: String { rawValue }
}

/// A legal text as `mobclean privacy --json` and `mobclean terms --json` print it
/// (docs/cli-json.md). The CLI reads the Markdown; the app only draws its blocks.
public struct LegalDocument: Hashable, Sendable, Decodable {
    public enum Source: String, Hashable, Sendable, Decodable {
        /// mobclean.app answered now; the last text it answered with; the copy in this release.
        case site, saved, release
    }

    public struct Block: Hashable, Sendable, Decodable {
        public enum Kind: String, Hashable, Sendable, Decodable {
            case section, paragraph, list, callout
        }

        public var type: Kind
        /// A section's name in links.
        public var anchor: String?
        /// A section's or a callout's.
        public var title: [Span]?
        /// A paragraph, or the one a callout holds.
        public var content: [Span]?
        /// A list's, or those of the list a callout holds.
        public var items: [[Span]]?
    }

    /// A run of text in one style.
    public struct Span: Hashable, Sendable, Decodable {
        public var text: String
        public var bold: Bool?
        public var code: Bool?
        /// An address, or another legal text: `/terms#license`.
        public var link: String?
    }

    public var text: LegalText
    public var language: String
    public var source: Source
    public var title: String
    /// The day it last changed, YYYY-MM-DD.
    public var updated: String
    public var blocks: [Block]

    /// The day it last changed, written out ("18 de dezembro de 2026").
    public func updatedDate(locale: Locale = AppLocale.current) -> String {
        guard let day = try? Date(updated, strategy: .iso8601.year().month().day()) else { return updated }
        var style = Date.FormatStyle(date: .long, time: .omitted, locale: locale)
        style.timeZone = .gmt
        return day.formatted(style)
    }
}

/// A place in a legal text, as its links name it.
public struct LegalLink: Hashable, Sendable {
    /// Where links between the texts point, and what a copied one holds.
    static let site = URL(string: "https://mobclean.app")!

    public var text: LegalText
    public var anchor: String?

    /// Nil for an address outside the legal texts.
    public init?(_ url: URL) {
        guard url.scheme == "https", url.host() == Self.site.host(), let text = LegalText(rawValue: String(url.path().dropFirst())) else {
            return nil
        }
        self.text = text
        anchor = url.fragment()
    }

    /// The whole address of a span's link.
    public static func url(_ link: String) -> URL? { URL(string: link, relativeTo: site)?.absoluteURL }
}
