import Foundation
import os
import Observation

/// Where the last scan stands.
public enum ScanState: Hashable, Sendable {
    case idle
    case scanning(ScanProgress?)
    case finished(ScanReport)
    /// `log` is what the CLI printed, for "Show Scan Log".
    case failed(message: String, log: String)
}

/// Where the last clean stands.
public enum CleanState: Hashable, Sendable {
    case idle
    case cleaning(CleanProgress)
    case finished(CleanSummary)
}

/// The state both surfaces show: the menu bar and the main window.
@MainActor
@Observable
public final class AppModel {
    public let scanner: any ScannerClient
    public var options: ScanOptions
    public private(set) var scanState: ScanState = .idle
    public private(set) var cleanState: CleanState = .idle
    /// The last report that finished, kept while a new scan runs or after one fails.
    public private(set) var report: ScanReport? {
        didSet { summary = report.map(ReportSummary.init) }
    }
    /// The report before it, to say what changed.
    public private(set) var previousReport: ScanReport? {
        didSet { previousSummary = previousReport.map(ReportSummary.init) }
    }
    /// The figures of `report` and `previousReport`, worked out once per report.
    public private(set) var summary: ReportSummary?
    private var previousSummary: ReportSummary?
    /// The options the last finished scan ran with; cleans pass the same ones.
    public private(set) var lastScanOptions: ScanOptions?
    /// The last scan failed because the CLI is missing: skipping `git fetch` can't help.
    public private(set) var scanFailedForMissingCLI = false
    /// Told when a scan finishes, with its report: the app's notices hang on it.
    public var onScanFinished: (@MainActor (ScanReport) -> Void)?
    /// When the last scan started, whether it finished or not: background scans wait
    /// from it, so a failed scan doesn't stop them.
    public private(set) var lastScanStarted: Date?
    /// How long the last finished scan took.
    public private(set) var lastScanDuration: Duration?
    /// The scan finished and the user has not looked at it yet.
    public private(set) var scanJustFinished = false
    /// Sections the running scan has reached, in order.
    public private(set) var scanSectionsReached: [SidebarSection] = []
    public private(set) var disk: DiskSpace?
    public private(set) var history: [HistoryRecord] = [] { didSet { regroupHistory() } }
    /// History grouped by clean, worked out when the history changes.
    public private(set) var historyGroups: [HistoryGroup] = []
    /// What History lists: the cleans, and what else agents asked for.
    public private(set) var historyEntries: [HistoryEntry] = []
    public private(set) var agentsFreed = AgentsFreed()
    /// Whose doings History shows, and only what can still be restored.
    public var historyFilter: HistoryFilter = .everything
    public var historyOnlyBackups = false
    /// Restores the CLI made but couldn't record, by removed record id.
    var restoredLocally: Set<String> = [] { didSet { regroupHistory() } }

    private func regroupHistory() {
        historyGroups = HistoryGroup.groups(history, restoredLocally: restoredLocally)
        historyEntries = HistoryEntry.entries(history, groups: historyGroups)
        agentsFreed = AgentsFreed(history)
    }
    /// Items ticked for cleaning. A scan ticks every REMOVE item; REVIEW items only
    /// when the user ticks them.
    public private(set) var checked: Set<String> = []
    /// REMOVE items the user unticked. They stay unticked in later scans; REVIEW
    /// ticks do not carry over, so a new scan never picks more than the user saw.
    private var unticked: Set<String> = []
    public var section: SidebarSection = .overview
    /// History's restore or recreate, from asking to the result.
    public internal(set) var historyAction: HistoryAction = .idle
    /// The branch restored last: History says it is back, above the list.
    public internal(set) var restoredBranch: RestoreResult?
    /// Deleted branches restored since the app opened, by record id.
    var branchesRestoredNow: Set<String> = []
    /// An update's notes, when one was found: What's New shows them.
    public var whatsNew: ReleaseNotes?
    /// The item shown in the detail pane, per section.
    public var focused: [SidebarSection: String] = [:]

    private var scanTask: Task<Void, Never>?
    /// Which scan is current: progress from an older, cancelled one is dropped.
    private(set) var scanGeneration = 0
    /// The state before the running scan, put back when it is cancelled.
    private var stateBeforeScan: ScanState = .idle
    private var cleanTask: Task<Void, Never>?
    private var cleanStop: ProcessInterrupt?
    /// How far the scanning screen's steps went; they only move forward.
    public private(set) var scanStepIndex = -1

