import Foundation

/// Why a KEEP item is kept, grouped the way "What's kept and why" shows it.
public enum KeptGroup: String, CaseIterable, Sendable, Identifiable {
    case inUse
    case taskOpen
    case projectNeedsIt
    case yours

    public var id: String { rawValue }

    /// The group of a KEEP item, by its reason code. An unknown code is the user's.
    public init(reasonCode: String?) {
        switch reasonCode {
        // In use, or locked: a locked worktree is one git is told to keep.
        case "in_use", "device_running", "app_running", "gradle_running", "locked":
            self = .inUse
        case "pr_open", "task_open", "task_pr_open", "task_branch", "no_commits_active":
            self = .taskOpen
        case "project_exists":
            self = .projectNeedsIt
        // Yours: emulators not tied to a task, devices you recreated, simulators kept
        // by their use (used_recently, never_booted, idle_check_off, no_usage_info,
        // last_use_unreadable), and any code this app doesn't know yet.
        default:
            self = .yours
        }
    }

    /// KEEP items grouped, each group biggest first; empty groups left out. Branches have
    /// their own list, and no size.
    public static func groups(of items: [Item]) -> [(group: KeptGroup, items: [Item], bytes: Int64)] {
        let kept = items.filter { $0.verdict == .keep && !$0.isBranch }
        let grouped = Dictionary(grouping: kept) { KeptGroup(reasonCode: $0.reasonCode) }
        return allCases.compactMap { g in
            guard let list = grouped[g], !list.isEmpty else { return nil }
            return (g, list.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }, list.reduce(0) { $0 + $1.bytes })
        }
    }
}

extension AppModel {
    /// The scanning screen's steps: done, running or waiting. The steps only move
    /// forward: a phase of the next repository doesn't take the list back.
    public var scanStepStatuses: [(step: ScanStep, status: StepStatus)] {
        let current = isScanning ? scanStepIndex : -1
        return ScanStep.allCases.enumerated().map { i, step in
            (step, i < current ? .done : i == current ? .running : .waiting)
        }
    }
}

/// What the clean confirmation sheet says about the items picked.
public struct CleanConfirmation: Hashable, Sendable {
    public var items: [Item]
    public var bytes: Int64
    /// Free space now and after, when known.
    public var freeBefore: Int64?
    /// These are branches: they free nothing and have a sheet of their own.
    public var isBranches: Bool { items.contains(where: \.isBranch) }
    public var freeAfter: Int64? { freeBefore.map { $0 + bytes } }
    /// REVIEW items with work not saved anywhere else, and what it is.
    public var warnings: [(item: Item, unpushed: Int, uncommitted: Int)]
    /// REMOVE worktrees on a branch: clean deletes the branch with the worktree.
    public var branchesDeleted: Int

    public init(items: [Item], freeBefore: Int64?, keepsBranches: Bool = false) {
        self.items = items.filter(\.isSelectable).sorted { ($0.verdict, -$0.bytes, $0.name) < ($1.verdict, -$1.bytes, $1.name) }
        bytes = self.items.reduce(0) { $0 + $1.bytes }
        self.freeBefore = freeBefore
        warnings = self.items.compactMap { item in
            guard item.verdict == .review, let w = item.unsavedWork else { return nil }
            return (item, w.unpushed, w.uncommitted)
        }
        branchesDeleted = keepsBranches ? 0 : self.items.filter(\.deletesBranch).count
    }

    public static func == (a: CleanConfirmation, b: CleanConfirmation) -> Bool {
        a.items == b.items && a.freeBefore == b.freeBefore
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(items)
        hasher.combine(freeBefore)
    }
}

/// An overview card: one section's figures.
public struct OverviewCard: Hashable, Sendable, Identifiable {
    public var id: SidebarSection { section }
    public var section: SidebarSection
    public var remove: Int64
    public var review: Int64
    public var removeCount: Int
    public var reviewCount: Int

    public static func cards(_ report: ScanReport) -> [OverviewCard] {
        SidebarSection.sized.compactMap { s in
            let items = report.items(in: s)
            guard !items.isEmpty else { return nil }
            let t = report.totals(in: s)
            return OverviewCard(section: s, remove: t.remove, review: t.review,
                                removeCount: items.filter { $0.verdict == .remove }.count,
                                reviewCount: items.filter { $0.verdict == .review }.count)
        }
    }
}

extension AppModel {
    /// Items of the last report that belong to the same task as this one.
    public func linkedItems(of item: Item) -> [Item] {
        let ids = item.facts.linked
        return (report?.items ?? []).filter { ids.contains($0.id) }
    }

    /// The scan's problems the user has not set aside yet, nor ignored: the overview
    /// shows them first.
    public var openProblems: [ScanProblem] {
        guard report != nil, !problemsDismissed else { return [] }
        return shownProblems
    }

    /// The last scan's problems about a section, set aside or not, ignored ones left
    /// out: its sidebar badge.
    public func problems(in section: SidebarSection) -> [ScanProblem] {
        shownProblems.filter { $0.sections.contains(section) }
    }
}
