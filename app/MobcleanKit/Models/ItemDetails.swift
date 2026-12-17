import Foundation

/// The facts behind an item's verdict: `details` of `scan --json`. Every field is
/// optional; a field the app can't read is left out, never fatal.
public struct ItemDetails: Hashable, Sendable {
    public struct PullRequest: Hashable, Sendable {
        public var number: Int
        public var url: URL?
        /// `OPEN`, `MERGED` or `CLOSED`.
        public var state: String?
        public var mergedAt: Date?
    }

    public var pr: PullRequest?
    public var branch: String?
    public var commitsAhead: Int?
    public var unpushed: Int?
    public var uncommitted: Int?
    public var commitsAfterMerge: Int?
    public var lastActive: Date?
    public var lastUsed: Date?
    public var version: String?
    public var project: String?
    /// Ids of the other items of the same task.
    public var linked: [String]

    public init(_ raw: [String: JSONValue]?) {
        let raw = raw ?? [:]
        func int(_ key: String) -> Int? {
            if case .number(let n)? = raw[key] { return Int(n) }
            return nil
        }
        func string(_ key: String) -> String? {
            if case .string(let s)? = raw[key], !s.isEmpty { return s }
            return nil
        }
        func date(_ key: String) -> Date? { string(key).flatMap(JSONCoding.parseDate) }

        if case .object(let o)? = raw["pr"], case .number(let n)? = o["number"] {
            var url: URL?
            if case .string(let s)? = o["url"] { url = URL(string: s) }
            var state: String?
            if case .string(let s)? = o["state"] { state = s.uppercased() }
            var merged: Date?
            if case .string(let s)? = o["merged_at"] { merged = JSONCoding.parseDate(s) }
            pr = PullRequest(number: Int(n), url: url, state: state, mergedAt: merged)
        }
        branch = string("branch")
        commitsAhead = int("commits_ahead")
        unpushed = int("unpushed")
        uncommitted = int("uncommitted")
        commitsAfterMerge = int("commits_after_merge")
        lastActive = date("last_active")
        lastUsed = date("last_used")
        version = string("version")
        project = string("project")
        if case .array(let a)? = raw["linked"] {
            linked = a.compactMap { if case .string(let s) = $0 { s } else { nil } }
        } else {
            linked = []
        }
    }
}

extension Item {
    public var facts: ItemDetails { ItemDetails(details) }

    /// Removing it may lose work: commits on no remote, or uncommitted changes.
    /// mobclean saves uncommitted work to refs/mobclean first; commits stay on the
    /// branch, which is kept.
    public var unsavedWork: (unpushed: Int, uncommitted: Int)? {
        let f = facts
        let unpushed = f.commitsAfterMerge ?? (f.pr?.state == "MERGED" ? 0 : (f.unpushed ?? 0))
        let uncommitted = f.uncommitted ?? 0
        return unpushed > 0 || uncommitted > 0 ? (unpushed, uncommitted) : nil
    }

    /// The backup ref clean saves a worktree's uncommitted work to.
    public var backupRefName: String { "refs/mobclean/\(name)" }

    /// A worktree whose PR merged: its branch goes with it.
    public var deletesMergedBranch: Bool {
        section == .worktrees && reasonCode == "pr_merged"
    }
}