    /// The user's choices; when set, scans take their options from them.
    public let preferences: Preferences?
    /// Counts what happens, while the user shares usage data.
    @ObservationIgnored public var usage: UsageTracker?

    public init(scanner: any ScannerClient, options: ScanOptions = ScanOptions(), preferences: Preferences? = nil) {
        self.scanner = scanner
        self.options = options
        self.preferences = preferences
    }

    /// What the next scan is told: the preferences' options, or `options`.
    public var effectiveOptions: ScanOptions { preferences?.scanOptions ?? options }

    public var isScanning: Bool {
        if case .scanning = scanState { return true }
        return false
    }

    public var isCleaning: Bool {
        if case .cleaning = cleanState { return true }
        return false
    }

    /// Cleaning waits for a fresh scan, so nothing is removed on old information.
    public var canClean: Bool {
        if case .finished = scanState { return !isCleaning }
        return false
    }

    // MARK: Scan

    /// Starts a scan, unless a scan or a clean is running.
    public func startScan(noFetch: Bool = false) {
        guard !isScanning, !isCleaning else { return }
        stateBeforeScan = scanState
        scanGeneration += 1
        scanState = .scanning(nil)
        scanSectionsReached = []
        scanStepIndex = -1
        scanJustFinished = false
        var opts = effectiveOptions
        opts.noFetch = opts.noFetch || noFetch
        let generation = scanGeneration
        scanTask = Task { await runScan(opts, generation: generation) }
    }

    /// Scans and waits for it to end.
    public func scan(noFetch: Bool = false) async {
        startScan(noFetch: noFetch)
        await scanTask?.value
    }

    /// Stops the running scan. Everything goes back to how it was before it.
    public func cancelScan() {
        guard isScanning else { return }
        scanTask?.cancel()
        scanGeneration += 1
        scanState = stateBeforeScan
    }

    private func runScan(_ opts: ScanOptions, generation: Int) async {
        let start = Date()
        lastScanStarted = start
        preferences?.lastScanAt = start
        if disk == nil { disk = await scanner.diskSpace() }
        do {
            let result = try await scanner.scan(options: opts) { [weak self] p in
                Task { @MainActor in self?.receive(p, generation: generation) }
            }
            guard !Task.isCancelled, isScanning, generation == scanGeneration else { return }
            lastScanOptions = opts
            scanFailedForMissingCLI = false
            previousReport = report
            let adjusted = Self.applyingChoices(result, tieDevicesToTasks: preferences?.tieDevicesToTasks ?? true,
                                                gitHub: preferences?.gitHub ?? .cli)
            report = adjusted
            checked = Set(adjusted.items.filter { $0.verdict == .remove && !unticked.contains($0.id) }.map(\.id))
            // A confirmation left open shows the scan before this one: what changed leaves it.
            if let shown = pendingConfirmation {
                let still = stillAsShown(shown)
                pendingConfirmation = still.isEmpty ? nil : still
                if still.isEmpty { showsCleanSheet = false }
            }
            focused = [:]
            let seconds = Date().timeIntervalSince(start)
            lastScanDuration = .seconds(seconds)
            scanState = .finished(adjusted)
            scanJustFinished = true
            if let summary { usage?.track(.scanFinished(summary, problems: adjusted.problems.count, seconds: Int(seconds))) }
            onScanFinished?(adjusted)
            problemsDismissed = false
        } catch {
            guard !Task.isCancelled, isScanning, generation == scanGeneration else { return }
            scanFailedForMissingCLI = error as? ScannerError == .cliNotFound
            usage?.track(.scanFailed(missingCommand: scanFailedForMissingCLI))
            scanState = .failed(message: Self.message(error), log: Self.log(error))
        }
        await refreshDiskAndHistory()
    }

    func receive(_ p: ScanProgress, generation: Int) {
        guard isScanning, generation == scanGeneration else { return }
        if case .scanning(let shown) = scanState, p.isBehind(shown) { return }
        scanState = .scanning(p)
        if let s = p.section, !scanSectionsReached.contains(s) { scanSectionsReached.append(s) }
        if let step = p.step, let i = ScanStep.allCases.firstIndex(of: step), i > scanStepIndex { scanStepIndex = i }
    }

    /// One line per category while scanning: done, running or waiting.
    public var scanSteps: [SectionStep] {
        // Branches take no space, so they have no step here: theirs shows as the worktrees'.
        let reached = scanSectionsReached.last
        let current = reached == .branches && !scanSectionsReached.contains(.worktrees) ? .worktrees : reached
        let progress: ScanProgress? = if case .scanning(let p) = scanState { p } else { nil }
        return SidebarSection.sized.filter { $0 != .agent }.map { s in
            if s == current {
                return SectionStep(section: s, status: .running, done: progress?.done ?? 0, total: progress?.total ?? 0)
            }
            return SectionStep(section: s, status: scanSectionsReached.contains(s) ? .done : .waiting)
        }
    }

