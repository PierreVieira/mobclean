import Foundation

/// Something the scan could not look at. The items it did find are still valid.
/// Two problems can say the same thing: list them by position, not by content.
public struct ScanProblem: Codable, Hashable, Sendable {
    /// A stable code, such as "gh_not_signed_in", when the CLI gives one.
    public var code: String?
    /// The folder or repository it was about.
    public var path: String?
    public var message: String
    /// What it means for the results: some items were not checked at all, or more
    /// items wait for review than would otherwise.
    public var impact: Impact
    /// The sidebar section it is about, when the CLI says.
    public var section: SidebarSection?
    /// A command that fixes it, for the user to run.
    public var command: String?

    public enum Impact: String, Hashable, Sendable {
        case notChecked = "not_checked"
        case moreToReview = "more_to_review"
    }

    public init(code: String? = nil, path: String? = nil, message: String, impact: Impact = .moreToReview,
                section: SidebarSection? = nil, command: String? = nil) {
        self.code = code
        self.path = path
        self.message = message
        self.impact = impact
        self.section = section
        self.command = command
    }

    enum CodingKeys: String, CodingKey { case code, path, message, error, impact, section, command }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        impact = (try? c.decodeIfPresent(String.self, forKey: .impact)).flatMap { $0.flatMap(Impact.init) } ?? .moreToReview
        section = (try? c.decodeIfPresent(String.self, forKey: .section)).flatMap { $0.flatMap(SidebarSection.init(rawValue:)) }
        command = try c.decodeIfPresent(String.self, forKey: .command)
        message = try c.decodeIfPresent(String.self, forKey: .message)
            ?? c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(code, forKey: .code)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encode(message, forKey: .message)
        try c.encode(impact.rawValue, forKey: .impact)
        try c.encodeIfPresent(section?.rawValue, forKey: .section)
        try c.encodeIfPresent(command, forKey: .command)
    }
}

/// What a scan found.
public struct ScanReport: Hashable, Sendable {
    public var items: [Item] { didSet { index() } }
    public var problems: [ScanProblem]
    public var finishedAt: Date
    /// Items per section, sorted for showing: grouped once per report, not per render.
    private var bySection: [SidebarSection: [Item]] = [:]

    public init(items: [Item], problems: [ScanProblem] = [], finishedAt: Date = .now) {
        self.items = items
        self.problems = problems
        self.finishedAt = finishedAt
        index()
    }

    private mutating func index() {
        bySection = Dictionary(grouping: items, by: \.section).mapValues { list in
            list.sorted { ($0.verdict, -$0.bytes, $0.name) < ($1.verdict, -$1.bytes, $1.name) }
        }
    }

    /// Decodes `scan --json`: an array of items (the documented contract), or an object
    /// with `items` and `problems`. An item that can't be read is left out rather than
    /// failing the whole scan.
    public static func decode(_ data: Data, finishedAt: Date = .now) throws -> ScanReport {
        let decoder = JSONDecoder()
        let first = data.first { !(" \t\r\n".utf8.contains($0)) }
        if first == UInt8(ascii: "[") {
            let items = try decoder.decode([Lenient<Item>].self, from: data).compactMap(\.value)
            return ScanReport(items: items, finishedAt: finishedAt)
        }
        struct Envelope: Decodable {
            var items: [Lenient<Item>]?
            var problems: [Lenient<ScanProblem>]?
        }
        let env = try decoder.decode(Envelope.self, from: data)
        return ScanReport(items: (env.items ?? []).compactMap(\.value),
                          problems: (env.problems ?? []).compactMap(\.value), finishedAt: finishedAt)
    }

    public func items(in section: SidebarSection) -> [Item] { bySection[section] ?? [] }

    /// What the REMOVE items free, and what the REVIEW items hold.
    public func totals(in section: SidebarSection? = nil) -> (remove: Int64, review: Int64) {
        let list = section.map { bySection[$0] ?? [] } ?? items
        var remove: Int64 = 0, review: Int64 = 0
        for item in list {
            switch item.verdict {
            case .remove: remove += item.bytes
            case .review: review += item.bytes
            case .keep: break
            }
        }
        return (remove, review)
    }

    /// Nothing to clean: no REMOVE and no REVIEW items.
    public var isClean: Bool { !items.contains { $0.verdict != .keep } }
}

/// One element of a list that is dropped, not fatal, when it can't be decoded.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
