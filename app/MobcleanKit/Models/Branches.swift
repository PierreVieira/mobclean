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

    public init(_ report: ScanReport) {
        let items = report.items(in: .branches)
        finished = items.count { $0.verdict == .remove }
        review = items.count { $0.verdict == .review }
        kept = items.count { $0.verdict == .keep }
        func repos(_ list: [Item]) -> Int { Set(list.map { $0.facts.repo ?? $0.path }).count }
        repositories = repos(items)
        repositoriesToTidy = repos(items.filter { $0.verdict != .keep })
    }
}

extension AppModel {
    public var branchSummary: BranchSummary? { report.map(BranchSummary.init) }

    /// The user wants finished branches looked for.
    public var findsBranches: Bool { preferences?.findBranches ?? true }

    /// The last scan looked for them: without it, an empty list says nothing.
    public var branchesWereScanned: Bool { !(lastScanOptions?.noBranches ?? false) }

    /// mobclean couldn't read a repository's pull requests, so a branch that was squash
    /// merged can't be told from unmerged work.
    public var branchesLackPullRequests: Bool {
        // With no remote there is no pull request to see: connecting GitHub wouldn't help.
        items(in: .branches).contains { $0.reasonCode == "merge_unknown" && $0.facts.onRemote != nil }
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
public enum BranchAge {
    public static func string(_ date: Date, now: Date = .now, calendar base: Calendar = .current) -> String {
        var calendar = base
        calendar.locale = AppLocale.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return kitString("Today") }
        if days == 1 { return kitString("Yesterday") }
        let unit: NSCalendar.Unit = days < 14 ? .day : days < 30 ? .weekOfMonth : days < 365 ? .month : .year
        let f = DateComponentsFormatter()
        f.calendar = calendar
        f.unitsStyle = .full
        f.allowedUnits = unit
        let count: DateComponents = switch unit {
        case .day: DateComponents(day: days)
        case .weekOfMonth: DateComponents(weekOfMonth: days / 7)
        case .month: DateComponents(month: min(11, days / 30))
        default: DateComponents(year: days / 365)
        }
        return f.string(from: count) ?? ""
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