    /// The user has seen the finished scan.
    public func acknowledgeScan() { scanJustFinished = false }

    public func refreshDisk() async {
        disk = await scanner.diskSpace()
    }

    public func refreshDiskAndHistory() async {
        disk = await scanner.diskSpace()
        if let h = try? await scanner.history() { history = h }
    }

    /// Everything mobclean freed, by the history.
    public var freedWithMobclean: Int64 {
        history.filter { $0.event == .removed }.reduce(0) { $0 + $1.bytes }
    }

    // MARK: Selection

    public func isChecked(_ item: Item) -> Bool { item.isSelectable && checked.contains(item.id) }

    public func toggle(_ item: Item) {
        setChecked(item, !isChecked(item))
    }

    public func setChecked(_ item: Item, _ on: Bool) {
        guard item.isSelectable else { return }
        if on {
            checked.insert(item.id)
            unticked.remove(item.id)
        } else {
            checked.remove(item.id)
            if item.verdict == .remove { unticked.insert(item.id) }
        }
    }

    /// The ticked items, in a section or everywhere.
    public func checkedItems(in section: SidebarSection? = nil) -> [Item] {
        guard let report else { return [] }
        let list = section.map { report.items(in: $0) } ?? report.items
        return list.filter { isChecked($0) }
    }

    public func items(in section: SidebarSection, filter: Verdict? = nil) -> [Item] {
        let list = report?.items(in: section) ?? []
        return filter.map { f in list.filter { $0.verdict == f } } ?? list
    }

    /// The item in the detail pane: the one picked, or the first, among the items the
    /// verdict filter shows.
    public func focusedItem(in section: SidebarSection, filter: Verdict? = nil) -> Item? {
        let list = items(in: section, filter: filter)
        return list.first { $0.id == focused[section] } ?? list.first
    }

    /// The ticked REMOVE items: what "Clean" in the menu bar takes. A REMOVE item the
    /// user unticked is left out, and so is every branch: those go only by their own delete.
    public var safeItems: [Item] { checkedItems().filter { $0.verdict == .remove && !$0.isBranch } }

    // MARK: Clean

    /// Starts removing exactly these items. KEEP items never go.
    public func startClean(_ items: [Item]) {
        let picked = items.cleanable.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
        guard !picked.isEmpty, canClean else { return }
        scanJustFinished = false
        let stop = ProcessInterrupt()
        cleanStop = stop
        cleanState = .cleaning(CleanProgress(items: picked, freeBefore: disk?.free))
        cleanTask = Task { await runClean(stop: stop) }
    }

    /// Removes the items and waits for it to end.
    public func clean(_ items: [Item]) async {
        startClean(items)
        await cleanTask?.value
    }

    /// Stops once the item being removed is done: mobclean gets SIGTERM, finishes that
    /// item and skips the rest. An item is never stopped halfway.
    public func stopCleanAfterCurrentItem() {
        guard case .cleaning(var p) = cleanState, !p.stopRequested else { return }
        p.stopRequested = true
        cleanState = .cleaning(p)
        cleanStop?.request()
    }

    func receiveClean(_ e: ScanProgress) {
        guard case .cleaning(var p) = cleanState, p.receive(e) else { return }
        cleanState = .cleaning(p)
    }

