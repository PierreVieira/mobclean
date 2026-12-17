import Foundation

/// Something the scan could not look at. The items it did find are still valid.
public struct ScanProblem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { [code, path, message].compactMap { $0 }.joined(separator: "|") }
    /// A stable code, such as "gh_not_signed_in", when the CLI gives one.
    public var code: String?
    /// The folder or repository it was about.
    public var path: String?
    public var message: String

    public init(code: String? = nil, path: String? = nil, message: String) {
        self.code = code
        self.path = path
        self.message = message
    }

    enum CodingKeys: String, CodingKey { case code, path, message, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        message = try c.decodeIfPresent(String.self, forKey: .message)
            ?? c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(code, forKey: .code)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encode(message, forKey: .message)
    }
}

/// What a scan found.
public struct ScanReport: Hashable, Sendable {
    public var items: [Item]
    public var problems: [ScanProblem]
    public var finishedAt: Date

    public init(items: [Item], problems: [ScanProblem] = [], finishedAt: Date = .now) {
        self.items = items
        self.problems = problems
        self.finishedAt = finishedAt
    }

    /// Decodes `scan --json`: an array of items (CLI 0.x), or an object with `items`
    /// and `problems` (the documented contract).
    public static func decode(_ data: Data, finishedAt: Date = .now) throws -> ScanReport {
        let decoder = JSONDecoder()
        if let items = try? decoder.decode([Item].self, from: data) {
            return ScanReport(items: items, finishedAt: finishedAt)
        }
        struct Envelope: Decodable {
            var items: [Item]?
            var problems: [ScanProblem]?
        }
        let env = try decoder.decode(Envelope.self, from: data)
        return ScanReport(items: env.items ?? [], problems: env.problems ?? [], finishedAt: finishedAt)
    }

    public func items(in section: SidebarSection) -> [Item] {
        items.filter { $0.section == section }
            .sorted { ($0.verdict, -$0.bytes, $0.name) < ($1.verdict, -$1.bytes, $1.name) }
    }

    /// What the REMOVE items free, and what the REVIEW items hold.
    public func totals(in section: SidebarSection? = nil) -> (remove: Int64, review: Int64) {
        let list = section.map { items(in: $0) } ?? items
        return (
            list.filter { $0.verdict == .remove }.reduce(0) { $0 + $1.bytes },
            list.filter { $0.verdict == .review }.reduce(0) { $0 + $1.bytes }
        )
    }

    /// Nothing to clean: no REMOVE and no REVIEW items.
    public var isClean: Bool { !items.contains { $0.verdict != .keep } }
}
