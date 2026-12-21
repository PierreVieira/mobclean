import Foundation

/// How to make a removed emulator or simulator again.
public struct DeviceConfig: Codable, Hashable, Sendable {
    /// "android-emulator" or "ios-simulator".
    public var kind: String
    public var deviceType: String?
    public var runtime: String?
    /// The mobclean command that recreates it, empty.
    public var recreate: String?
    /// The same without mobclean.
    public var manual: String?
    /// What recreating does not bring back, or what it needs first.
    public var note: String?

    public init(kind: String, deviceType: String? = nil, runtime: String? = nil, recreate: String? = nil,
                manual: String? = nil, note: String? = nil) {
        self.kind = kind
        self.deviceType = deviceType
        self.runtime = runtime
        self.recreate = recreate
        self.manual = manual
        self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case kind, runtime, recreate, manual, note
        case deviceType = "device_type"
    }

    public var isAndroid: Bool { kind == "android-emulator" }
}

/// What `clean --id … --yes --json` prints: one object, whatever happened.
public struct CleanResult: Codable, Hashable, Sendable {
    public struct Removed: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var path: String
        public var bytes: Int64
        public var backupRef: String?
        public var device: DeviceConfig?

        public init(id: String, name: String, path: String = "", bytes: Int64, backupRef: String? = nil,
                    device: DeviceConfig? = nil) {
            self.id = id
            self.name = name
            self.path = path
            self.bytes = bytes
            self.backupRef = backupRef
            self.device = device
        }

        enum CodingKeys: String, CodingKey {
            case id, name, path, bytes, device
            case backupRef = "backup_ref"
        }
    }

    public struct Failed: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var error: String

        public init(id: String, name: String, error: String) {
            self.id = id
            self.name = name
            self.error = error
        }
    }

    public struct Skipped: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String?
        public var reason: String
        /// `not_found`, `kept` or `not_removable`; for a branch also `new_commit` or `checked_out`;
        /// `changed` when the verdict or reason is no longer the approved one.
        public var reasonCode: String?
        /// The item's own reason code: for `kept`, and for any skip of an item whose approval
        /// the clean stated.
        public var itemReasonCode: String?
        /// The rest of the item's decision now, when the clean stated what was approved.
        public var itemVerdict: Verdict?
        public var itemReason: String?
        public var itemDowngrade: String?
        /// For `checked_out`, the worktree that has the branch.
        public var worktree: String?
        /// For `new_commit`, the commit the branch is at now, and when it was made.
        public var head: String?
        public var headDate: String?

        public init(id: String, name: String? = nil, reason: String, reasonCode: String? = nil, itemReasonCode: String? = nil,
                    itemVerdict: Verdict? = nil, itemReason: String? = nil, itemDowngrade: String? = nil,
                    worktree: String? = nil, head: String? = nil, headDate: String? = nil) {
            self.id = id
            self.name = name
            self.reason = reason
            self.reasonCode = reasonCode
            self.itemReasonCode = itemReasonCode
            self.itemVerdict = itemVerdict
            self.itemReason = itemReason
            self.itemDowngrade = itemDowngrade
            self.worktree = worktree
            self.head = head
            self.headDate = headDate
        }

        /// When the new commit was made. The string is decoded late so that a date the
        /// app can't read never loses the result of a clean.
        public var committedAt: Date? { headDate.flatMap(JSONCoding.parseDate) }

        enum CodingKeys: String, CodingKey {
            case id, name, reason, worktree, head
            case reasonCode = "reason_code"
            case itemReasonCode = "item_reason_code"
            case itemVerdict = "item_verdict"
            case itemReason = "item_reason"
            case itemDowngrade = "item_downgrade"
            case headDate = "head_date"
        }
    }

    /// An item a stopped clean did not try.
    public struct NotReached: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var bytes: Int64

        public init(id: String, name: String, bytes: Int64 = 0) {
            self.id = id
            self.name = name
            self.bytes = bytes
        }
    }

    public var removed: [Removed]
    public var failed: [Failed]
    public var skipped: [Skipped]
    /// A signal stopped it: `notReached` were not tried.
    public var stopped: Bool
    public var notReached: [NotReached]
    /// What the removals free, clones and hard links counted once.
    public var freedBytes: Int64
    /// Free space before and after; 0 when unknown.
    public var freeBefore: Int64
    public var freeAfter: Int64
    /// Set when clean could not run at all; nothing was removed.
    public var error: String?

    public init(removed: [Removed] = [], failed: [Failed] = [], skipped: [Skipped] = [], stopped: Bool = false,
                notReached: [NotReached] = [], freedBytes: Int64 = 0, freeBefore: Int64 = 0, freeAfter: Int64 = 0,
                error: String? = nil) {
        self.removed = removed
        self.failed = failed
        self.skipped = skipped
        self.stopped = stopped
        self.notReached = notReached
        self.freedBytes = freedBytes
        self.freeBefore = freeBefore
        self.freeAfter = freeAfter
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case removed, failed, skipped, error, stopped
        case notReached = "not_reached"
        case freedBytes = "freed_bytes"
        case freeBefore = "free_before"
        case freeAfter = "free_after"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        removed = try c.decodeIfPresent([Removed].self, forKey: .removed) ?? []
        failed = try c.decodeIfPresent([Failed].self, forKey: .failed) ?? []
        skipped = try c.decodeIfPresent([Skipped].self, forKey: .skipped) ?? []
        stopped = try c.decodeIfPresent(Bool.self, forKey: .stopped) ?? false
        notReached = try c.decodeIfPresent([NotReached].self, forKey: .notReached) ?? []
        freedBytes = try c.decodeIfPresent(Int64.self, forKey: .freedBytes) ?? 0
        freeBefore = try c.decodeIfPresent(Int64.self, forKey: .freeBefore) ?? 0
        freeAfter = try c.decodeIfPresent(Int64.self, forKey: .freeAfter) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    /// Every item went.
    public var isComplete: Bool { error == nil && failed.isEmpty && skipped.isEmpty && !stopped }
}

