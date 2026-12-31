import Foundation
import Testing
@testable import MobcleanKit

/// A scanner whose answers the test sets, and that can hold a call until released.
actor StubScanner: ScannerClient {
    var scanResult: Result<ScanReport, ScannerError> = .success(ScanReport(items: []))
    /// What clean answers per id. Missing: the item is removed.
    var cleanAnswers: [String: Result<CleanResult, ScannerError>] = [:]
    var progressEvents: [ScanProgress] = []
    var historyRecords: [HistoryRecord] = []
    var disk = DiskSpace(name: "Macintosh HD", free: 100_000_000_000, total: 1_000_000_000_000)
    /// What legal answers for the copy on this Mac and for the site; missing: it fails.
    var legalCopy: LegalDocument?
    var legalSite: LegalDocument?
    private(set) var legalCalls: [String] = []
    func set(legalCopy: LegalDocument?, legalSite: LegalDocument?) { (self.legalCopy, self.legalSite) = (legalCopy, legalSite) }

    func legal(_ text: LegalText, language: String, offline: Bool) async throws -> LegalDocument {
        legalCalls.append("\(text.rawValue) \(language) \(offline ? "offline" : "site")")
        guard var found = offline ? legalCopy : legalSite else { throw ScannerError.cliNotFound }
        found.text = text
        found.language = language
        return found
    }
    private(set) var cleanedIDs: [[String]] = []
    /// What clean was given, whole: ID[@COMMIT]=VERDICT:REASON.
    private(set) var cleanedArguments: [[String]] = []
    private(set) var cleanOptions: [ScanOptions] = []
    private(set) var scans = 0
    private(set) var scanOptions: [ScanOptions] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var holdScan = false
    private var holdClean = false
    private var items: [Item] = []

    func set(scan: Result<ScanReport, ScannerError>) {
        scanResult = scan
        if case .success(let r) = scan { items = r.items }
    }

    func set(clean id: String, _ answer: Result<CleanResult, ScannerError>) { cleanAnswers[id] = answer }
    func set(progress: [ScanProgress]) { progressEvents = progress }
    func set(history: [HistoryRecord]) { historyRecords = history }
    func holdNextScan() { holdScan = true }
    func holdNextClean() { holdClean = true }
    var isHolding: Bool { gate != nil }
    func release() { gate?.resume(); gate = nil }

    func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanReport {
        scanOptions.append(options)
        scans += 1
        progressEvents.forEach(progress)
        if holdScan {
            holdScan = false
            await withCheckedContinuation { gate = $0 }
        }
        return try scanResult.get()
    }

    /// Throws before removing anything (the CLI is missing), or after starting the
    /// first item (it died halfway).
    var cleanThrows: (error: ScannerError, afterStarting: Bool)?
    func stopThrowing() { cleanThrows = nil }
    func set(cleanThrows error: ScannerError, afterStarting: Bool) { cleanThrows = (error, afterStarting) }

    func clean(ids: [String], options: ScanOptions, stop: ProcessInterrupt?,
               progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult {
        cleanedArguments.append(ids)
        // The approval that goes with an id (=VERDICT:REASON) is kept apart.
        cleanedIDs.append(ids.map { String($0.prefix { $0 != "=" }) })
        cleanOptions.append(options)
        if let t = cleanThrows, !t.afterStarting { throw t.error }
        var result = CleanResult(freeBefore: disk.free)
        // ID@COMMIT names a branch; results name it by id.
        let ids = ids.map { String($0.prefix { $0 != "@" && $0 != "=" }) }
        for (i, id) in ids.enumerated() {
            if stop?.isRequested == true {
                result.stopped = true
                result.notReached = ids[i...].map { id in .init(id: id, name: id) }
                break
            }
            let item = items.first { $0.id == id }
            progress(ScanProgress(event: "item_started", phase: "clean", done: i, total: ids.count, id: id, name: item?.name, bytes: item?.bytes))
            if holdClean {
                holdClean = false
                await withCheckedContinuation { gate = $0 }
            }
            if let t = cleanThrows, t.afterStarting {
                if i == 1 { throw t.error }
            }
            if let answer = cleanAnswers[id] {
                let r = try answer.get()
                result.removed += r.removed
                result.failed += r.failed
                result.skipped += r.skipped
                if r.error != nil { result.error = r.error }
                for f in r.failed { progress(ScanProgress(event: "item_failed", phase: "clean", id: f.id, error: f.error)) }
                continue
            }
            if let item {
                result.removed.append(.init(id: item.id, name: item.name, bytes: item.bytes))
                result.freedBytes += item.bytes
                disk.free += item.bytes
                historyRecords.append(HistoryRecord(time: .now, itemID: item.id, category: "", name: item.name, bytes: item.bytes))
                progress(ScanProgress(event: "item_removed", phase: "clean", done: i + 1, total: ids.count, id: id, name: item.name, bytes: item.bytes))
            }
        }
        result.freeAfter = disk.free
        return result
    }

    private(set) var approvals: [(arguments: [String], agent: String, answers: RequestAnswer)] = []
    /// Runs right before a clean may start, as the wait for other work would.
    var beforeStart: (@Sendable () async -> Void)?
    func whenItsTurnComes(_ beforeStart: @escaping @Sendable () async -> Void) { self.beforeStart = beforeStart }
    func clean(approved: [ApprovedItem], answering answers: RequestAnswer, options: ScanOptions, stop: ProcessInterrupt?,
               mayStart: @escaping @Sendable () async -> Bool,
               progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult {
        await beforeStart?()
        guard await mayStart() else { throw ScannerError.notStarted }
        approvals.append((approved.map(\.argument), answers.agent, answers))
        return try await clean(ids: approved.map(\.id), options: options, stop: stop, progress: progress)
    }

    private(set) var recorded: [RequestRecord] = []
    func record(_ request: RequestRecord) async throws { recorded.append(request) }

    func history() async throws -> [HistoryRecord] { historyRecords }
    var recreateAnswer: Result<RecreateResult, ScannerError> = .failure(.fixture("none"))
    var restoreAnswer: Result<RestoreResult, ScannerError> = .failure(.fixture("none"))
    private(set) var restoreCalls: [(id: String, path: String?, branch: String?)] = []
    func set(recreate: Result<RecreateResult, ScannerError>) { recreateAnswer = recreate }
    func set(restore: Result<RestoreResult, ScannerError>) { restoreAnswer = restore }
    private(set) var broughtBack: [(id: String, answers: RequestAnswer?)] = []
    func recreate(id: String, answering answers: RequestAnswer?) async throws -> RecreateResult {
        broughtBack.append((id, answers))
        return try recreateAnswer.get()
    }
    func restore(id: String, path: String?, branch: String?, answering answers: RequestAnswer?) async throws -> RestoreResult {
        broughtBack.append((id, answers))
        restoreCalls.append((id, path, branch))
        return try restoreAnswer.get()
    }
    var copiesAnswer: Result<DeleteCopiesResult, ScannerError> = .success(DeleteCopiesResult())
    private(set) var copiesCalls: [[String]] = []
    func set(copies: Result<DeleteCopiesResult, ScannerError>) { copiesAnswer = copies }
    func deleteCopies(refs: [String]) async throws -> DeleteCopiesResult {
        copiesCalls.append(refs)
        return try copiesAnswer.get()
    }
    func diskSpace() async -> DiskSpace? { disk }
    var folderSummaries: [String: FolderSummary] = [:]
    var github = GitHubStatus(installed: true, signedIn: true, account: "octocat")
    func set(folders: [String: FolderSummary]) { folderSummaries = folders }
    func set(github: GitHubStatus) { self.github = github }
    func inspect(folder: String) async -> FolderSummary { folderSummaries[folder] ?? FolderSummary(exists: false, repositories: 0) }
    func gitHubStatus() async -> GitHubStatus { github }
    func tools() async -> ToolsStatus { ToolsStatus(xcode: "Xcode 27.3", androidSDK: nil, spotlight: false) }
    func cliVersion() async -> String? { "1.0.0" }
    var terminal: TerminalCommandStatus = .off
    func terminalCommand() async -> TerminalCommandStatus { terminal }
    var linkMark: String? = "app's"
    func set(linkMark: String?) { self.linkMark = linkMark }
    func terminalLinkMark(_ link: String) async -> String? { linkMark }
    /// Runs while the default link is being made, and counts the tries.
    var duringDefaultLink: (@Sendable () async -> Void)?
    func set(duringDefaultLink: @escaping @Sendable () async -> Void) { self.duringDefaultLink = duringDefaultLink }
    var defaultLinks = 0
    func linkTerminalCommandByDefault() async -> String? {
        defaultLinks += 1
        await duringDefaultLink?()
        guard terminal == .off else { return nil }
        terminal = .linked("/opt/homebrew/bin/mobclean")
        return "/opt/homebrew/bin/mobclean"
    }
    func setTerminalCommand(_ on: Bool, ownedLink: String?) async throws -> TerminalCommandStatus {
        if on, case .unavailable = terminal { throw TerminalCommandError.noWritableFolder }
        terminal = on ? .linked("/opt/homebrew/bin/mobclean") : .off
        return terminal
    }
    func set(terminal: TerminalCommandStatus) { self.terminal = terminal }
}

@MainActor
func eventually(_ condition: () async -> Bool) async throws {
    for _ in 0..<400 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("condition never became true")
}

@MainActor
@Suite("App model")
struct AppModelTests {
    func standard() throws -> ScanReport { try ScanReport.decode(Fixtures.data("standard", "scan.json")) }

    func scanned(_ report: ScanReport? = nil) async throws -> (AppModel, StubScanner) {
        let stub = StubScanner()
        await stub.set(scan: .success(try report ?? standard()))
        let model = AppModel(scanner: stub)
        await model.scan()
        return (model, stub)
    }

    @Test func scanTicksRemoveItemsOnly() async throws {
        let (model, _) = try await scanned()
        guard case .finished(let report) = model.scanState else { Issue.record("not finished"); return }
        #expect(model.report == report)
        let checked = model.checkedItems()
        #expect(!checked.isEmpty)
        #expect(checked.allSatisfy { $0.verdict == .remove })
        #expect(model.checkedItems(in: .worktrees).count == 4)
        #expect(model.safeItems.count == checked.count)
        #expect(model.scanJustFinished)
        #expect(model.lastScanDuration != nil)
        #expect(model.disk?.free == 100_000_000_000)
        #expect(model.canClean)
        model.acknowledgeScan()
        #expect(!model.scanJustFinished)
    }

    @Test func toggleReviewAndNeverKeep() async throws {
        let (model, _) = try await scanned()
        let review = try #require(model.items(in: .worktrees, filter: .review).first)
        let keep = try #require(model.items(in: .worktrees, filter: .keep).first)
        #expect(!model.isChecked(review))
        model.toggle(review)
        #expect(model.isChecked(review))
        model.toggle(review)
        #expect(!model.isChecked(review))
        model.setChecked(review, true)
        #expect(model.isChecked(review))
        model.setChecked(review, false)
        #expect(!model.isChecked(review))
        model.toggle(keep)
        model.setChecked(keep, true)
        #expect(!model.isChecked(keep))
    }

    @Test func focusedItemDefaultsToFirst() async throws {
        let model = AppModel(scanner: StubScanner())
        #expect(model.focusedItem(in: .worktrees) == nil)
        #expect(model.checkedItems().isEmpty)
        let (scannedModel, _) = try await scanned()
        #expect(scannedModel.focusedItem(in: .worktrees)?.name == "remove-compose-multiplatform")
        scannedModel.focused[.worktrees] = "wt-episode-parts"
        #expect(scannedModel.focusedItem(in: .worktrees)?.name == "episode-parts")
        #expect(scannedModel.items(in: .agent).isEmpty)
    }

    @Test func scanFailureKeepsTheLastResultsAndBlocksCleaning() async throws {
        let (model, stub) = try await scanned()
        await stub.set(scan: .failure(.failed(status: 1, message: "git stopped answering", log: "fetching…")))
        await model.scan()
        #expect(model.scanState == .failed(message: "git stopped answering", log: "fetching…"))
        #expect(model.report != nil)
        #expect(!model.canClean)
        model.startClean(model.safeItems)
        #expect(model.cleanState == .idle)
        guard case .scanFailed(_, let log, let last) = model.menuBarState else { Issue.record("wrong state"); return }
        #expect(log == "fetching…")
        #expect(last == model.report)
    }

    @Test func scanFailureWithoutAnyResults() async {
        let stub = StubScanner()
        await stub.set(scan: .failure(.cliNotFound))
        let model = AppModel(scanner: stub)
        #expect(model.menuBarState == .firstScan)
        await model.scan()
        #expect(model.scanState == .failed(message: "The mobclean command-line tool was not found.", log: ""))
        #expect(model.menuBarState == .scanFailed(message: "The mobclean command-line tool was not found.", log: "", last: nil))
    }

    @Test func scanWithoutUpdating() async throws {
        let (model, stub) = try await scanned()
        await model.scan(noFetch: true)
        #expect(await stub.scanOptions.map(\.noFetch) == [false, true])
    }

    @Test func progressStepsAndNoSecondScanWhileRunning() async throws {
        let stub = StubScanner()
        await stub.set(progress: [
            ScanProgress(phase: "worktrees"),
            ScanProgress(phase: "simulators", done: 14, total: 23),
        ])
        await stub.holdNextScan()
        let model = AppModel(scanner: stub)
        model.startScan()
        #expect(model.isScanning)
        #expect(model.menuBarState == .scanning)
        try await eventually { model.scanSectionsReached.count == 2 }
        let steps = model.scanSteps
        #expect(steps.map(\.section) == [.worktrees, .android, .ios, .xcode, .gradle, .caches])
        #expect(steps.map(\.status) == [.done, .waiting, .running, .waiting, .waiting, .waiting])
        #expect(steps[2].done == 14 && steps[2].total == 23)
        model.startScan() // ignored while one runs
        try await eventually { await stub.isHolding }
        await stub.release()
        try await eventually { !model.isScanning }
        #expect(await stub.scanOptions.count == 1)
        #expect(model.menuBarState == .firstScan || model.menuBarState == .nothingToClean)
    }

    @Test func cancelKeepsTheLastResults() async throws {
        let (model, stub) = try await scanned()
        let before = model.report
        await stub.holdNextScan()
        model.startScan()
        try await eventually { await stub.isHolding }
        model.cancelScan()
        #expect(model.scanState == .finished(before!))
        await stub.release()
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.scanState == .finished(before!))
        model.cancelScan() // nothing to cancel
    }

    @Test func cancelTheFirstScan() async throws {
        let stub = StubScanner()
        await stub.holdNextScan()
        let model = AppModel(scanner: stub)
        model.startScan()
        try await eventually { await stub.isHolding }
        model.cancelScan()
        #expect(model.scanState == .idle)
        await stub.release()
    }

    @Test func cleanRemovesTheItemsAndUpdatesTheList() async throws {
        let (model, stub) = try await scanned()
        let picked = model.checkedItems(in: .worktrees)
        let keep = try #require(model.items(in: .worktrees, filter: .keep).first)
        await model.clean(picked + [keep])
        // One call, never the KEEP one.
        #expect(await stub.cleanedIDs == [picked.sorted { $0.bytes > $1.bytes }.map(\.id)])
        guard case .finished(let summary) = model.cleanState else { Issue.record("not finished"); return }
        #expect(summary.result.freedBytes == 7_320_000_000)
        #expect(summary.result.freeBefore == 100_000_000_000)
        #expect(summary.result.freeAfter == 107_320_000_000)
        #expect(summary.removedCount == 4)
        #expect(!summary.needsAttention)
        #expect(summary.steps == [SectionStep(section: .worktrees, status: .done, done: 4, total: 4, bytes: 7_320_000_000, freed: 7_320_000_000)])
        #expect(model.items(in: .worktrees).count == 3)
        #expect(model.checkedItems(in: .worktrees).isEmpty)
        #expect(model.menuBarState == .cleaned(summary))
        #expect(model.freedWithMobclean == 7_320_000_000)
        #expect(model.disk?.free == 107_320_000_000)
        model.dismissClean()
        #expect(model.cleanState == .idle)
        #expect(model.menuBarState == .normal)
    }

    @Test func cleaningProgressAndStopAfterThisItem() async throws {
        let (model, stub) = try await scanned()
        let picked = model.checkedItems(in: .worktrees)
        await stub.holdNextClean()
        model.startClean(picked)
        #expect(!model.canClean)
        try await eventually { await stub.isHolding }
        try await eventually { if case .cleaning(let p) = model.cleanState { p.currentID != nil } else { false } }
        guard case .cleaning(let p) = model.menuBarState else { Issue.record("not cleaning"); return }
        #expect(p.current?.name == "remove-compose-multiplatform")
        #expect(p.doneCount == 0)
        #expect(p.steps.first?.status == .running)
        model.startScan() // not while cleaning
        #expect(!model.isScanning)
        model.stopCleanAfterCurrentItem()
        model.stopCleanAfterCurrentItem() // once is enough
        model.dismissClean() // not while cleaning
        await stub.release()
        try await eventually { !model.isCleaning }
        guard case .finished(let summary) = model.cleanState else { Issue.record("not finished"); return }
        #expect(summary.stopped)
        #expect(summary.removedCount == 1)
        #expect(summary.notTried.count == 3)
        #expect(summary.steps.first?.status == .done)
        // The items not tried stay ticked.
        #expect(model.checkedItems(in: .worktrees).count == 3)
        model.stopCleanAfterCurrentItem() // nothing running
    }

    @Test func failedAndSkippedItems() async throws {
        let (model, stub) = try await scanned()
        let worktrees = model.checkedItems(in: .worktrees)
        let emulator = try #require(model.checkedItems(in: .android).first)
        await stub.set(clean: emulator.id, .success(CleanResult(skipped: [.init(id: emulator.id, reason: "it started running")])))
        await stub.set(clean: worktrees[0].id, .success(CleanResult(failed: [.init(id: worktrees[0].id, name: "", error: "permission denied")])))
        await stub.set(clean: worktrees[1].id, .success(CleanResult(error: "no such id")))
        await model.clean(worktrees + [emulator])
        guard case .finished(let summary) = model.cleanState else { Issue.record("not finished"); return }
        #expect(summary.needsAttention)
        #expect(summary.failedItems.map(\.error).sorted() == ["no such id", "permission denied"])
        #expect(summary.skippedItems.map(\.reason) == ["it started running"])
        let steps = Dictionary(uniqueKeysWithValues: summary.steps.map { ($0.section, $0) })
        #expect(steps[.android]?.status == .kept)
        #expect(steps[.worktrees]?.status == .partlyFailed)
        #expect(model.menuBarState == .cleanNeedsAttention(summary))
        #expect(model.items(in: .android).contains { $0.id == emulator.id })
    }

    @Test func cleanWithNoAnswerForTheItem() async throws {
        let (model, stub) = try await scanned()
        let item = try #require(model.safeItems.first)
        await stub.set(clean: item.id, .success(CleanResult()))
        await model.clean([item])
        guard case .finished(let summary) = model.cleanState else { Issue.record("not finished"); return }
        #expect(summary.failedItems.first?.error == "mobclean did not say what happened to it.")
    }

    @Test func cleanStopsWhenTheCLIIsGone() async throws {
        let (model, stub) = try await scanned()
        let items = model.checkedItems(in: .worktrees)
        await stub.set(cleanThrows: .cliNotFound, afterStarting: false)
        await model.clean(items)
        guard case .finished(let summary) = model.cleanState else { Issue.record("not finished"); return }
        #expect(summary.error == "The mobclean command-line tool was not found.")
        #expect(summary.outcomes.isEmpty && summary.halfway == nil)
        #expect(summary.needsAttention)
        // Nothing was touched: no rescan, and the ticks stay.
        #expect(await stub.scans == 1)
        #expect(model.checkedItems(in: .worktrees) == items)
    }

    @Test func cleanThatDiedHalfwayScansAgain() async throws {
        let (model, stub) = try await scanned()
        let items = model.checkedItems(in: .worktrees)
        await stub.set(cleanThrows: .failed(status: 9, message: "killed", log: "panic: x"), afterStarting: true)
        await model.clean(items)
        guard case .finished(let summary) = model.cleanState else { Issue.record("not finished"); return }
        #expect(summary.removedCount == 1)
        #expect(summary.halfway == items.sorted { $0.bytes > $1.bytes }[1].id)
        #expect(summary.failedItems.count == 1)
        #expect(summary.error == "killed")
        #expect(summary.logText.contains("panic: x"))
        // It may have removed part of that item: the lists are read again, quietly.
        #expect(await stub.scans == 2)
        #expect(model.menuBarState == .cleanNeedsAttention(summary))
        model.dismissClean()
        #expect(model.menuBarState == .normal)
    }

    @Test func unticksSurviveAScan() async throws {
        let (model, _) = try await scanned()
        let remove = try #require(model.items(in: .worktrees, filter: .remove).first)
        let review = try #require(model.items(in: .worktrees, filter: .review).first)
        model.setChecked(remove, false)
        model.setChecked(review, true)
        await model.scan()
        #expect(!model.isChecked(remove))
        #expect(!model.isChecked(review))
        model.toggle(remove)
        await model.scan()
        #expect(model.isChecked(remove))
    }

    @Test func cleanOfNothingDoesNothing() async throws {
        let (model, stub) = try await scanned()
        await model.clean(model.items(in: .worktrees, filter: .keep))
        #expect(await stub.cleanedIDs.isEmpty)
        #expect(model.cleanState == .idle)
    }

    @Test func safeItemsLeaveOutWhatTheUserUnticked() async throws {
        let (model, stub) = try await scanned()
        let unticked = try #require(model.safeItems.first)
        model.setChecked(unticked, false)
        #expect(!model.safeItems.contains(unticked))
        await model.clean(model.safeItems)
        #expect(await !stub.cleanedIDs.joined().contains(unticked.id))
    }

    @Test func cleanUsesTheScansOptionsWithoutFetching() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub, options: ScanOptions(scanDirs: ["/p"], devicePrefixes: ["App_"]))
        await model.scan()
        #expect(model.lastScanOptions == ScanOptions(scanDirs: ["/p"], devicePrefixes: ["App_"]))
        await model.clean([model.safeItems[0]])
        #expect(await stub.cleanOptions == [ScanOptions(scanDirs: ["/p"], devicePrefixes: ["App_"], noFetch: true, noBranches: true)])
    }

    @Test func cancelPutsBackAFailedState() async throws {
        let (model, stub) = try await scanned()
        await stub.set(scan: .failure(.failed(status: 1, message: "offline")))
        await model.scan()
        await stub.holdNextScan()
        model.startScan()
        try await eventually { await stub.isHolding }
        model.cancelScan()
        #expect(model.scanState == .failed(message: "offline", log: ""))
        #expect(!model.canClean)
        await stub.release()
    }

    @Test func progressOfACancelledScanIsDropped() async throws {
        let stub = StubScanner()
        await stub.holdNextScan()
        let model = AppModel(scanner: stub)
        model.startScan()
        let old = model.scanGeneration
        try await eventually { await stub.isHolding }
        model.cancelScan()
        await stub.release()
        await stub.holdNextScan()
        model.startScan()
        try await eventually { await stub.isHolding }
        // A progress event the cancelled scan queued arrives now.
        model.receive(ScanProgress(phase: "simulators"), generation: old)
        #expect(model.scanState == .scanning(nil))
        #expect(model.scanSectionsReached.isEmpty)
        model.receive(ScanProgress(phase: "simulators"), generation: model.scanGeneration)
        #expect(model.scanSectionsReached == [.ios])
        await stub.release()
    }

    /// Each event hops to the main actor on its own: one that comes late must not take the count back.
    @Test func aLateMeasuringEventDoesNotTakeTheScanBack() async throws {
        let stub = StubScanner()
        await stub.holdNextScan()
        let model = AppModel(scanner: stub)
        model.startScan()
        try await eventually { await stub.isHolding }
        let generation = model.scanGeneration
        model.receive(ScanProgress(phase: "measure", total: 9), generation: generation)
        let measured = ScanProgress(event: "measured", phase: "measure", done: 4, total: 9, id: "a", countedBytes: 6_000_000_000)
        model.receive(measured, generation: generation)
        model.receive(ScanProgress(event: "measuring", phase: "measure", done: 3, total: 9, countedBytes: 5_000_000_000), generation: generation)
        #expect(model.scanState == .scanning(measured))
        let further = ScanProgress(event: "measuring", phase: "measure", done: 4, total: 9, countedBytes: 7_000_000_000)
        model.receive(further, generation: generation)
        #expect(model.scanState == .scanning(further))
        await stub.release()
    }

    @Test func missingCLIOffersNoScanWithoutUpdating() async {
        let stub = StubScanner()
        await stub.set(scan: .failure(.cliNotFound))
        let model = AppModel(scanner: stub)
        await model.scan()
        #expect(model.scanFailedForMissingCLI)
        await stub.set(scan: .success(ScanReport(items: [])))
        await model.scan()
        #expect(!model.scanFailedForMissingCLI)
    }

    @Test func menuBarStates() async throws {
        let (model, stub) = try await scanned()
        #expect(model.menuBarState == .scanComplete)
        model.acknowledgeScan()
        #expect(model.menuBarState == .normal)
        let keepOnly = try ScanReport.decode(Fixtures.data("empty", "scan.json"))
        await stub.set(scan: .success(keepOnly))
        await model.scan()
        #expect(model.menuBarState == .nothingToClean)
        #expect(model.summary?.keepCount == keepOnly.items.count)
    }

    @Test func changeSinceTheLastScan() async throws {
        let (model, stub) = try await scanned()
        #expect(model.removeChangeSinceLastScan == nil)
        var smaller = try standard()
        smaller.items.removeAll { $0.id == "wt-shared-strings" }
        await stub.set(scan: .success(smaller))
        await model.scan()
        #expect(model.removeChangeSinceLastScan == -1_800_000_000)
    }

    @Test func freedWithMobcleanCountsRemovalsOnly() async throws {
        let stub = StubScanner()
        await stub.set(history: [
            HistoryRecord(time: .now, itemID: "a", category: "", name: "a", bytes: 5),
            HistoryRecord(time: .now, event: .recreated, itemID: "b", category: "", name: "b", bytes: 7),
        ])
        let model = AppModel(scanner: stub)
        await model.refreshDiskAndHistory()
        #expect(model.freedWithMobclean == 5)
    }

    @Test func messageOfAPlainError() {
        struct Plain: Error {}
        #expect(!AppModel.message(Plain()).isEmpty)
        #expect(AppModel.log(Plain()) == "")
    }
}
