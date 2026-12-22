import Foundation

/// The records of one clean, as History lists it: removals close together in time.
public struct HistoryGroup: Hashable, Sendable, Identifiable {
    /// Of its newest record: two groups can end in the same second.
    public var id: String { removed.first?.id ?? "" }
    public var time: Date
    /// What was removed, newest first.
    public var removed: [HistoryRecord]
    /// Ids of removed records brought back since (restored worktrees, recreated devices).
    public var broughtBack: Set<String>

    /// The agent connection that asked for it; nil when the user cleaned.
    public var agent: String? { removed.first?.agent }
    /// The agent's request; nil in records from before mobclean kept it.
    public var request: HistoryRecord.Request? { removed.first?.request }

    public var bytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }
    /// Deleted branches: a group holds only branches, or none.
    public var isBranches: Bool { removed.first?.isBranch ?? false }
    /// Deleted branches whose saved commit is still there.
    public var savedCopies: [HistoryRecord] { removed.filter { $0.isBranch && $0.restorable == true } }
    /// Something in it can be brought back with its work.
    public var canRestore: Bool { !openBackups.isEmpty || !savedCopies.isEmpty }
    /// Worktrees whose uncommitted work was saved.
    public var backups: [HistoryRecord] { removed.filter { $0.backupRef != nil && !$0.isBranch } }
    /// Backups not restored yet: what History can still bring back.
    public var openBackups: [HistoryRecord] { backups.filter { !broughtBack.contains($0.id) } }
    /// Emulators and simulators, which can be made again.
    public var devices: [HistoryRecord] { removed.filter { $0.device != nil } }

    /// How many of each kind, by sidebar section, biggest first.
    public var counts: [(section: SidebarSection, count: Int)] {
        let grouped = Dictionary(grouping: removed) { SidebarSection(category: $0.category, path: $0.path) }
        return grouped.map { ($0.key, $0.value.count) }.sorted { ($0.count, $1.section.rawValue) > ($1.count, $0.section.rawValue) }
    }

    public func wasBroughtBack(_ r: HistoryRecord) -> Bool { broughtBack.contains(r.id) }

    /// Whether a removal of no request belongs with these: by the same hand, and at most
    /// `gap` before.
    private func takes(_ r: HistoryRecord, gap: TimeInterval) -> Bool {
        guard isBranches == r.isBranch, agent == r.agent, request == nil, let oldest = removed.last else { return false }
        return oldest.time.timeIntervalSince(r.time) <= gap
    }

    /// Whether the history says a removal was undone.
    static func wasBroughtBack(_ r: HistoryRecord, in records: [HistoryRecord]) -> Bool {
        if r.device != nil { return records.contains { $0.event == .recreated && $0.time > r.time && $0.name == r.name } }
        if let ref = r.backupRef { return records.contains { $0.event == .restored && $0.backupRef == ref } }
        // A branch restored under a worktree's name doesn't bring its folder back.
        return records.contains { $0.event == .restored && $0.time > r.time && $0.name == r.name && $0.isBranch == r.isBranch }
    }

    /// Groups removals that came within `gap` of each other, or in one request of an
    /// agent, branches apart from what takes space, and marks the ones brought
    /// back since: a worktree by the backup that was restored (or by name, when it had
    /// none), a device by name. `restoredLocally` adds restores the history didn't
    /// record (the CLI restored but couldn't write the record).
    public static func groups(_ records: [HistoryRecord], restoredLocally: Set<String> = [],
                              gap: TimeInterval = 10 * 60) -> [HistoryGroup] {
        let removals = records.filter { $0.event == .removed }.sorted { $0.time > $1.time }
        let brought = records.filter { $0.event == .restored || $0.event == .recreated }
        func back(_ r: HistoryRecord) -> Bool { restoredLocally.contains(r.id) || wasBroughtBack(r, in: brought) }
        /// One line of a request: what was approved and what went without asking are two.
        struct Part: Hashable {
            var agent: String?
            var request: String
            var withoutAsking, isBranches: Bool
        }
        var parts: [Part: Int] = [:]
        var groups: [HistoryGroup] = []
        for r in removals {
            let isBack = back(r)
            // A request can take worktrees and branches in turns, so its groups aren't
            // always the last one.
            let part = r.request.map { Part(agent: r.agent, request: $0.id, withoutAsking: $0.withoutAsking, isBranches: r.isBranch) }
            if let i = part.map({ parts[$0] }) ?? groups.indices.last.flatMap({ groups[$0].takes(r, gap: gap) ? $0 : nil }) {
                groups[i].removed.append(r)
                if isBack { groups[i].broughtBack.insert(r.id) }
            } else {
                if let part { parts[part] = groups.count }
                groups.append(HistoryGroup(time: r.time, removed: [r], broughtBack: isBack ? [r.id] : []))
            }
        }
        return groups
    }
}