/// One record of `history --json`: an item clean removed, a device made again, or an
/// agent's request that removed nothing.
public struct HistoryRecord: Codable, Hashable, Sendable, Identifiable {
    /// The decision the user approved.
    public struct Approval: Codable, Hashable, Sendable {
        public var verdict: Verdict
        public var reasonCode: String

        public init(verdict: Verdict, reasonCode: String) {
            self.verdict = verdict
            self.reasonCode = reasonCode
        }

        enum CodingKeys: String, CodingKey {
            case verdict
            case reasonCode = "reason_code"
        }
    }

    /// The agent's request a removal was a part of.
    public struct Request: Codable, Hashable, Sendable {
        public var id: String
        /// How many items the user was asked about, and how many they approved.
        public var asked: Int?
        public var approved: Int?
        /// It went without asking, as the user had chosen.
        public var withoutAsking: Bool

        public init(id: String, asked: Int? = nil, approved: Int? = nil, withoutAsking: Bool = false) {
            self.id = id
            self.asked = asked
            self.approved = approved
            self.withoutAsking = withoutAsking
        }

        init(_ answer: RequestAnswer, approved: Int) {
            self.init(id: answer.requestID, asked: answer.asked, approved: answer.asked == nil ? nil : approved, withoutAsking: answer.asked == nil)
        }

        enum CodingKeys: String, CodingKey {
            case id, asked, approved
            case withoutAsking = "without_asking"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            asked = try c.decodeIfPresent(Int.self, forKey: .asked)
            approved = try c.decodeIfPresent(Int.self, forKey: .approved)
            withoutAsking = try c.decodeIfPresent(Bool.self, forKey: .withoutAsking) ?? false
        }
    }

