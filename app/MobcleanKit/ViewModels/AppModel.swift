import Foundation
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
    /// How long the last finished scan took.
    public private(set) var lastScanDuration: Duration?
    /// The scan finished and the user has not looked at it yet.
    public private(set) var scanJustFinished = false
    /// Sections the running scan has reached, in order.
    public private(set) var scanSectionsReached: [SidebarSection] = []
    public private(set) var disk: DiskSpace?
    public private(set) var history: [HistoryRecord] = []
    /// Items ticked for cleaning. A scan ticks every REMOVE item; REVIEW items only
    /// when the user ticks them.
    public private(set) var checked: Set<String> = []
    /// REMOVE items the user unticked. They stay unticked in later scans; REVIEW
    /// ticks do not carry over, so a new scan never picks more than the user saw.
    private var unticked: Set<String> = []
    public var section: SidebarSection = .overview
    /// The item shown in the detail pane, per section.
    public var focused: [SidebarSection: String] = [:]

    private var scanTask: Task<Void, Never>?
    /// Which scan is current: progress from an older, cancelled one is dropped.
    private(set) var scanGeneration = 0
    /// The state before the running scan, put back when it is cancelled.
    private var stateBeforeScan: ScanState = .idle
    private var cleanTask: Task<Void, Never>?

    public init(scanner: any ScannerClient, options: ScanOptions = ScanOptions()) {
        self.scanner = scanner
        self.options = options
    }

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
        scanJustFinished = false
        var opts = options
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
        if disk == nil { disk = await scanner.diskSpace() }
        do {
            let result = try await scanner.scan(options: opts) { [weak self] p in
                Task { @MainActor in self?.receive(p, generation: generation) }
            }
            guard !Task.isCancelled, isScanning, generation == scanGeneration else { return }
            lastScanOptions = opts
            scanFailedForMissingCLI = false
            previousReport = report
            report = result
            checked = Set(result.items.filter { $0.verdict == .remove && !unticked.contains($0.id) }.map(\.id))
            focused = [:]
            lastScanDuration = .seconds(Date().timeIntervalSince(start))
            scanState = .finished(result)
            scanJustFinished = true
            problemsDismissed = false
        } catch {
            guard !Task.isCancelled, isScanning, generation == scanGeneration else { return }
            scanFailedForMissingCLI = error as? ScannerError == .cliNotFound
            scanState = .failed(message: Self.message(error), log: Self.log(error))
        }
        await refreshDiskAndHistory()
    }

    func receive(_ p: ScanProgress, generation: Int) {
        guard isScanning, generation == scanGeneration else { return }
        scanState = .scanning(p)
        if let s = p.section, !scanSectionsReached.contains(s) { scanSectionsReached.append(s) }
    }

    /// One line per category while scanning: done, running or waiting.
    public var scanSteps: [SectionStep] {
        let current = scanSectionsReached.last
        let progress: ScanProgress? = if case .scanning(let p) = scanState { p } else { nil }
        return SidebarSection.categories.filter { $0 != .agent }.map { s in
            if s == current {
                return SectionStep(section: s, status: .running, done: progress?.done ?? 0, total: progress?.total ?? 0)
            }
            return SectionStep(section: s, status: scanSectionsReached.contains(s) ? .done : .waiting)
        }
    }

    /// The user has seen the finished scan.
    public func acknowledgeScan() { scanJustFinished = false }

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

    /// The item in the detail pane: the one picked, or the first.
    public func focusedItem(in section: SidebarSection) -> Item? {
        let list = items(in: section)
        return list.first { $0.id == focused[section] } ?? list.first
    }

    /// The ticked REMOVE items: what "Clean" in the menu bar takes. A REMOVE item the
    /// user unticked is left out.
    public var safeItems: [Item] { checkedItems().filter { $0.verdict == .remove } }

    // MARK: Clean

    /// Starts removing exactly these items, one at a time, biggest first. KEEP items never go.
    public func startClean(_ items: [Item]) {
        let picked = items.filter(\.isSelectable).sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
        guard !picked.isEmpty, canClean else { return }
        scanJustFinished = false
        cleanState = .cleaning(CleanProgress(items: picked, freeBefore: disk?.free))
        cleanTask = Task { await runClean() }
    }

    /// Removes the items and waits for it to end.
    public func clean(_ items: [Item]) async {
        startClean(items)
        await cleanTask?.value
    }

    /// Stops once the item being removed is done. An item is never stopped halfway.
    public func stopCleanAfterCurrentItem() {
        guard case .cleaning(var p) = cleanState else { return }
        p.stopRequested = true
        cleanState = .cleaning(p)
    }

    private func runClean() async {
        guard case .cleaning(var p) = cleanState else { return }
        var merged = CleanResult()
        var fatal: String?
        var logs: [String: String] = [:]
        // The scan just fetched: each clean re-reads the repositories without fetching
        // again, with the folders and prefixes the scan used.
        var opts = lastScanOptions ?? options
        opts.noFetch = true
        var threw = false
        for item in p.items {
            syncStop(&p)
            if p.stopRequested { break }
            p.currentID = item.id
            cleanState = .cleaning(p)
            do {
                let r = try await scanner.clean(ids: [item.id], options: opts)
                merged.removed += r.removed
                merged.failed += r.failed
                merged.skipped += r.skipped
                merged.freedBytes += r.freedBytes
                if merged.freeBefore == 0 { merged.freeBefore = r.freeBefore }
                if r.freeAfter != 0 { merged.freeAfter = r.freeAfter }
                p.outcomes[item.id] = Self.outcome(of: item, in: r)
                p.freed += r.freedBytes
            } catch {
                threw = true
                let message = Self.message(error)
                p.outcomes[item.id] = .failed(message)
                if !Self.log(error).isEmpty { logs[item.id] = Self.log(error) }
                merged.failed.append(.init(id: item.id, name: item.name, error: message))
                // mobclean could not run at all: the next items would fail the same way.
                if error as? ScannerError == .cliNotFound {
                    fatal = message
                    p.currentID = nil
                    break
                }
            }
            p.currentID = nil
            syncStop(&p)
            cleanState = .cleaning(p)
        }
        let removedIDs = Set(merged.removed.map(\.id))
        if var r = report {
            r.items.removeAll { removedIDs.contains($0.id) }
            report = r
            if case .finished = scanState { scanState = .finished(r) }
        }
        checked.subtract(removedIDs)
        let stopped = p.stopRequested && p.outcomes.count < p.items.count
        cleanState = .finished(CleanSummary(items: p.items, outcomes: p.outcomes, result: merged, stopped: stopped,
                                            error: fatal, logs: logs))
        if threw && fatal == nil {
            // mobclean died while removing an item: part of it may be gone, so the
            // lists are read again. The clean's summary stays on screen.
            await scan()
            // The user didn't ask for this scan: it is not news for the menu bar.
            acknowledgeScan()
        } else {
            await refreshDiskAndHistory()
        }
    }

    /// Picks up a stop the user asked for while an item was being removed.
    private func syncStop(_ p: inout CleanProgress) {
        if case .cleaning(let latest) = cleanState { p.stopRequested = latest.stopRequested }
    }

    static func outcome(of item: Item, in r: CleanResult) -> ItemOutcome {
        if let removed = r.removed.first(where: { $0.id == item.id }) { return .removed(removed) }
        if let failed = r.failed.first(where: { $0.id == item.id }) { return .failed(failed.error) }
        if let skipped = r.skipped.first(where: { $0.id == item.id }) { return .skipped(skipped.reason) }
        return .failed(r.error ?? "mobclean did not say what happened to it.")
    }

    /// Items waiting for the user to confirm them in the clean sheet.
    public private(set) var pendingConfirmation: [Item]?
    /// The clean sheet stays open from the confirmation to the result.
    public var showsCleanSheet = false

    /// Asks the main window to confirm cleaning these items.
    public func requestCleanConfirmation(of items: [Item]) {
        let picked = items.filter(\.isSelectable)
        guard !picked.isEmpty, canClean else { return }
        scanJustFinished = false
        pendingConfirmation = picked
        showsCleanSheet = true
    }

    /// What the confirmation sheet shows.
    public var confirmation: CleanConfirmation? {
        pendingConfirmation.map { CleanConfirmation(items: $0, freeBefore: disk?.free) }
    }

    /// The user confirmed: the sheet goes on to show the progress.
    public func confirmClean() {
        guard let items = pendingConfirmation else { return }
        pendingConfirmation = nil
        startClean(items)
    }

    /// Closes the clean sheet. Cleaning goes on in the menu bar; a finished clean is put away.
    public func closeCleanSheet() {
        pendingConfirmation = nil
        showsCleanSheet = false
        if case .finished = cleanState { dismissClean() }
    }

    /// The scan's problems were seen: the results are shown.
    public private(set) var problemsDismissed = false
    public func dismissProblems() { problemsDismissed = true }

    /// Back to the last results, once the user has seen how the clean went.
    public func dismissClean() {
        if !isCleaning { cleanState = .idle }
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    static func log(_ error: Error) -> String {
        if case .failed(_, _, let log) = error as? ScannerError { return log }
        return ""
    }
}