/// Whose doings History shows.
public enum HistoryFilter: String, CaseIterable, Hashable, Sendable {
    case everything, mine, agents

    /// `agent` is the connection that asked, nil for the user's own.
    func shows(agent: String?) -> Bool {
        switch self {
        case .everything: true
        case .mine: agent == nil
        case .agents: agent != nil
        }
    }
}

/// One line of History.
public enum HistoryEntry: Hashable, Sendable, Identifiable {
    case clean(HistoryGroup)
    /// A request of an agent the user denied, or let expire.
    case nothingRemoved(HistoryRecord)
    /// Something an agent asked to restore or recreate, and the user approved.
    case broughtBack(HistoryRecord)

    public var id: String {
        switch self {
        case .clean(let g): g.id
        case .nothingRemoved(let r), .broughtBack(let r): r.id
        }
    }

    public var time: Date {
        switch self {
        case .clean(let g): g.time
        case .nothingRemoved(let r), .broughtBack(let r): r.time
        }
    }

    public var agent: String? {
        switch self {
        case .clean(let g): g.agent
        case .nothingRemoved(let r), .broughtBack(let r): r.agent
        }
    }

    /// The cleans, and what agents asked for besides them, the newest first. What the user
    /// brings back shows on the clean that removed it.
    static func entries(_ records: [HistoryRecord], groups: [HistoryGroup]) -> [HistoryEntry] {
        let others = records.compactMap { r -> HistoryEntry? in
            switch r.event {
            case .denied, .expired: .nothingRemoved(r)
            case .restored, .recreated: r.agent == nil ? nil : .broughtBack(r)
            case .removed, .unknown: nil
            }
        }
        return (groups.map(HistoryEntry.clean) + others).sorted { ($0.time, $0.id) > ($1.time, $1.id) }
    }
}

/// What agents freed, by the history.
public struct AgentsFreed: Hashable, Sendable {
    public var approved: Int64 = 0
    public var withoutAsking: Int64 = 0
    public var total: Int64 { approved + withoutAsking }

    init(_ records: [HistoryRecord] = []) {
        for r in records where r.event == .removed && r.agent != nil {
            if r.request?.withoutAsking == true { withoutAsking += r.bytes } else { approved += r.bytes }
        }
    }
}

/// What History is doing with one record: asking, working, or showing how it went.
public enum HistoryAction: Hashable, Sendable {
    case idle
    case confirmRestore(HistoryRecord)
    case restoring(HistoryRecord)
    case restored(HistoryRecord, RestoreResult)
    case restoreFailed(HistoryRecord, RestoreFailure)
    case confirmRecreate(HistoryRecord)
    case recreating(HistoryRecord)
    case recreated(HistoryRecord, RecreateResult)
    case recreateFailed(HistoryRecord, message: String)
    /// Deleting the saved commits of these deleted branches, for good.
    case confirmDeleteCopies([HistoryRecord])
    case deletingCopies([HistoryRecord])
    case deleteCopiesFailed(message: String)
}

/// Why a restore was refused, read from the advice the CLI's message ends with
/// (internal/scan/restore.go): "--branch" for a new branch, "--path" for another folder.
public struct RestoreFailure: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Restore onto a new branch: the branch is open in another worktree, the saved
        /// work no longer applies, the history has no branch, or the name was refused.
        case needsNewBranch
        /// The folder exists: pick another.
        case folderExists
        /// A branch has the name the restored one would get: give it another.
        case branchExists(ExistingBranch)
        /// The deleted branch's saved commit was deleted.
        case savedCopyGone
        case other
    }

    public var kind: Kind
    public var message: String
    public var log: String
    /// The folder the failed attempt used, so a retry keeps it.
    public var path: String?
    /// The branch name it asked for, so a retry starts from it.
    public var branch: String?

    public init(message: String, log: String = "", path: String? = nil) {
        self.message = message
        self.log = log
        self.path = path
        if message.contains("--branch") || message.contains("is not a valid branch name") {
            kind = .needsNewBranch
        } else if message.contains("--path") {
            kind = .folderExists
        } else {
            kind = .other
        }
    }

    @MainActor public init(_ error: Error, path: String?, branch: String? = nil) {
        self.init(message: AppModel.message(error), log: AppModel.log(error), path: path)
        self.branch = branch
        guard case .restoreRefused(let code, _, let existing)? = error as? ScannerError else { return }
        switch (code, existing) {
        case ("branch_exists", let existing?): kind = .branchExists(existing)
        case ("saved_copy_gone", _): kind = .savedCopyGone
        default: break
        }
    }

    public var suggestsNewBranch: Bool { kind == .needsNewBranch }
}