    public enum Event: String, Codable, Sendable {
        case removed, recreated, restored
        /// An agent's request the user didn't allow, or didn't answer in time. `itemID` is
        /// the request's, `items` what it asked to remove, and nothing was.
        case denied, expired
        /// An event of a newer CLI: shown, with no action on it.
        case unknown

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Event(rawValue: raw) ?? .unknown
        }
    }

    public var id: String { "\(event.rawValue)|\(itemID)|\(time.timeIntervalSince1970)" }
    public var time: Date
    public var event: Event
    public var itemID: String
    public var category: String
    public var name: String
    public var path: String
    public var bytes: Int64
    public var backupRef: String?
    public var device: DeviceConfig?
    /// The branch a worktree was on when removed, or was restored onto; or the branch
    /// deleted or restored.
    public var branch: String?
    /// The repository, and the commit it was at.
    public var repo: String?
    public var head: String?
    /// Why a branch was deleted, and its facts then, as the scan had them.
    public var reasonCode: String?
    public var details: [String: JSONValue]?
    /// A deleted branch's saved commit is still there.
    public var restorable: Bool?
    /// The agent connection that asked for it; nil when none did.
    public var agent: String?
    /// What was approved, when the clean stated it.
    public var approved: Approval?
    /// The request it was a part of; nil in records from before mobclean kept it.
    public var request: Request?
    /// What a denied or expired request asked for, `restore` or `recreate`; nil when it asked
    /// to remove.
    public var action: String?
    /// What a denied or expired request asked for; empty for the other events.
    public var items: [RequestedItem]

    public var isBranch: Bool { SidebarSection.isBranch(category) }
    /// What `restore` is told: a branch can be deleted more than once, so its saved
    /// commit names which deletion.
    public var restoreID: String { isBranch ? backupRef ?? itemID : itemID }
    /// The deleted branch as the scan listed it, to say why it went.
    public var item: Item {
        Item(id: itemID, category: category, name: name, path: repo ?? path, bytes: bytes, verdict: .keep, reason: "",
             reasonCode: reasonCode, details: details)
    }

    public init(time: Date, event: Event = .removed, itemID: String, category: String, name: String, path: String = "",
                bytes: Int64 = 0, backupRef: String? = nil, device: DeviceConfig? = nil, branch: String? = nil,
                repo: String? = nil, head: String? = nil, reasonCode: String? = nil, details: [String: JSONValue]? = nil,
                restorable: Bool? = nil, agent: String? = nil, approved: Approval? = nil, request: Request? = nil,
                action: String? = nil, items: [RequestedItem] = []) {
        self.time = time
        self.event = event
        self.itemID = itemID
        self.category = category
        self.name = name
        self.path = path
        self.bytes = bytes
        self.backupRef = backupRef
        self.device = device
        self.branch = branch
        self.repo = repo
        self.head = head
        self.reasonCode = reasonCode
        self.details = details
        self.restorable = restorable
        self.agent = agent
        self.approved = approved
        self.request = request
        self.action = action
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case time, event, category, name, path, bytes, device, branch, repo, head, details, restorable, agent, approved, request, action, items
        case reasonCode = "reason_code"
        case itemID = "id"
        case backupRef = "backup_ref"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Date.self, forKey: .time)
        // Records before CLI 0.7.0 have no event: they are removals.
        event = try c.decodeIfPresent(Event.self, forKey: .event) ?? .removed
        itemID = try c.decode(String.self, forKey: .itemID)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? itemID
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        backupRef = try c.decodeIfPresent(String.self, forKey: .backupRef)
        device = try c.decodeIfPresent(DeviceConfig.self, forKey: .device)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        head = try c.decodeIfPresent(String.self, forKey: .head)
        reasonCode = try c.decodeIfPresent(String.self, forKey: .reasonCode)
        details = try? c.decodeIfPresent([String: JSONValue].self, forKey: .details)
        restorable = try c.decodeIfPresent(Bool.self, forKey: .restorable)
        agent = try? c.decodeIfPresent(String.self, forKey: .agent)
        approved = try? c.decodeIfPresent(Approval.self, forKey: .approved)
        request = try? c.decodeIfPresent(Request.self, forKey: .request)
        action = try? c.decodeIfPresent(String.self, forKey: .action)
        items = (try? c.decodeIfPresent([RequestedItem].self, forKey: .items)) ?? []
    }

    public static func decodeList(_ data: Data) throws -> [HistoryRecord] {
        try JSONCoding.decoder.decode([HistoryRecord].self, from: data)
    }
}

