import Foundation

/// The branches' figures, for their header and the overview's "Tidy up".
public struct BranchSummary: Hashable, Sendable {
    public var finished: Int
    public var review: Int
    public var kept: Int
    /// Repositories with any branch listed, and with one that is finished or to review.
    public var repositories: Int
    public var repositoriesToTidy: Int

    public var all: Int { finished + review + kept }
    public var toTidy: Int { finished + review }

    /// `items` are branches.
    init(_ items: [Item]) {
        finished = items.count { $0.verdict == .remove }
        review = items.count { $0.verdict == .review }
        kept = items.count { $0.verdict == .keep }
        func repos(_ list: [Item]) -> Int { Set(list.map { $0.facts.repo ?? $0.path }).count }
        repositories = repos(items)
        repositoriesToTidy = repos(items.filter { $0.verdict != .keep })
    }
}

extension AppModel {
    public var branchSummary: BranchSummary? { report?.branches }

    /// The user wants finished branches looked for.
    public var findsBranches: Bool { preferences?.findBranches ?? true }

    /// The last scan looked for them: without it, an empty list says nothing.
    public var branchesWereScanned: Bool { !(lastScanOptions?.noBranches ?? false) }

    /// Why a squash-merged branch can't be told from unmerged work in some repository; nil
    /// when every one's pull requests were read. `gitHub` is the GitHub CLI's status (nil:
    /// not known yet) and `hasToken` whether the user signed in from the app.
    public func pullRequestGap(gitHub: GitHubStatus?, hasToken: Bool) -> PullRequestGap? {
        // With no remote there is no pull request to see.
        guard items(in: .branches).contains(where: { $0.reasonCode == "merge_unknown" && $0.facts.onRemote != nil }) else { return nil }
        let connected = switch preferences?.gitHub ?? .cli {
        case .none: false
        case .browser: hasToken
        case .cli: report?.problems.contains { $0.code == "gh_missing" } != true && gitHub?.signedIn != false
        }
        return connected ? .unreadable : .notConnected
    }

    /// The entry of the always keep list that keeps this branch, when that is why it is kept.
    public func alwaysKeepPattern(for item: Item) -> String? {
        item.reasonCode == "always_keep" ? preferences?.alwaysKeepPattern(for: item.name) : nil
    }
}

/// Why pull requests couldn't be read.
public enum PullRequestGap: Hashable, Sendable {
    /// GitHub isn't connected: connecting it fixes it.
    case notConnected
    /// It is, but a repository's couldn't be read: not on GitHub, no access, or offline.
    case unreadable
}

extension Sequence where Element == Item {
    /// Whether these are branches, which free nothing and have sheets of their own.
    var hasBranches: Bool { contains(where: \.isBranch) }

    /// What one clean may take of these: no KEEP item, and never branches together with
    /// what takes space, which go first.
    var cleanable: [Item] {
        let picked = filter(\.isSelectable)
        let sized = picked.filter { !$0.isBranch }
        return sized.isEmpty ? picked : sized
    }
}

/// The patterns of branches always kept, read as the CLI reads them (docs/cli-json.md).
public enum BranchPattern {
    /// `*` stands for any text, "/" included, and `?` for one character.
    public static func matches(_ pattern: String, _ name: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".")
        return name.range(of: "^(?:" + escaped + ")$", options: .regularExpression) != nil
    }
}

/// How long ago a branch got its last commit, short: "Today", "7 days", "4 months".
@MainActor
public enum BranchAge {
    /// Making a formatter is slow, and a list asks for one per row.
    private static var formatters: [String: DateComponentsFormatter] = [:]

    private static func formatter(_ calendar: Calendar, _ unit: NSCalendar.Unit) -> DateComponentsFormatter {
        let key = "\(calendar.identifier) \(AppLocale.current.identifier) \(unit.rawValue)"
        if let cached = formatters[key] { return cached }
        let f = DateComponentsFormatter()
        f.calendar = calendar
        f.unitsStyle = .full
        f.allowedUnits = unit
        formatters[key] = f
        return f
    }

    public static func string(_ date: Date, now: Date = .now, calendar base: Calendar = .current) -> String {
        var calendar = base
        calendar.locale = AppLocale.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return kitString("Today") }
        if days == 1 { return kitString("Yesterday") }
        let unit: NSCalendar.Unit = days < 14 ? .day : days < 30 ? .weekOfMonth : days < 365 ? .month : .year
        let count: DateComponents = switch unit {
        case .day: DateComponents(day: days)
        case .weekOfMonth: DateComponents(weekOfMonth: days / 7)
        case .month: DateComponents(month: min(11, days / 30))
        default: DateComponents(year: days / 365)
        }
        return formatter(calendar, unit).string(from: count) ?? ""
    }
}

/// A commit's hash, short enough to read.
public func shortCommit(_ hash: String) -> String { String(hash.prefix(7)) }

/// Commands the app gives the user to paste in Terminal.
public enum BranchCommand {
    /// A branch's name can hold `$`, `;` or quotes: anything unusual is quoted.
    static func quoted(_ s: String) -> String {
        let plain = s.range(of: "^[A-Za-z0-9_@%+=:,./-]+$", options: .regularExpression) != nil
        return plain ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func switchTo(_ branch: String) -> String { "git switch " + quoted(branch) }

    /// Lists a branch's last `count` commits that are on no remote: the ones that exist
    /// only on this Mac, since those come after what was merged.
    public static func onlyLocalCommits(repo: String, branch: String, count: Int) -> String {
        "git -C \(quoted(repo)) log --oneline -n \(count) \(quoted("refs/heads/" + branch)) --not --remotes"
    }
}