    private func runClean(stop: ProcessInterrupt) async {
        guard case .cleaning(let start) = cleanState else { return }
        // The scan just fetched: the clean re-reads the repositories without fetching
        // again, with the folders and prefixes the scan used.
        var opts = lastScanOptions ?? effectiveOptions
        opts.noFetch = true
        // Only deleting branches needs them read again.
        opts.noBranches = !start.items.hasBranches
        // What the sheet said about branches is what happens: today's choice.
        opts.keepBranches = effectiveOptions.keepBranches
        // A branch the user chose to always keep since the scan is kept.
        opts.alwaysKeep = effectiveOptions.alwaysKeep
        let items = start.items
        let summary: CleanSummary
        var rescan = false
        // Set once this clean returned: a step of it that hops over later is not about
        // a clean that came after. Its events about items are told apart by their ids.
        let over = OSAllocatedUnfairLock(initialState: false)
        defer { over.withLock { $0 = true } }
        do {
            // What the user was shown goes with each id: the scan `clean` starts with skips
            // an item whose verdict or reason is another one by then.
            let r = try await scanner.clean(ids: items.map { ApprovedItem($0)?.argument ?? $0.cleanID }, options: opts, stop: stop) { [weak self] e in
                Task { @MainActor in
                    if e.id == nil, over.withLock({ $0 }) { return }
                    self?.receiveClean(e)
                }
            }
            summary = CleanSummary(items: items, result: r)
        } catch {
            // mobclean could not run, or died: what its events said is all there is.
            var p = start
            if case .cleaning(let latest) = cleanState { p = latest }
            summary = CleanSummary(interrupted: p, by: error)
            // If anything was touched, the lists are read again; the summary stays on screen.
            rescan = !summary.outcomes.isEmpty
        }
        dropRemoved(Set(summary.result.removed.map(\.id)))
        if summary.isBranches {
            // A branch that changed is offered again only as the next scan finds it.
            checked.subtract(summary.skippedItems.map(\.item.id))
            if let r = report { update(Self.applyingSkips(summary.result.skipped, to: r)) }
            // The sheet is the only place that says how it went.
            showsCleanSheet = true
        }
        cleanStop = nil
        usage?.track(.cleanFinished(summary, by: .user))
        cleanState = .finished(summary)
        if rescan {
            await scan()
            // The user didn't ask for this scan: it is not news for the menu bar.
            acknowledgeScan()
        } else {
            await refreshDiskAndHistory()
        }
    }

    private func dropRemoved(_ ids: Set<String>) {
        if var r = report, r.items.contains(where: { ids.contains($0.id) }) {
            r.items.removeAll { ids.contains($0.id) }
            update(r)
        }
        checked.subtract(ids)
    }

    /// Items went by a request of an agent, not by a clean of this model: the lists, the
    /// disk and the history follow.
    public func removedForAgent(_ ids: Set<String>) async {
        dropRemoved(ids)
        await refreshDiskAndHistory()
    }

    /// What a clean found out about the branches it skipped: one that is gone leaves the
    /// list, and one that changed is kept until a scan decides it again.
    static func applyingSkips(_ skipped: [CleanResult.Skipped], to report: ScanReport) -> ScanReport {
        var r = report
        r.items = r.items.compactMap { item in
            guard item.isBranch, let skip = skipped.first(where: { $0.id == item.id }) else { return item }
            var kept = item
            switch skip.reasonCode {
            case "not_found": return nil
            case "new_commit":
                kept.reasonCode = "branch_active"
                if let head = skip.head { kept.details?["head"] = .string(head) }
                if let date = skip.headDate { kept.details?["head_date"] = .string(date) }
            case "checked_out":
                kept.reasonCode = "checked_out"
                if let worktree = skip.worktree { kept.details?["worktree"] = .string(worktree) }
            case "kept": kept.reasonCode = skip.itemReasonCode
            default: return item
            }
            kept.verdict = .keep
            kept.reason = skip.reason
            return kept
        }
        return r
    }

    /// Replaces the last report with one changed by the user, not by a scan.
    func update(_ r: ScanReport) {
        report = r
        if case .finished = scanState { scanState = .finished(r) }
    }

    /// "Always Keep": branches of this name are never suggested again, starting now.
    public func alwaysKeep(_ item: Item) {
        guard item.isBranch, let preferences, var r = report else { return }
        preferences.addAlwaysKeep(item.name)
        r.items = r.items.map { other in
            guard other.isBranch, other.name == item.name, other.verdict != .keep else { return other }
            var kept = other
            kept.verdict = .keep
            kept.reason = "always kept"
            kept.reasonCode = "always_keep"
            checked.remove(other.id)
            return kept
        }
        update(r)
    }

    /// The user's choices applied to a report. With devices not tied to tasks, a device
    /// the CLI would remove because of its task (any `task_` code) is kept: the app only
    /// ever makes the CLI's verdicts safer, never riskier. With GitHub off by choice,
    /// the problems that say GitHub couldn't be read are not news.
    static func applyingChoices(_ report: ScanReport, tieDevicesToTasks: Bool, gitHub: GitHubMode = .cli) -> ScanReport {
        var r = report
        if gitHub == .none {
            r.problems.removeAll { $0.code == "gh_unavailable" || $0.code == "gh_missing" }
        }
        guard !tieDevicesToTasks else { return r }
        r.items = r.items.map { item in
            guard [.android, .ios].contains(item.section), item.verdict != .keep,
                  item.reasonCode?.hasPrefix("task_") == true else { return item }
            var kept = item
            kept.verdict = .keep
            kept.reason = kitString("tying devices to tasks is off")
            kept.reasonCode = "tasks_off"
            return kept
        }
        return r
    }

