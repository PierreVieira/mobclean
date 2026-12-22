import Foundation

/// What an agent asked for: a removal, or something removed back. The agent sends ids only:
/// everything else here comes from the app's own scan, made after the request arrived, or
/// from the history.
public struct AgentRequest: Identifiable, Hashable, Sendable {
    public enum Purpose: String, Hashable, Sendable {
        case clean
        /// A worktree or a branch, with the work saved when it went.
        case restore
        /// An emulator or a simulator, empty.
        case recreate
    }

    public enum State: Hashable, Sendable {
        /// The app scans the items again. The user can already deny it.
        case checking
        /// The user has to decide: `AgentRequests.approve` or `deny`.
        case waiting
        /// The user approved, and the clean is running.
        case removing(CleanProgress)
        /// The clean ended, all of it done or not: see the summary. With `error` set, it
        /// broke halfway.
        case done(CleanSummary)
        // Nothing was removed in any of these.
        case denied
        case expired
        /// The user disconnected the agent.
        case canceled
        case refused(Refusal)
        /// The user approved, and the item is being restored or recreated.
        case restoring
        case broughtBack(BroughtBack)
        /// It couldn't be, and nothing changed.
        case notBroughtBack(NotBroughtBack)
        /// The scan could not run; why, in the user's language.
        case checkFailed(String)
    }

    public enum Refusal: String, Error, Hashable, Sendable {
        /// `unknownIDs` are in no item the scan lists.
        case unknownIDs = "unknown_ids"
        /// The scan keeps every item asked for.
        case nothingToRemove = "nothing_to_remove"
        /// The history has it, but not to restore, or not to recreate; or its saved copy is gone.
        case notRestorable = "not_restorable"
        /// It was brought back already.
        case alreadyBack = "already_back"
    }

    public struct NotBroughtBack: Error, Hashable, Sendable {
        public enum Reason: String, Hashable, Sendable {
            /// The history couldn't be read, so nothing was tried.
            case historyUnreadable = "scan_failed"
            /// The history doesn't have the removal any more, as the user saw it.
            case historyChanged = "history_changed"
            /// The CLI refused: something is in the way, or missing.
            case restoreFailed = "restore_failed"
            case recreateFailed = "recreate_failed"
        }

        public var reason: Reason
        /// In the CLI's words, or the app's.
        public var message: String
    }

    public let id: String
    /// Who asked: the connection set up in mobclean. Which program is using it can't be
    /// verified.
    public let agent: AgentConnection
    public let purpose: Purpose
    /// The items asked for, by id; the one to bring back, by its id in the history.
    public let ids: [String]
    public let receivedAt: Date
    public internal(set) var expiresAt: Date
    public internal(set) var state: State = .checking
    /// The removal to undo, once it was found in the history.
    public internal(set) var record: HistoryRecord?
    /// The step the check is on.
    public internal(set) var checkProgress: ScanProgress?
    /// What is being removed, or was, without asking: only safe items, and only while the
    /// user's setting lets them. The items it didn't get to are offered like the others.
    public internal(set) var withoutAsking: CleanSummary?
    /// `removing` is that removal, not one the user approved.
    public internal(set) var isWithoutAsking = false
    /// The user denied it meanwhile: nobody is asked about the rest.
    var isDenied = false
    /// Its agent was disconnected while it went without asking: it ends canceled, even if
    /// the agent is connected again by then.
    var isCanceled = false
    /// The items asked for as the app's scan found them, kept ones included, in the
    /// order they were asked for. Empty until the check ends.
    public internal(set) var items: [Item] = []
    /// The items the user ticked. REMOVE items arrive ticked; REVIEW ones never do.
    public internal(set) var ticked: Set<String> = []
    public internal(set) var unknownIDs: [String] = []
    /// What the scan could not read, the ones the user ignores elsewhere included.
    public internal(set) var problems: [ScanProblem] = []
    /// Over, and the user has seen how.
    public internal(set) var isDismissed = false

    /// The items the user can tick.
    public var offered: [Item] { items.filter { Self.canBeOffered($0) && !wentWithoutAsking($0.id) } }
    /// It was removed, or tried, without asking.
    public func wentWithoutAsking(_ item: String) -> Bool { withoutAsking?.outcomes[item] != nil }
    /// How many items it is still about, kept ones included.
    public var askedCount: Int { ids.count - (withoutAsking?.outcomes.count ?? 0) }
    /// Over, and the user was never asked.
    public var endedWithoutAsking: Bool {
        if case .done(let s) = state { s == withoutAsking } else { false }
    }
    /// Everything that was tried, without asking and approved. Nil before any of it ended.
    public var outcome: CleanSummary? {
        guard case .done(let approved) = state else { return withoutAsking }
        guard let first = withoutAsking, !endedWithoutAsking else { return approved }
        return first.followed(by: approved)
    }
    /// What can go without asking: safe items that no failed fetch may have left out of date.
    var goesWithoutAsking: [Item] { offered.filter { $0.verdict == .remove && !mayBeOutdated($0) } }
    /// Asked for, and never removed: in use, or still needed.
    public var kept: [Item] { items.filter { !Self.canBeOffered($0) } }
    /// What approving now removes.
    public var tickedItems: [Item] { offered.filter { ticked.contains($0.id) } }