/// The branch that already has the name a restore asked for.
public struct ExistingBranch: Decodable, Hashable, Sendable {
    public var branch: String
    public var head: String

    public init(branch: String, head: String) {
        self.branch = branch
        self.head = head
    }
}

/// What `delete-copies --json` prints: the saved commits of deleted branches that went.
public struct DeleteCopiesResult: Decodable, Hashable, Sendable {
    public struct Copy: Decodable, Hashable, Sendable {
        public var id: String
        public var branch: String
        public var backupRef: String
        /// Why it could not be deleted.
        public var error: String?

        public init(id: String, branch: String, backupRef: String, error: String? = nil) {
            self.id = id
            self.branch = branch
            self.backupRef = backupRef
            self.error = error
        }

        enum CodingKeys: String, CodingKey {
            case id, branch, error
            case backupRef = "backup_ref"
        }
    }

    public var deleted: [Copy]
    public var failed: [Copy]
    /// Refs that name no saved copy: already deleted, say.
    public var notFound: [String]
    /// Set when it could not run at all.
    public var error: String?

    public init(deleted: [Copy] = [], failed: [Copy] = [], notFound: [String] = [], error: String? = nil) {
        self.deleted = deleted
        self.failed = failed
        self.notFound = notFound
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case deleted, failed, error
        case notFound = "not_found"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deleted = try c.decodeIfPresent([Copy].self, forKey: .deleted) ?? []
        failed = try c.decodeIfPresent([Copy].self, forKey: .failed) ?? []
        notFound = try c.decodeIfPresent([String].self, forKey: .notFound) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// What `restore --json` prints: a worktree clean removed, or a deleted branch, made again.
public struct RestoreResult: Codable, Hashable, Sendable {
    public var name: String
    public var id: String
    public var path: String
    public var repo: String
    public var branch: String
    /// The saved work that was put back; nil when there was none.
    public var backupRef: String?
    /// Files changed, deleted or untracked in it now.
    public var uncommitted: Int
    /// Set when it was restored but something after it failed (recording it).
    public var warning: String?

    public init(name: String, id: String, path: String, repo: String = "", branch: String, backupRef: String? = nil,
                uncommitted: Int = 0, warning: String? = nil) {
        self.name = name
        self.id = id
        self.path = path
        self.repo = repo
        self.branch = branch
        self.backupRef = backupRef
        self.uncommitted = uncommitted
        self.warning = warning
    }

    enum CodingKeys: String, CodingKey {
        case name, id, path, repo, branch, uncommitted
        case backupRef = "backup_ref"
        case warning = "error"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        repo = try c.decodeIfPresent(String.self, forKey: .repo) ?? ""
        branch = try c.decodeIfPresent(String.self, forKey: .branch) ?? ""
        backupRef = try c.decodeIfPresent(String.self, forKey: .backupRef)
        uncommitted = try c.decodeIfPresent(Int.self, forKey: .uncommitted) ?? 0
        warning = try c.decodeIfPresent(String.self, forKey: .warning)
    }
}

/// What `recreate --json` prints.
public struct RecreateResult: Codable, Hashable, Sendable {
    public var name: String
    public var kind: String
    public var id: String
    public var path: String
    /// Set when the device was made but something after it failed, such as recording
    /// it in the history.
    public var warning: String?

    public init(name: String, kind: String, id: String, path: String, warning: String? = nil) {
        self.name = name
        self.kind = kind
        self.id = id
        self.path = path
        self.warning = warning
    }

    public var isAndroid: Bool { kind == "android-emulator" }

    enum CodingKeys: String, CodingKey {
        case name, kind, id, path
        case warning = "error"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        warning = try c.decodeIfPresent(String.self, forKey: .warning)
    }
}

enum JSONCoding {
    /// The CLI writes Go's RFC 3339 times, with or without fractional seconds.
    /// A new decoder per call: JSONDecoder is not Sendable. The formatters are shared.
    static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(raw) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(raw)"))
        }
        return d
    }

    // ISO8601DateFormatter is thread-safe.
    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseDate(_ raw: String) -> Date? {
        withFraction.date(from: raw) ?? plain.date(from: raw)
    }
}