    /// Items waiting for the user to confirm them in the clean sheet.
    public private(set) var pendingConfirmation: [Item]?
    /// The clean sheet stays open from the confirmation to the result.
    public var showsCleanSheet = false

    /// Asks the main window to confirm cleaning these items.
    public func requestCleanConfirmation(of items: [Item]) {
        let picked = items.cleanable
        guard !picked.isEmpty, canClean else { return }
        scanJustFinished = false
        pendingConfirmation = picked
        showsCleanSheet = true
    }

    /// Of these items, the ones the newest scan still lists with the verdict and the reason
    /// the user was shown. Why: a scan can finish while a sheet waits, and `clean --id`
    /// removes whatever is named, review items too.
    func stillAsShown(_ items: [Item]) -> [Item] {
        let listed = Dictionary((report?.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return items.compactMap { shown in
            // cleanID: a branch that moved is at a commit the user was not shown.
            guard let now = listed[shown.id], now.verdict == shown.verdict, now.reasonCode == shown.reasonCode,
                  now.cleanID == shown.cleanID else { return nil }
            return now
        }
    }

    /// Tries again an item a clean could not remove, if it is still what that clean was asked.
    public func retryClean(_ item: Item) { startClean(stillAsShown([item])) }

    /// Whether trying it again would do anything: a newer scan may have changed or dropped it.
    public func canRetry(_ item: Item) -> Bool { canClean && !stillAsShown([item]).cleanable.isEmpty }

    /// What the confirmation sheet shows.
    public var confirmation: CleanConfirmation? {
        pendingConfirmation.map { CleanConfirmation(items: $0, freeBefore: disk?.free, keepsBranches: effectiveOptions.keepBranches) }
    }

    /// The user confirmed: the sheet goes on to show the progress.
    public func confirmClean() {
        guard let items = pendingConfirmation else { return }
        pendingConfirmation = nil
        startClean(stillAsShown(items))
        // A scan started meanwhile: nothing was cleaned, so the sheet has nothing to show.
        if !isCleaning { showsCleanSheet = false }
    }

    /// Closes the clean sheet. Cleaning goes on in the menu bar; a finished clean is put away.
    public func closeCleanSheet() {
        pendingConfirmation = nil
        showsCleanSheet = false
        if case .finished = cleanState { dismissClean() }
    }

    static func notIgnored(_ problems: [ScanProblem], ignored: [ScanProblem]) -> [ScanProblem] {
        let keys = Set(ignored.map(\.ignoreKey))
        return problems.filter { !keys.contains($0.ignoreKey) }
    }

    /// The report's problems but those the user ignores: what the scan screen and the
    /// sidebar show. The report itself keeps them all (the exported log lists them).
    public var shownProblems: [ScanProblem] {
        Self.notIgnored(report?.problems ?? [], ignored: preferences?.ignoredProblems ?? [])
    }

    /// Whether the user ignores this problem.
    public func isIgnored(_ problem: ScanProblem) -> Bool {
        preferences?.ignoredProblems.contains { $0.ignoreKey == problem.ignoreKey } ?? false
    }

    /// "Ignore": this problem, in this repository, is left out of the scan screen and the
    /// sidebar from now on. What the scan decided doesn't change: it already chose to
    /// keep what it couldn't be sure of. Only problems that leave more to review can be
    /// ignored (`canBeIgnored`).
    public func ignore(_ problem: ScanProblem) {
        guard let preferences, problem.canBeIgnored, !isIgnored(problem) else { return }
        preferences.ignoredProblems.append(problem)
    }

    /// Settings' "Stop Ignoring": the problem shows again, now if the last scan had it.
    public func stopIgnoring(_ problem: ScanProblem) {
        preferences?.ignoredProblems.removeAll { $0.ignoreKey == problem.ignoreKey }
    }

    /// The scan's problems were seen: the results are shown.
    public private(set) var problemsDismissed = false
    public func dismissProblems() { problemsDismissed = true }

    /// Back to the last results, once the user has seen how the clean went.
    public func dismissClean() {
        guard !isCleaning else { return }
        cleanState = .idle
        // The sheet shows a clean's progress and result: with none, it closes.
        if pendingConfirmation == nil { showsCleanSheet = false }
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    static func log(_ error: Error) -> String {
        if case .failed(_, _, let log) = error as? ScannerError { return log }
        return ""
    }
}