    /// REMOVE items the user left ticked, and the REVIEW ones.
    public var safeItems: [Item] { tickedItems.filter { $0.verdict == .remove } }
    public var reviewItems: [Item] { offered.filter { $0.verdict == .review } }

    /// How many names the menu bar shows.
    static let maxNamed = 5
    /// What the menu bar can approve on its own, without the full list: only safe items it
    /// can name one by one, and none that a failed fetch may have left out of date. Empty
    /// otherwise: the user has to look at the list.
    public var quickItems: [Item] {
        let safe = safeItems
        return safe.count <= Self.maxNamed && !safe.contains(where: mayBeOutdated) ? safe : []
    }

    /// Minutes left to answer, rounded up.
    public func minutesLeft(at now: Date) -> Int { max(0, Int((expiresAt.timeIntervalSince(now) / 60).rounded(.up))) }

    /// It can still change.
    public var isOpen: Bool {
        switch state {
        case .checking, .waiting, .removing, .restoring: true
        default: false
        }
    }

    /// Repositories whose `git fetch` failed or took too long. Their items were decided
    /// from the last fetch: a branch can have commits this Mac doesn't know. Tell the user.
    public var fetchProblems: [ScanProblem] { problems.filter { ["fetch_failed", "fetch_timeout"].contains($0.code) } }

    /// This item may be out of date because of `fetchProblems`. A worktree doesn't say its
    /// repository, so any of them counts for it.
    public func mayBeOutdated(_ item: Item) -> Bool {
        fetchProblems.contains { p in
            p.categories.contains(item.category) && (item.facts.repo == nil || p.path == nil || item.facts.repo == p.path)
        }
    }

    /// Whether an approval can be stated for it: a kept item never goes, nor one without
    /// the reason the user would be approving.
    static func canBeOffered(_ item: Item) -> Bool { ApprovedItem(item) != nil }
}

/// Something restored or recreated for an agent.
public struct BroughtBack: Hashable, Sendable {
    public var name: String
    /// Its id in later scans.
    public var id: String
    public var path: String
    /// What a worktree is on, or the branch itself; nil for a device.
    public var branch: String?
    /// Files that came back changed or untracked.
    public var uncommitted = 0
    /// It is back, but something after it failed (recording it).
    public var warning: String?

    init(_ r: RestoreResult) {
        (name, id, path, branch, uncommitted, warning) = (r.name, r.id, r.path, r.branch, r.uncommitted, r.warning)
    }

    init(_ r: RecreateResult) { (name, id, path, warning) = (r.name, r.id, r.path, r.warning) }
}

/// One item, as the user saw it when approving: what `clean --id` is told, so that the
/// CLI skips the item when its decision is another one by then.
public struct ApprovedItem: Hashable, Sendable {
    public let id: String
    /// `ID[@COMMIT]=VERDICT:REASON_CODE` (docs/cli-json.md, "Stating what was approved").
    public let argument: String

    public init?(_ item: Item) {
        guard item.isSelectable, let code = item.reasonCode,
              code.range(of: "^[a-z0-9]+(_[a-z0-9]+)*\\z", options: .regularExpression) != nil else { return nil }
        id = item.id
        argument = "\(item.cleanID)=\(item.verdict.rawValue):\(code)"
    }
}

/// Whose request a clean answers, for the history.
public struct RequestAnswer: Hashable, Sendable {
    public let agent: String
    public let requestID: String
    /// How many items the user was asked about; nil when it goes without asking.
    public let asked: Int?

    public init(agent: String, requestID: String, asked: Int?) {
        self.agent = agent
        self.requestID = requestID
        self.asked = asked
    }

    var whose: [String] { ["--agent", agent, "--request", requestID] }
    /// What `clean` is told (docs/cli-json.md, "Answering a request").
    var flags: [String] {
        whose + (asked.map { ["--asked", String($0)] } ?? ["--without-asking"])
    }
}

/// A request that removed nothing, for the history.
public struct RequestRecord: Codable, Hashable, Sendable {
    public var event: HistoryRecord.Event
    public var id: String
    public var agent: String
    /// `restore` or `recreate`; nil when it asked to remove.
    public var action: String?
    public var items: [RequestedItem]
}

/// An item of a denied or expired request, as the app's scan had it. Only `id` is set
/// when the request ended before the scan did.
public struct RequestedItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var category: String?
    public var name: String?
    public var path: String?
    public var bytes: Int64?
    public var verdict: Verdict?
    public var reasonCode: String?

    public init(id: String, item: Item? = nil) {
        self.id = id
        category = item?.category
        name = item?.name
        path = item?.path
        bytes = item?.bytes
        verdict = item?.verdict
        reasonCode = item?.reasonCode
    }

    /// What was to be brought back; only `id` when the history wasn't read yet.
    init(id: String, record: HistoryRecord?) {
        self.id = id
        category = record?.category
        name = record?.name
        path = record?.path
        bytes = record?.bytes
    }

    enum CodingKeys: String, CodingKey {
        case id, category, name, path, bytes, verdict
        case reasonCode = "reason_code"
    }
}
