import Foundation

/// Something the scan could not read (docs/cli-json.md, "problems"). The scan still
/// ran; the items of the categories it names may be missing or decided with less to go on.
/// Two problems can say the same thing: list them by position, not by content.
public struct ScanProblem: Codable, Hashable, Sendable {
    /// A stable code, such as `fetch_timeout` or `simctl_failed`.
    public var code: String
    /// English, for people.
    public var message: String
    /// The categories it affects, as the scan names them.
    public var categories: [String]
    /// The repository, for a per-repository problem.
    public var path: String?

    public init(code: String, message: String, categories: [String] = [], path: String? = nil) {
        self.code = code
        self.message = message
        self.categories = categories
        self.path = path
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        categories = (try? c.decodeIfPresent([String].self, forKey: .categories)) ?? []
        path = try c.decodeIfPresent(String.self, forKey: .path)
    }

    /// What it means for the results.
    public enum Impact: Hashable, Sendable {
        /// Items of its categories are missing: they were not checked.
        case notChecked
        /// Items were decided with less to go on, so more of them wait for review.
        case moreToReview
    }

    public var impact: Impact { ["simctl_failed", "branches_failed", "worktrees_failed"].contains(code) ? .notChecked : .moreToReview }

    /// What "Ignore" remembers it by: the same problem in the same repository comes
    /// back with every scan, its message not always word for word.
    public var ignoreKey: String { code + "|" + (path ?? "") }

    /// Only a known kind of problem that leaves more to review can be ignored: one
    /// that leaves a category unchecked must keep saying so, and one with no code
    /// can't be told from the next.
    public var canBeIgnored: Bool { impact == .moreToReview && !code.isEmpty }

    /// The sidebar sections it affects.
    public var sections: [SidebarSection] {
        var out: [SidebarSection] = []
        for c in categories {
            let s = SidebarSection(category: c)
            if !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// A command that fixes it, for the user to copy.
    public var command: String? {
        switch code {
        case "simctl_failed": "sudo xcodebuild -license accept"
        case "gh_missing": "brew install gh"
        case "gh_unavailable": "gh auth login"
        default: nil
        }
    }
}

/// What a scan found.
public struct ScanReport: Hashable, Sendable {
    public var items: [Item] { didSet { index() } }
    public var problems: [ScanProblem]
    public var finishedAt: Date
    /// What the CLI wrote on standard error while scanning, for "Export Scan Log".
    public var log: String = ""
    /// Items per section, sorted for showing: grouped once per report, not per render.
    private var bySection: [SidebarSection: [Item]] = [:]
    /// The branches' figures, worked out with them.
    public private(set) var branches = BranchSummary([])

    public init(items: [Item], problems: [ScanProblem] = [], finishedAt: Date = .now) {
        self.items = items
        self.problems = problems
        self.finishedAt = finishedAt
        index()
    }

    private mutating func index() {
        bySection = Dictionary(grouping: items, by: \.section).mapValues { list in
            // Branches have no size: the ones committed to last come first.
            func newest(_ i: Item) -> TimeInterval { -(i.facts.headDate?.timeIntervalSince1970 ?? 0) }
            return list.sorted { ($0.verdict, -$0.bytes, newest($0), $0.name) < ($1.verdict, -$1.bytes, newest($1), $1.name) }
        }
        branches = BranchSummary(bySection[.branches] ?? [])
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

    /// Nothing to clean: no REMOVE and no REVIEW items. Branches don't count, since they take
    /// no space, nor do the caches in use day to day: a Mac in use always has some.
    public var isClean: Bool { !items.contains { $0.verdict != .keep && !$0.isBranch && !$0.byIDOnly } }
}

/// One element of a list that is dropped, not fatal, when it can't be decoded.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
