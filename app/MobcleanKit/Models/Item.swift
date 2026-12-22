import Foundation

/// What mobclean decided for one item.
public enum Verdict: String, Codable, Sendable, CaseIterable, Comparable {
    case remove = "REMOVE"
    case review = "REVIEW"
    case keep = "KEEP"

    /// An unknown verdict from a newer CLI decodes as KEEP: the app never removes
    /// what it does not understand.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Verdict(rawValue: raw.uppercased()) ?? .keep
    }

    /// REMOVE first, then REVIEW, then KEEP.
    public static func < (lhs: Verdict, rhs: Verdict) -> Bool { lhs.rank < rhs.rank }

    private var rank: Int {
        switch self {
        case .remove: 0
        case .review: 1
        case .keep: 2
        }
    }
}

/// One thing mobclean found, as `mobclean scan --json` prints it.
public struct Item: Codable, Identifiable, Hashable, Sendable {
    /// Stable across scans: what `clean --id` takes.
    public var id: String
    /// The CLI's category label, such as "Git worktrees".
    public var category: String
    public var name: String
    public var path: String
    /// What removing it frees, APFS clones counted once.
    public var bytes: Int64
    public var verdict: Verdict
    /// Human text of why, in English, from the CLI.
    public var reason: String
    /// A stable code for the reason, so the app can say it in the user's language.
    /// Not in every CLI version yet.
    public var reasonCode: String?
    /// Facts about the item (PR, branch, last used…), keyed by name.
    public var details: [String: JSONValue]? { didSet { facts = ItemDetails(details) } }
    /// `details`, read once.
    public private(set) var facts: ItemDetails
    /// Where clean saved a worktree's uncommitted work.
    public var backupRef: String?
    /// A cache in use day to day, which only picking it removes (`by_id_only`).
    public var byIDOnly = false

    public init(
        id: String, category: String, name: String, path: String, bytes: Int64, verdict: Verdict,
        reason: String, reasonCode: String? = nil, details: [String: JSONValue]? = nil, backupRef: String? = nil
    ) {
        self.id = id
        self.category = category
        self.name = name
        self.path = path
        self.bytes = bytes
        self.verdict = verdict
        self.reason = reason
        self.reasonCode = reasonCode
        self.details = details
        self.facts = ItemDetails(details)
        self.backupRef = backupRef
    }

    enum CodingKeys: String, CodingKey {
        case id, category, name, path, bytes, verdict, reason, details
        case reasonCode = "reason_code"
        case backupRef = "backup_ref"
        case byIDOnly = "by_id_only"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        verdict = try c.decodeIfPresent(Verdict.self, forKey: .verdict) ?? .keep
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        reasonCode = try c.decodeIfPresent(String.self, forKey: .reasonCode)
        // Details are informative only: a shape this app does not know never fails the scan.
        details = try? c.decodeIfPresent([String: JSONValue].self, forKey: .details)
        facts = ItemDetails(details)
        backupRef = try c.decodeIfPresent(String.self, forKey: .backupRef)
        byIDOnly = try c.decodeIfPresent(Bool.self, forKey: .byIDOnly) ?? false
    }

    /// The section of the app this item is listed in.
    public var section: SidebarSection { SidebarSection(category: category, path: path) }

    /// Whether the user can pick it for cleaning: KEEP items never go, nor a branch whose
    /// commit isn't known, since it couldn't be checked again before it goes.
    public var isSelectable: Bool { verdict != .keep && !(isBranch && facts.head == nil) }
}
