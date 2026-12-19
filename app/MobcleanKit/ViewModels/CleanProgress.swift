import Foundation

/// What happened to one item of a clean.
public enum ItemOutcome: Hashable, Sendable {
    case removed(CleanResult.Removed)
    case failed(String)
    /// mobclean left it alone, for example because it started running.
    case skipped(String)
}

/// Where a section stands in a scan or a clean.
public enum StepStatus: Hashable, Sendable {
    case waiting
    case running
    case done
    /// Some of its items could not be removed.
    case partlyFailed
    /// None of its items were removed: they were in use.
    case kept
}

/// One section's line in a scan or clean list.
public struct SectionStep: Hashable, Sendable, Identifiable {
    public var id: SidebarSection { section }
    public var section: SidebarSection
    public var status: StepStatus
    /// Items of the section done so far, and in all.
    public var done: Int
    public var total: Int
    /// What its items hold, and what was freed of it.
    public var bytes: Int64
    public var freed: Int64

    public init(section: SidebarSection, status: StepStatus, done: Int = 0, total: Int = 0, bytes: Int64 = 0, freed: Int64 = 0) {
        self.section = section
        self.status = status
        self.done = done
        self.total = total
        self.bytes = bytes
        self.freed = freed
    }
}

/// A clean that is running: the app removes one item at a time, so it can say
/// which one and stop between two.
public struct CleanProgress: Hashable, Sendable {
    /// The items to remove, in order.
    public var items: [Item]
    public var outcomes: [String: ItemOutcome] = [:]
    public var currentID: String?
    public var freed: Int64 = 0
    /// Free space when the clean started, when known.
    public var freeBefore: Int64?
    /// The user asked to stop once the current item is done.
    public var stopRequested = false

    public init(items: [Item], freeBefore: Int64? = nil) {
        self.items = items
        self.freeBefore = freeBefore
    }

    /// These are branches: they free nothing and have a sheet of their own.
    public var isBranches: Bool { items.contains(where: \.isBranch) }
    public var current: Item? { items.first { $0.id == currentID } }
    public var doneCount: Int { outcomes.count }
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    /// 0…1 of the bytes to free that are freed.
    public var fraction: Double {
        let total = totalBytes
        return total > 0 ? min(1, Double(freed) / Double(total)) : Double(doneCount) / Double(max(1, items.count))
    }

    /// One line per section that has items in this clean, biggest first.
    public var steps: [SectionStep] {
        Self.steps(items: items, outcomes: outcomes, currentID: currentID, ended: false)
    }

    /// A section is running only while it holds the item being removed. One left
    /// part-way waits while the clean runs; once it ended, it shows what happened.
    static func steps(items: [Item], outcomes: [String: ItemOutcome], currentID: String?, ended: Bool) -> [SectionStep] {
        let bySection = Dictionary(grouping: items, by: \.section)
        return bySection.map { section, list in
            var removed = 0, failed = 0, skipped = 0
            var freed: Int64 = 0
            for item in list {
                switch outcomes[item.id] {
                case .removed(let r):
                    removed += 1
                    freed += r.bytes
                case .failed: failed += 1
                case .skipped: skipped += 1
                case nil: break
                }
            }
            let finished = removed + failed + skipped
            let status: StepStatus
            if list.contains(where: { $0.id == currentID }) {
                status = .running
            } else if finished == 0 || (finished < list.count && !ended) {
                status = .waiting
            } else if failed > 0 {
                status = .partlyFailed
            } else if removed == 0 {
                status = .kept
            } else {
                status = .done
            }
            return SectionStep(section: section, status: status, done: finished, total: list.count,
                               bytes: list.reduce(0) { $0 + $1.bytes }, freed: freed)
        }
        .sorted { ($0.bytes, $1.section.rawValue) > ($1.bytes, $0.section.rawValue) }
    }
}

/// A clean that ended.
public struct CleanSummary: Hashable, Sendable {
    public var items: [Item]
    public var outcomes: [String: ItemOutcome]
    /// Everything mobclean reported, merged over the items.
    public var result: CleanResult
    /// The user stopped it: the items with no outcome were not tried.
    public var stopped: Bool
    /// Why it ended early, when mobclean itself could not run.
    public var error: String?
    /// What mobclean printed on standard error for an item that failed, by id.
    public var logs: [String: String]
    /// The item mobclean was removing when it died, if any: part of it may be gone.
    public var halfway: String?

    public init(items: [Item], outcomes: [String: ItemOutcome], result: CleanResult, stopped: Bool = false, error: String? = nil,
                logs: [String: String] = [:], halfway: String? = nil) {
        self.items = items
        self.outcomes = outcomes
        self.result = result
        self.stopped = stopped
        self.error = error
        self.logs = logs
        self.halfway = halfway
    }

    /// The failures, with what mobclean printed, for "Show Log".
    public var logText: String {
        failedItems.map { f in
            var text = "\(f.item.name) (\(f.item.id)): \(f.error)"
            if let log = logs[f.item.id], !log.isEmpty { text += "\n" + log }
            return text
        }
        .joined(separator: "\n\n") + (error.map { "\n\n" + $0 } ?? "") + (logs[""].map { "\n" + $0 } ?? "")
    }

    /// These were branches: they free nothing and have a sheet of their own.
    public var isBranches: Bool { items.contains(where: \.isBranch) }

    /// Branches left alone, with what changed since the scan.
    public var skippedBranches: [(item: Item, skip: CleanResult.Skipped)] {
        skippedItems.map { item, reason in
            (item, result.skipped.first { $0.id == item.id } ?? .init(id: item.id, name: item.name, reason: reason))
        }
    }

    public var removedCount: Int { result.removed.count }
    public var failedItems: [(item: Item, error: String)] {
        items.compactMap { item in
            if case .failed(let e) = outcomes[item.id] { return (item, e) }
            return nil
        }
    }

    public var skippedItems: [(item: Item, reason: String)] {
        items.compactMap { item in
            if case .skipped(let r) = outcomes[item.id] { return (item, r) }
            return nil
        }
    }

    public var notTried: [Item] { items.filter { outcomes[$0.id] == nil } }

    /// Something needs the user: an item failed, or mobclean could not run.
    public var needsAttention: Bool { error != nil || !failedItems.isEmpty }

    public var steps: [SectionStep] { CleanProgress.steps(items: items, outcomes: outcomes, currentID: nil, ended: true) }
}
