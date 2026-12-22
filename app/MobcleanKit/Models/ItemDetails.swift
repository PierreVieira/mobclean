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
    /// A branch's repository, and its last commit: the whole hash, and when it was made.
    public var repo: String?
    public var head: String?
    public var headDate: Date?
    /// A branch's commits that exist only on this Mac.
    public var onlyLocal: Int?
    /// Whether GitHub still has a branch of this name; nil when there is no remote.
    public var onRemote: Bool?
    /// A worktree's branch goes with it. Missing: the command didn't say.
    public var deletesBranch: Bool?
    /// The worktree that has the branch checked out.
    public var worktree: String?
    /// Ids of the other items of the same task.
    public var linked: [String]

    public init(_ raw: [String: JSONValue]?) {
        let raw = raw ?? [:]
        func int(_ key: String) -> Int? {
            if case .number(let n)? = raw[key] { return Int(exactly: n) }
            return nil
        }
        func string(_ key: String) -> String? {
            if case .string(let s)? = raw[key], !s.isEmpty { return s }
            return nil
        }
        func date(_ key: String) -> Date? { string(key).flatMap(JSONCoding.parseDate) }

        if case .object(let o)? = raw["pr"], case .number(let d)? = o["number"], let n = Int(exactly: d) {
            var url: URL?
            if case .string(let s)? = o["url"] { url = URL(string: s) }
            var state: String?
            if case .string(let s)? = o["state"] { state = s.uppercased() }
            var merged: Date?
            if case .string(let s)? = o["merged_at"] { merged = JSONCoding.parseDate(s) }
            pr = PullRequest(number: n, url: url, state: state, mergedAt: merged)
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
        repo = string("repo")
        head = string("head")
        headDate = date("head_date")
        onlyLocal = int("only_local")
        if case .bool(let b)? = raw["on_remote"] { onRemote = b }
        if case .bool(let b)? = raw["deletes_branch"] { deletesBranch = b }
        worktree = string("worktree")
        if case .array(let a)? = raw["linked"] {
            linked = a.compactMap { if case .string(let s) = $0 { s } else { nil } }
        } else {
            linked = []
        }
    }
}

extension Item {

    /// Removing it may lose work: commits on no remote, or uncommitted changes.
    /// mobclean saves uncommitted work to refs/mobclean first; commits stay on the
    /// branch, which is kept.
    public var unsavedWork: (unpushed: Int, uncommitted: Int)? {
        guard !isBranch else { return nil }
        let f = facts
        let unpushed = f.commitsAfterMerge ?? (f.pr?.state == "MERGED" ? 0 : (f.unpushed ?? 0))
        let uncommitted = f.uncommitted ?? 0
        return unpushed > 0 || uncommitted > 0 ? (unpushed, uncommitted) : nil
    }

    /// A local branch with no worktree: it takes no space, and goes only by its own delete.
    public var isBranch: Bool { SidebarSection.isBranch(category) }

    /// What `clean --id` gets. A branch is named with the commit the user saw, so one
    /// that got another since the scan is kept.
    public var cleanID: String {
        guard isBranch, let head = facts.head else { return id }
        return id + "@" + head
    }

    /// A branch's commits that exist nowhere else.
    public var onlyLocalCommits: Int { isBranch ? facts.onlyLocal ?? 0 : 0 }

    /// The folder name of a branch's repository.
    public var repositoryName: String { ((facts.repo ?? path) as NSString).lastPathComponent }

    /// Clean deletes the worktree's branch with it: a REMOVE one, unless the branch is one
    /// that lives on (the default one, develop, a release branch), as the command says.
    public var deletesBranch: Bool {
        guard category == "Git worktrees", verdict == .remove, facts.branch != nil else { return false }
        // A report from before the command said it: every REMOVE worktree took its branch.
        return facts.deletesBranch ?? true
    }
}