extension AppModel {
    /// The lines of History its filters let through.
    public var shownHistory: [HistoryEntry] {
        historyEntries.filter { entry in
            guard historyFilter.shows(agent: entry.agent) else { return false }
            guard historyOnlyBackups else { return true }
            if case .clean(let group) = entry { return group.canRestore }
            return false
        }
    }

    /// Opens History on these.
    public func showHistory(_ filter: HistoryFilter) {
        historyFilter = filter
        historyOnlyBackups = false
        section = .history
    }

    public func askToRestore(_ record: HistoryRecord) { restoredBranch = nil; historyAction = .confirmRestore(record) }
    public func askToRecreate(_ record: HistoryRecord) { historyAction = .confirmRecreate(record) }
    public func dismissHistoryAction() {
        switch historyAction {
        case .restoring, .recreating, .deletingCopies: return
        default: historyAction = .idle
        }
    }

    /// Restores a removed worktree, by its history id, or a deleted branch, by its saved commit.
    public func restore(_ record: HistoryRecord, path: String? = nil, branch: String? = nil) async {
        historyAction = .restoring(record)
        let branch = branch?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let r = try await scanner.restore(id: record.restoreID, path: path, branch: branch)
            noteBack(record, id: r.id, branch: r.branch, repo: r.repo, warning: r.warning)
            usage?.track(.broughtBack(.restore, by: .user, worked: true))
            if record.isBranch {
                restoredBranch = r
                historyAction = .idle
            } else {
                historyAction = .restored(record, r)
            }
        } catch {
            usage?.track(.broughtBack(.restore, by: .user, worked: false))
            historyAction = .restoreFailed(record, RestoreFailure(error, path: path, branch: branch))
        }
        await refreshDiskAndHistory()
    }

    /// Something is back by a request of an agent: History and the lists know it at once.
    public func broughtBackForAgent(_ record: HistoryRecord, _ back: BroughtBack) async {
        noteBack(record, id: back.id, branch: back.branch ?? "", repo: back.path, warning: back.warning)
        await refreshDiskAndHistory()
    }

    /// What the app knows of a removal that was undone, besides what the history says.
    private func noteBack(_ record: HistoryRecord, id: String, branch: String, repo: String, warning: String?) {
        // Brought back but not recorded: the history won't say so, the app remembers.
        if warning != nil { restoredLocally.insert(record.id) }
        guard record.isBranch else { return }
        branchesRestoredNow.insert(record.id)
        listRestored(id: id, branch: branch, repo: repo, of: record)
    }

    /// The restored branch is in the list at once, kept as the next scan will keep it.
    private func listRestored(id: String, branch: String, repo: String, of record: HistoryRecord) {
        guard var report, !report.items.contains(where: { $0.id == id }) else { return }
        var details = record.details ?? [:]
        details["branch"] = .string(branch)
        details["repo"] = .string(repo)
        if let head = record.head { details["head"] = .string(head) }
        report.items.append(Item(id: id, category: SidebarSection.branchCategory, name: branch, path: repo, bytes: 0,
                                 verdict: .keep, reason: "you restored it", reasonCode: "restored", details: details))
        update(report)
    }

    /// Asks before deleting the saved commits of a group's deleted branches.
    public func askToDeleteCopies(of group: HistoryGroup) {
        guard !group.savedCopies.isEmpty else { return }
        historyAction = .confirmDeleteCopies(group.savedCopies)
    }

    /// Deletes the saved commits of these deleted branches: they can't be restored after.
    public func deleteCopies(of records: [HistoryRecord]) async {
        let refs = records.compactMap(\.backupRef)
        guard !refs.isEmpty else { return dismissHistoryAction() }
        historyAction = .deletingCopies(records)
        do {
            // One already gone is what was asked for.
            let r = try await scanner.deleteCopies(refs: refs)
            historyAction = r.failed.isEmpty ? .idle
                : .deleteCopiesFailed(message: r.failed.map { "\($0.branch): \($0.error ?? "")" }.joined(separator: "\n"))
        } catch {
            historyAction = .deleteCopiesFailed(message: Self.message(error))
        }
        await refreshDiskAndHistory()
    }

    /// Branches deleted with mobclean, by the history.
    public var branchesDeleted: Int { history.filter { $0.event == .removed && $0.isBranch }.count }

    /// Worktrees whose uncommitted work is saved, by the history.
    public var backedUpWorktrees: Int { history.filter { $0.event == .removed && $0.backupRef != nil && !$0.isBranch }.count }

    /// The last scan, or a restore since, lists a branch at this deleted one's commit:
    /// there is nothing to bring back. Being restored once isn't enough, since the branch
    /// may be gone again. Before any scan, only a restore since the app opened is known.
    public func isListedNow(_ record: HistoryRecord) -> Bool {
        guard report != nil else { return branchesRestoredNow.contains(record.id) }
        guard let head = record.head else { return false }
        return items(in: .branches).contains { $0.facts.head == head && ($0.facts.repo ?? $0.path) == (record.repo ?? record.path) }
    }

    public func dismissRestoredBranch() { restoredBranch = nil }

    /// Makes a removed emulator or simulator again, empty.
    public func recreate(_ record: HistoryRecord) async {
        historyAction = .recreating(record)
        do {
            let r = try await scanner.recreate(id: record.itemID)
            usage?.track(.broughtBack(.recreate, by: .user, worked: true))
            historyAction = .recreated(record, r)
        } catch {
            usage?.track(.broughtBack(.recreate, by: .user, worked: false))
            historyAction = .recreateFailed(record, message: Self.message(error))
        }
        await refreshDiskAndHistory()
    }
}

