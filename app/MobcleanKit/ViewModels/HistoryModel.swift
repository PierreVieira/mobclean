import Foundation

/// The records of one clean, as History lists it: removals close together in time.
public struct HistoryGroup: Hashable, Sendable, Identifiable {
    public var id: Date { time }
    public var time: Date
    /// What was removed, newest first.
    public var removed: [HistoryRecord]
    /// Ids of removed records brought back since (restored worktrees, recreated devices).
    public var broughtBack: Set<String>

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

    /// Groups removals that came within `gap` of each other, branches apart from what
    /// takes space, and marks the ones brought
    /// back since: a worktree by the backup that was restored (or by name, when it had
    /// none), a device by name. `restoredLocally` adds restores the history didn't
    /// record (the CLI restored but couldn't write the record).
    public static func groups(_ records: [HistoryRecord], restoredLocally: Set<String> = [],
                              gap: TimeInterval = 10 * 60) -> [HistoryGroup] {
        let removals = records.filter { $0.event == .removed }.sorted { $0.time > $1.time }
        let restored = records.filter { $0.event == .restored }
        let recreated = records.filter { $0.event == .recreated }
        func back(_ r: HistoryRecord) -> Bool {
            if restoredLocally.contains(r.id) { return true }
            if r.device != nil { return recreated.contains { $0.time > r.time && $0.name == r.name } }
            if let ref = r.backupRef { return restored.contains { $0.backupRef == ref } }
            // A branch restored under a worktree's name doesn't bring its folder back.
            return restored.contains { $0.time > r.time && $0.name == r.name && $0.isBranch == r.isBranch }
        }
        var groups: [HistoryGroup] = []
        for r in removals {
            let isBack = back(r)
            if let last = groups.last, last.isBranches == r.isBranch, let oldest = last.removed.last, oldest.time.timeIntervalSince(r.time) <= gap {
                groups[groups.count - 1].removed.append(r)
                if isBack { groups[groups.count - 1].broughtBack.insert(r.id) }
            } else {
                groups.append(HistoryGroup(time: r.time, removed: [r], broughtBack: isBack ? [r.id] : []))
            }
        }
        return groups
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
            // Restored but not recorded: the history won't say so, the app remembers.
            if r.warning != nil { restoredLocally.insert(record.id) }
            if record.isBranch {
                restoredBranch = r
                branchesRestoredNow.insert(record.id)
                listRestored(r, of: record)
                historyAction = .idle
            } else {
                historyAction = .restored(record, r)
            }
        } catch {
            historyAction = .restoreFailed(record, RestoreFailure(error, path: path, branch: branch))
        }
        await refreshDiskAndHistory()
    }

    /// The restored branch is in the list at once, kept as the next scan will keep it.
    private func listRestored(_ r: RestoreResult, of record: HistoryRecord) {
        guard var report, !report.items.contains(where: { $0.id == r.id }) else { return }
        var details = record.details ?? [:]
        details["branch"] = .string(r.branch)
        details["repo"] = .string(r.repo)
        if let head = record.head { details["head"] = .string(head) }
        report.items.append(Item(id: r.id, category: SidebarSection.branchCategory, name: r.branch, path: r.repo, bytes: 0,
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
            historyAction = .recreated(record, r)
        } catch {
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
