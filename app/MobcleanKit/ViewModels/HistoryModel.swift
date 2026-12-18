import Foundation

/// The records of one clean, as History lists it: removals close together in time.
public struct HistoryGroup: Hashable, Sendable, Identifiable {
    public var id: Date { time }
    public var time: Date
    /// What was removed, newest first.
    public var removed: [HistoryRecord]
    /// Records of worktrees restored and devices recreated since, newest first.
    public var later: [HistoryRecord]

    public var bytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }
    /// Worktrees whose uncommitted work was saved.
    public var backups: [HistoryRecord] { removed.filter { $0.backupRef != nil } }
    /// Emulators and simulators, which can be made again.
    public var devices: [HistoryRecord] { removed.filter { $0.device != nil } }

    /// How many of each kind, for the row's title: [(category, count)], biggest first.
    public var counts: [(category: String, count: Int)] {
        let grouped = Dictionary(grouping: removed, by: \.category)
        return grouped.map { ($0.key, $0.value.count) }.sorted { ($0.count, $1.category) > ($1.count, $0.category) }
    }

    /// A removed worktree that was restored after, if any.
    public func restoredRecord(of r: HistoryRecord) -> HistoryRecord? {
        later.first { $0.event == .restored && $0.time > r.time && ($0.backupRef == r.backupRef && r.backupRef != nil || $0.name == r.name) }
    }

    /// A removed device that was made again after, if any.
    public func recreatedRecord(of r: HistoryRecord) -> HistoryRecord? {
        later.first { $0.event == .recreated && $0.time > r.time && $0.name == r.name }
    }

    /// Groups removals that came within `gap` of each other; restored and recreated
    /// records are attached to every group, newest first, to mark what came back.
    public static func groups(_ records: [HistoryRecord], gap: TimeInterval = 10 * 60) -> [HistoryGroup] {
        let removals = records.filter { $0.event == .removed }.sorted { $0.time > $1.time }
        let later = records.filter { $0.event == .restored || $0.event == .recreated }.sorted { $0.time > $1.time }
        var groups: [HistoryGroup] = []
        for r in removals {
            if let last = groups.last, let oldest = last.removed.last, oldest.time.timeIntervalSince(r.time) <= gap {
                groups[groups.count - 1].removed.append(r)
            } else {
                groups.append(HistoryGroup(time: r.time, removed: [r], later: later))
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
}

/// Why a restore was refused, read from the CLI's message (docs/cli-json.md, restore).
public struct RestoreFailure: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// The branch is open in another worktree: restore onto a new branch.
        case branchInUse
        /// The folder exists: pick another.
        case folderExists
        /// The saved work no longer applies on the branch: a new branch at the old commit.
        case doesNotApply
        case other
    }

    public var kind: Kind
    public var message: String
    public var log: String

    public init(message: String, log: String = "") {
        self.message = message
        self.log = log
        let m = message.lowercased()
        if m.contains("checked out") || m.contains("another worktree") || m.contains("is already used by worktree") {
            kind = .branchInUse
        } else if m.contains("exists") {
            kind = .folderExists
        } else if m.contains("appl") || m.contains("conflict") {
            kind = .doesNotApply
        } else {
            kind = .other
        }
    }

    /// A new branch is the way out.
    public var suggestsNewBranch: Bool { kind != .folderExists && kind != .other }
}

extension AppModel {
    public var historyGroups: [HistoryGroup] { HistoryGroup.groups(history) }

    public func askToRestore(_ record: HistoryRecord) { historyAction = .confirmRestore(record) }
    public func askToRecreate(_ record: HistoryRecord) { historyAction = .confirmRecreate(record) }
    public func dismissHistoryAction() {
        switch historyAction {
        case .restoring, .recreating: return
        default: historyAction = .idle
        }
    }

    /// Restores a removed worktree, by its history id.
    public func restore(_ record: HistoryRecord, path: String? = nil, branch: String? = nil) async {
        historyAction = .restoring(record)
        do {
            let r = try await scanner.restore(id: record.itemID, path: path, branch: branch)
            historyAction = .restored(record, r)
        } catch {
            historyAction = .restoreFailed(record, RestoreFailure(message: Self.message(error), log: Self.log(error)))
        }
        await refreshDiskAndHistory()
    }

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

    /// Reads release notes written as Markdown: "- **Title**: text" lines are the
    /// highlights, a line starting with "Also:" is the footnote. Any HTML tags (the
    /// appcast may carry HTML) are left out.
    public static func parse(_ text: String) -> (highlights: [Highlight], footnote: String?) {
        let plain = text.replacingOccurrences(of: "<[^>]+>", with: "\n", options: .regularExpression)
        var highlights: [Highlight] = []
        var footnote: String?
        for raw in plain.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Also:") { footnote = line; continue }
            guard line.hasPrefix("- ") || line.hasPrefix("* ") else { continue }
            let body = line.dropFirst(2)
            if body.hasPrefix("**"), let end = body.dropFirst(2).range(of: "**") {
                let title = String(body.dropFirst(2)[..<end.lowerBound])
                var rest = String(body[end.upperBound...]).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix(":") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
                highlights.append(Highlight(title: title, text: rest))
            } else {
                highlights.append(Highlight(title: String(body), text: ""))
            }
        }
        return (highlights, footnote)
    }
}