/// The notes of an update, as What's New shows them.
public struct ReleaseNotes: Hashable, Sendable {
    public struct Highlight: Hashable, Sendable {
        public var title: String
        public var text: String
    }

    public var version: String
    public var current: String
    public var date: Date?
    public var size: Int64?
    public var highlights: [Highlight]
    /// A last line such as "Also: 6 fixes…".
    public var footnote: String?
    public var notesURL: URL?

    public init(version: String, current: String, date: Date? = nil, size: Int64? = nil, highlights: [Highlight] = [],
                footnote: String? = nil, notesURL: URL? = nil) {
        self.version = version
        self.current = current
        self.date = date
        self.size = size
        self.highlights = highlights
        self.footnote = footnote
        self.notesURL = notesURL
    }

    /// Reads release notes: the appcast's HTML (`<ul><li>Title: text</li></ul>`, from
    /// packaging/scripts/appcast.py) or Markdown (`- **Title**: text`). Each item is a
    /// highlight, its title before the first ": "; a line starting with "Also:" is the
    /// footnote.
    public static func parse(_ text: String) -> (highlights: [Highlight], footnote: String?) {
        var lines: [String] = []
        if text.contains("<li") {
            let items = text.components(separatedBy: "<li")
            for item in items.dropFirst() {
                guard let start = item.firstIndex(of: ">") else { continue }
                let body = item[item.index(after: start)...].components(separatedBy: "</li>")[0]
                lines.append("- " + unescape(body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)))
            }
            let rest = (items.last ?? "").components(separatedBy: "</ul>").dropFirst().joined()
                .replacingOccurrences(of: "<[^>]+>", with: "\n", options: .regularExpression)
            lines += rest.split(separator: "\n").map { unescape(String($0)) }
        } else {
            lines = text.split(separator: "\n").map(String.init)
        }
        var highlights: [Highlight] = []
        var footnote: String?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Also:") { footnote = line; continue }
            guard line.hasPrefix("- ") || line.hasPrefix("* ") else { continue }
            let body = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("**"), let end = body.dropFirst(2).range(of: "**") {
                let title = String(body.dropFirst(2)[..<end.lowerBound])
                var rest = String(body[end.upperBound...]).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix(":") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
                highlights.append(Highlight(title: title, text: rest))
            } else if let colon = body.range(of: ": ") {
                highlights.append(Highlight(title: String(body[..<colon.lowerBound]), text: String(body[colon.upperBound...])))
            } else if !body.isEmpty {
                highlights.append(Highlight(title: body, text: ""))
            }
        }
        return (highlights, footnote)
    }

    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
    }
}
