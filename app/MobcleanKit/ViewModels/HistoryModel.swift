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
    /// Worktrees whose uncommitted work was saved.
    public var backups: [HistoryRecord] { removed.filter { $0.backupRef != nil } }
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

    /// Groups removals that came within `gap` of each other, and marks the ones brought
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
            return restored.contains { $0.time > r.time && $0.name == r.name }
        }
        var groups: [HistoryGroup] = []
        for r in removals {
            let isBack = back(r)
            if let last = groups.last, let oldest = last.removed.last, oldest.time.timeIntervalSince(r.time) <= gap {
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
        case other
    }

    public var kind: Kind
    public var message: String
    public var log: String
    /// The folder the failed attempt used, so a retry keeps it.
    public var path: String?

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

    public var suggestsNewBranch: Bool { kind == .needsNewBranch }
}

extension AppModel {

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
        let branch = branch?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let r = try await scanner.restore(id: record.itemID, path: path, branch: branch)
            // Restored but not recorded: the history won't say so, the app remembers.
            if r.warning != nil { restoredLocally.insert(record.id) }
            historyAction = .restored(record, r)
        } catch {
            historyAction = .restoreFailed(record, RestoreFailure(message: Self.message(error), log: Self.log(error), path: path))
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
