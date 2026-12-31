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
    /// The step mobclean is on while it reads everything again, before the first removal.
    public var check: ScanProgress?
    /// The removals began.
    public var isRemoving = false
    /// How many mobclean is removing: the picked items its re-check let through.
    public var removing: Int?
    /// And what they hold.
    public var removingBytes: Int64?
    /// The size of each item whose removal began, as the re-check measured it, by id.
    var startedBytes: [String: Int64] = [:]
    public var freed: Int64 = 0
    /// Free space when the clean started, when known.
    public var freeBefore: Int64?
    /// The user asked to stop once the current item is done.
    public var stopRequested = false

    public init(items: [Item], freeBefore: Int64? = nil) {
        self.items = items
        self.freeBefore = freeBefore
    }

    /// Takes one of the CLI's events. False when it says nothing about these items.
    mutating func receive(_ e: ScanProgress) -> Bool {
        switch e.event {
        case "phase_start" where !isRemoving:
            check = e
            return true
        case "clean_start":
            (check, isRemoving, removing, removingBytes) = (nil, true, e.total, e.bytes)
            return true
        case "measuring":
            // No item is done, but more of one was read. Like `measured`, it can come late:
            // it must belong to this clean's measuring, and count further.
            guard let check, check.phase == e.phase, check.total == e.total, (e.done ?? 0) >= (check.done ?? 0),
                  (e.countedBytes ?? 0) > (check.countedBytes ?? 0) else { return false }
            self.check = e
            return true
        default: break
        }
        guard let id = e.id, let item = items.first(where: { $0.id == id }) else { return false }
        switch e.event {
        case "measured":
            // Each event hops to the main actor on its own: one can come late, even from an
            // earlier clean of the same items. It must belong to the measuring this clean
            // started, and count further.
            guard let check, check.phase == e.phase, check.total == e.total, (e.done ?? 0) > (check.done ?? 0) else { return false }
            self.check = e
            return true
        case "item_started":
            (check, isRemoving) = (nil, true)
            currentID = id
            startedBytes[id] = e.bytes
            return true
        case "item_removed":
            let bytes = e.bytes ?? item.bytes
            outcomes[id] = .removed(.init(id: id, name: e.name ?? "", bytes: bytes))
            freed += bytes
        case "item_failed": outcomes[id] = .failed(e.error ?? "")
        case "item_skipped": outcomes[id] = .skipped(e.error ?? "")
        default: return false
        }
        if currentID == id { currentID = nil }
        return true
    }

    /// These are branches: they free nothing and have a sheet of their own.
    public var isBranches: Bool { items.hasBranches }
    public var current: Item? { items.first { $0.id == currentID } }
    public var doneCount: Int { outcomes.count }

    /// What is being run now, in words.
    public var activity: String {
        if stopRequested, current == nil { return kitString("Stopping…") }
        let total = removing ?? items.count
        if let current {
            let position = min(doneCount + 1, total)
            return isBranches ? kitString("Deleting \(position) of \(total): \(current.name)")
                : kitString("Removing \(position) of \(total): \(current.name)")
        }
        if isRemoving {
            if doneCount >= total { return kitString("Finishing…") }
            return isBranches ? kitString("Deleting…") : kitString("Removing…")
        }
        guard let check else { return kitString("Starting…") }
        let step = switch check.phase {
        case "processes": kitString("Checking what is running")
        case "fetch": kitString("Fetching repositories")
        case "pull_requests": kitString("Reading pull requests")
        case "branches": kitString("Reading branches")
        case "worktrees": kitString("Reading worktrees")
        case "leftovers": kitString("Looking for leftover folders")
        case "emulators": kitString("Reading Android emulators")
        case "simulators": kitString("Reading iOS simulators")
        case "deriveddata", "xcode": kitString("Reading Xcode data")
        case "build_caches": kitString("Reading build caches")
        case "measure": kitString("Measuring sizes")
        default: kitString("Checking everything again")
        }
        if let done = check.done, let total = check.total {
            let count = step + " · " + kitString("\(done) of \(total)")
            return check.counted.map { count + " · " + $0 } ?? count
        }
        guard let repo = check.repo else { return step + "…" }
        return step + " · " + (repo as NSString).lastPathComponent
    }
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    /// 0…1 of what the bar shows: the sizes measured, then what is freed. Nil while there
    /// is nothing to count.
    public var activityFraction: Double? {
        if isRemoving { return fraction }
        // Full would look like the end of the clean, and it only begins.
        guard let measured = measuredFraction, measured < 1 else { return nil }
        return measured
    }

    /// How far the measuring is. By the bytes counted, of what the scan found, when mobclean
    /// says them: one big item takes longer than many empty ones, and a count of items would
    /// stand still for as long as it is read. Else by the items measured: when mobclean measures
    /// only some of the items (a simulator's size is known, the re-check left one out), what the
    /// scan found for all of them is more than it will count.
    private var measuredFraction: Double? {
        let measurable = items.count { !SidebarSection.isBranch($0.category) }
        guard let counted = check?.countedBytes, check?.total == measurable, totalBytes > 0 else { return check?.fraction }
        return min(1, Double(counted) / Double(totalBytes))
    }

    /// What there is to free: what the re-check let through, once it is known.
    public var bytesToFree: Int64 { removingBytes ?? totalBytes }

    /// What this clean is expected to free by its end: what there is to free, without what
    /// failed or was skipped. Once a stop is asked for, only the item being removed is still to come.
    public var expectedFreed: Int64 {
        if stopRequested { return freed + (current.map(measuredBytes) ?? 0) }
        let left = items.reduce(Int64(0)) { sum, item in
            switch outcomes[item.id] {
            case .failed, .skipped: sum + measuredBytes(item)
            case .removed, nil: sum
            }
        }
        return max(freed, bytesToFree - left)
    }

    /// An item's size as the re-check measured it, which `removingBytes` adds up.
    private func measuredBytes(_ item: Item) -> Int64 { startedBytes[item.id] ?? item.bytes }
    /// About how much space is free when this clean ends, when known.
    public var freeAfter: Int64? { freeBefore.map { $0 + expectedFreed } }

    /// 0…1 of the bytes to free that are freed.
    public var fraction: Double {
        let total = bytesToFree
        return total > 0 ? min(1, Double(freed) / Double(total)) : min(1, Double(doneCount) / Double(max(1, removing ?? items.count)))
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

    /// A clean that gave its result. The result is the record: every item it names gets
    /// its outcome from it.
    init(items: [Item], result: CleanResult) {
        let notReached = Set(result.notReached.map(\.id))
        var outcomes: [String: ItemOutcome] = [:]
        for item in items where !notReached.contains(item.id) { outcomes[item.id] = Self.outcome(of: item, in: result) }
        self.init(items: items, outcomes: outcomes, result: result, stopped: result.stopped)
    }

    /// A clean that could not run, or died: what its events said is all there is.
    @MainActor
    init(interrupted progress: CleanProgress, by error: Error) {
        var p = progress
        let halfway = p.currentID
        if let halfway { p.outcomes[halfway] = .failed(kitString("mobclean stopped while removing it: part of it may be gone.")) }
        let removed = p.outcomes.compactMap { _, o -> CleanResult.Removed? in if case .removed(let r) = o { r } else { nil } }
        let log = AppModel.log(error)
        self.init(items: p.items, outcomes: p.outcomes,
                  result: CleanResult(removed: removed, freedBytes: p.freed, freeBefore: p.freeBefore ?? 0),
                  stopped: false, error: AppModel.message(error), logs: log.isEmpty ? [:] : [halfway ?? "": log], halfway: halfway)
    }

    static func outcome(of item: Item, in r: CleanResult) -> ItemOutcome {
        if let removed = r.removed.first(where: { $0.id == item.id }) { return .removed(removed) }
        if let failed = r.failed.first(where: { $0.id == item.id }) { return .failed(failed.error) }
        if let skipped = r.skipped.first(where: { $0.id == item.id }) { return .skipped(skipped.reason) }
        return .failed(r.error ?? kitString("mobclean did not say what happened to it."))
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
    public var isBranches: Bool { items.hasBranches }

    /// Branches left alone, with what changed since the scan.
    public var skippedBranches: [(item: Item, skip: CleanResult.Skipped)] {
        skippedItems.map { item, reason in
            (item, result.skipped.first { $0.id == item.id } ?? .init(id: item.id, name: item.name, reason: reason))
        }
    }

    /// Only the items that were tried; nil when none was, as when the CLI couldn't run at all.
    var tried: CleanSummary? {
        let said = !(result.removed.isEmpty && result.failed.isEmpty && result.skipped.isEmpty)
        guard !outcomes.isEmpty, result.error == nil || said else { return nil }
        var s = self
        s.items.removeAll { outcomes[$0.id] == nil }
        s.result.notReached = []
        s.result.stopped = false
        s.stopped = false
        return s
    }

    /// This clean and the one that came after it, of other items, as one. How it ended is how
    /// the later one did; what went wrong in this one stays in its items' outcomes.
    func followed(by next: CleanSummary) -> CleanSummary {
        var s = next
        s.items = items + next.items
        s.outcomes.merge(outcomes) { new, _ in new }
        s.result.removed = result.removed + next.result.removed
        s.result.failed = result.failed + next.result.failed
        s.result.skipped = result.skipped + next.result.skipped
        s.result.freedBytes += result.freedBytes
        if result.freeBefore > 0 { s.result.freeBefore = result.freeBefore }
        s.logs.merge(logs) { new, _ in new }
        return s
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
