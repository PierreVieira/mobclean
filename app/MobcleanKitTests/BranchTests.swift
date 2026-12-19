import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite("Finished branches")
struct BranchTests {
    func report(_ fixture: String = "branches") throws -> ScanReport { try ScanReport.decode(Fixtures.data(fixture, "scan.json")) }

    func scanned(_ fixture: String = "branches", preferences: Preferences? = nil) async throws -> (AppModel, StubScanner) {
        let stub = StubScanner()
        await stub.set(scan: .success(try report(fixture)))
        let model = AppModel(scanner: stub, preferences: preferences)
        await model.scan()
        return (model, stub)
    }

    func freshPreferences() -> Preferences { Preferences(defaults: UserDefaults(suiteName: "branches-\(UUID())")!) }

    func record(_ name: String, minutesAgo: Double = 0, event: HistoryRecord.Event = .removed, ref: String? = nil,
                restorable: Bool? = true) -> HistoryRecord {
        HistoryRecord(time: Date(timeIntervalSince1970: 1_800_000_000 - minutesAgo * 60), event: event, itemID: "id-\(name)",
                      category: "Git branches", name: name, path: "/r/app", backupRef: ref ?? "refs/mobclean/branches/\(name)",
                      branch: name, repo: "/r/app", head: "abc", reasonCode: "no_pr_idle", details: ["only_local": .number(2)],
                      restorable: restorable)
    }

    // MARK: The scan

    @Test func facts() throws {
        let item = try #require(try report().items.first { $0.id == "br-web-wasm" })
        #expect(item.isBranch && item.section == .branches && item.isSelectable)
        #expect(item.facts.onlyLocal == 6 && item.onlyLocalCommits == 6 && item.facts.onRemote == false)
        #expect(item.facts.headDate != nil && item.repositoryName == "bible-planner-mobile-client")
        #expect(item.cleanID == "br-web-wasm@" + item.facts.head!)
        #expect(item.unsavedWork == nil && !item.deletesBranch)
        let worktree = try #require(try report().items(in: .worktrees).first)
        #expect(worktree.cleanID == worktree.id && worktree.onlyLocalCommits == 0)
        // Without its commit it couldn't be checked again before it goes.
        #expect(!Item(id: "x", category: "Git branches", name: "x", path: "/r", bytes: 0, verdict: .remove, reason: "").isSelectable)
    }

    @Test func newestFirstWithinAVerdict() throws {
        #expect(try report().items(in: .branches).prefix(8).map(\.name) == [
            "fix/streak-milestone", "feature/reader-pinch-zoom", "chore/bump-versions", "feature/qr-invite", "fix/currency-rounding",
            "feature/offline-audio", "feature/receipt-scan", "spike/web-wasm",
        ])
    }

    @Test func theyStayOutOfEverySizeAndTotal() async throws {
        let (model, _) = try await scanned()
        let without = try report("standard")
        #expect(model.summary == ReportSummary(without))
        #expect(model.report?.totals() ?? (0, 0) == without.totals())
        #expect(model.safeItems.count == 8 && !model.safeItems.contains(where: \.isBranch))
        #expect(OverviewCard.cards(model.report!) == OverviewCard.cards(without))
        #expect(KeptGroup.groups(of: model.report!.items).flatMap(\.items).allSatisfy { !$0.isBranch })
        #expect(!SidebarSection.sized.contains(.branches) && !model.scanSteps.contains { $0.section == .branches })
        // Only branches left: the Mac is clean.
        #expect(ScanReport(items: try report().items(in: .branches)).isClean)
    }

    @Test func finishedOnesAreTickedAndReviewOnesAreNot() async throws {
        let (model, _) = try await scanned()
        #expect(model.checkedItems(in: .branches).count == 5)
        #expect(model.checkedItems(in: .branches).allSatisfy { $0.verdict == .remove })
        let s = try #require(model.branchSummary)
        #expect(s.finished == 5 && s.review == 3 && s.kept == 4 && s.all == 12 && s.toTidy == 8)
        #expect(s.repositories == 2 && s.repositoriesToTidy == 2)
        #expect(model.findsBranches && model.branchesWereScanned && model.pullRequestGap(gitHub: nil, hasToken: false) == nil)
        #expect(try await scanned("branches-none").0.branchSummary?.toTidy == 0)
    }

    @Test func whyPullRequestsAreMissing() async throws {
        let signedIn = GitHubStatus(installed: true, signedIn: true), signedOut = GitHubStatus(installed: true, signedIn: false)
        // gh isn't installed, whatever its status says.
        #expect(try await scanned("branches-no-github").0.pullRequestGap(gitHub: signedIn, hasToken: false) == .notConnected)
        var r = try report("branches-no-github")
        r.problems = []
        let prefs = freshPreferences()
        let stub = StubScanner()
        await stub.set(scan: .success(r))
        let model = AppModel(scanner: stub, preferences: prefs)
        await model.scan()
        // Connected: a repository that isn't on GitHub, or no network.
        #expect(model.pullRequestGap(gitHub: signedIn, hasToken: false) == .unreadable)
        #expect(model.pullRequestGap(gitHub: nil, hasToken: false) == .unreadable)
        #expect(model.pullRequestGap(gitHub: signedOut, hasToken: false) == .notConnected)
        prefs.gitHub = .browser
        #expect(model.pullRequestGap(gitHub: nil, hasToken: true) == .unreadable && model.pullRequestGap(gitHub: signedIn, hasToken: false) == .notConnected)
        prefs.gitHub = .none
        #expect(model.pullRequestGap(gitHub: signedIn, hasToken: true) == .notConnected)
    }

    @Test func theBranchesPhaseShowsAsTheWorktrees() async throws {
        let stub = StubScanner()
        await stub.holdNextScan()
        let model = AppModel(scanner: stub)
        model.startScan()
        try await eventually { await stub.isHolding }
        model.receive(ScanProgress(phase: "branches"), generation: model.scanGeneration)
        #expect(model.scanSteps.filter { $0.status == .running }.map(\.section) == [.worktrees])
        await stub.release()
    }

    @Test func unlistedBranchesAreAProblemThatCantBeIgnored() {
        let p = ScanProblem(code: "branches_failed", message: "m", categories: ["Git branches"], path: "/r")
        #expect(p.impact == .notChecked && !p.canBeIgnored && p.sections == [.branches])
    }

    // MARK: Deleting

    @Test func deleteNamesEachCommitAndKeepsToBranches() async throws {
        let (model, stub) = try await scanned()
        let branches = model.checkedItems(in: .branches)
        await stub.holdNextClean()
        // Mixed, the sheet and the clean take the same ones: what takes space.
        #expect((branches + model.safeItems).cleanable == model.safeItems)
        model.requestCleanConfirmation(of: branches + model.safeItems)
        #expect(model.confirmation?.isBranches == false && model.confirmation?.items.count == 8)
        model.closeCleanSheet()
        model.startClean(branches)
        try await eventually { await stub.isHolding }
        #expect(model.menuBarState == .normal && model.isCleaning && !model.canClean)
        await stub.release()
        try await eventually { !model.isCleaning }
        let ids = try #require(await stub.cleanedIDs.first)
        #expect(ids.count == 5 && ids.allSatisfy { $0.contains("@") })
        #expect(model.items(in: .branches).count == 7 && model.items(in: .worktrees).count == 7)
        guard case .finished(let s) = model.cleanState else { Issue.record("not finished"); return }
        #expect(s.isBranches && s.removedCount == 5 && model.showsCleanSheet)
        await model.clean(Array(model.safeItems.prefix(1)))
        // Only deleting branches reads them again.
        #expect(await stub.cleanOptions.map(\.noBranches) == [false, true])
        model.closeCleanSheet()
        #expect(model.menuBarState == .normal)
    }

    @Test func partialResults() async throws {
        let (model, stub) = try await scanned()
        let moved = try #require(model.items(in: .branches).first { $0.id == "br-currency-rounding" })
        let json = #"{"skipped":[{"id":"br-currency-rounding","name":"x","reason":"r","reason_code":"new_commit","head":"2ab09fe","head_date":"2026-12-19T12:00:00Z"}]}"#
        await stub.set(clean: moved.id, .success(try JSONDecoder().decode(CleanResult.self, from: Data(json.utf8))))
        await model.clean(model.checkedItems(in: .branches))
        guard case .finished(let s) = model.cleanState else { Issue.record("not finished"); return }
        #expect(s.removedCount == 4 && !s.needsAttention)
        let skip = try #require(s.skippedBranches.first)
        #expect(skip.item.id == moved.id && skip.skip.reasonCode == "new_commit" && skip.skip.committedAt != nil)
        // It isn't offered again at the commit the user saw.
        #expect(!model.isChecked(moved))
        #expect(CleanResult.Skipped(id: "a", reason: "r", headDate: "soon").committedAt == nil)
        let now = try #require(model.items(in: .branches).first { $0.id == moved.id })
        #expect(!now.isSelectable && now.facts.head == "2ab09fe" && now.reasonCode == "branch_active")
    }

    @Test func skipsChangeTheList() throws {
        let skips: [CleanResult.Skipped] = [
            .init(id: "br-qr-invite", reason: "r", reasonCode: "not_found"),
            .init(id: "br-web-wasm", reason: "r", reasonCode: "checked_out", worktree: "/r/wt"),
            .init(id: "br-offline-audio", reason: "r", reasonCode: "kept", itemReasonCode: "pr_open"),
            .init(id: "br-receipt-scan", reason: "r", reasonCode: "not_removable"),
        ]
        let items = AppModel.applyingSkips(skips, to: try report()).items(in: .branches)
        func item(_ id: String) -> Item? { items.first { $0.id == id } }
        #expect(item("br-qr-invite") == nil && items.count == 11)
        #expect(item("br-web-wasm")?.verdict == .keep && item("br-web-wasm")?.facts.worktree == "/r/wt")
        #expect(item("br-offline-audio")?.reasonCode == "pr_open" && item("br-offline-audio")?.verdict == .keep)
        #expect(item("br-receipt-scan")?.verdict == .review)
    }

    @Test func aSkippedEventIsAnOutcome() async throws {
        let (model, stub) = try await scanned()
        let item = try #require(model.checkedItems(in: .branches).first)
        await stub.holdNextClean()
        model.startClean([item])
        try await eventually { await stub.isHolding }
        model.receiveClean(ScanProgress(event: "item_skipped", phase: "clean", id: item.id, error: "new commit"))
        guard case .cleaning(let p) = model.cleanState else { Issue.record("not cleaning"); return }
        #expect(p.outcomes[item.id] == .skipped("new commit") && p.isBranches)
        await stub.release()
        try await eventually { !model.isCleaning }
    }

    // MARK: Always keep and settings

    @Test func alwaysKeep() async throws {
        let prefs = freshPreferences()
        let (model, stub) = try await scanned(preferences: prefs)
        let item = try #require(model.items(in: .branches).first { $0.name == "fix/streak-milestone" })
        model.alwaysKeep(item)
        let kept = try #require(model.items(in: .branches).first { $0.id == item.id })
        #expect(kept.verdict == .keep && kept.reasonCode == "always_keep" && !model.isChecked(kept))
        #expect(prefs.alwaysKeepBranches == ["main", "develop", "release/*", "fix/streak-milestone"])
        #expect(prefs.alwaysKeepPattern(for: "release/1.4") == "release/*" && prefs.alwaysKeepPattern(for: "x") == nil)
        #expect(model.alwaysKeepPattern(for: kept) == "fix/streak-milestone" && model.alwaysKeepPattern(for: item) == nil)
        #expect(model.scanState == .finished(model.report!))
        // The scan ran before: the clean is told anyway.
        await model.clean(Array(model.checkedItems(in: .branches).prefix(1)))
        #expect(await stub.cleanOptions.last?.alwaysKeep == prefs.alwaysKeepBranches)
        // Only branches can be kept by name.
        let worktree = try #require(model.items(in: .worktrees).first)
        model.alwaysKeep(worktree)
        #expect(prefs.alwaysKeepBranches.count == 4)
    }

    @Test(arguments: [("release/*", "release/2.0/hotfix", true), ("main", "main", true), ("main", "maintenance", false),
                      ("v?", "v1", true), ("v?", "v10", false), ("a.b", "axb", false), ("feature/*", "my/feature/x", false)])
    func patterns(pattern: String, name: String, matches: Bool) {
        #expect(BranchPattern.matches(pattern, name) == matches)
    }

    @Test func choicesPersistAndBecomeFlags() async throws {
        let d = UserDefaults(suiteName: "branches-\(UUID())")!
        let p = Preferences(defaults: d)
        #expect(p.findBranches && p.branchIdleDays == 90 && p.alwaysKeepBranches == Preferences.defaultAlwaysKeep)
        let o = p.scanOptions
        #expect(!o.noBranches && o.branchIdle == nil && o.alwaysKeep == nil)
        #expect(!p.addAlwaysKeep("  ") && !p.addAlwaysKeep("a b") && !p.addAlwaysKeep("main") && p.addAlwaysKeep(" hotfix/* "))
        #expect(p.alwaysKeepIssue("a b") == .hasSpaces && p.alwaysKeepIssue(" main ") == .alreadyListed && p.alwaysKeepIssue("") == nil)
        p.removeAlwaysKeep("develop")
        p.branchIdleDays = 30
        p.findBranches = false
        let again = Preferences(defaults: d)
        #expect(!again.findBranches && again.branchIdleDays == 30 && again.alwaysKeepBranches == ["main", "release/*", "hotfix/*"])
        #expect(flags(again.scanOptions) == ["--no-branches", "--branch-idle", "2592000s", "--always-keep", "main",
                                             "--always-keep", "release/*", "--always-keep", "hotfix/*"])
        // None is a choice too, and not the CLI's defaults.
        again.alwaysKeepBranches = []
        again.branchIdleDays = 0
        again.findBranches = true
        #expect(flags(again.scanOptions) == ["--branch-idle", "0s", "--always-keep", ""])
        let (model, _) = try await scanned(preferences: Preferences(defaults: d))
        #expect(model.branchesWereScanned && model.findsBranches)
    }

    func flags(_ o: ScanOptions) -> [String] { CLIScanner(locator: .fake).scanFlags(o) }

    @Test func offInTheLastScan() async throws {
        let prefs = freshPreferences()
        prefs.findBranches = false
        let (model, _) = try await scanned(preferences: prefs)
        #expect(!model.branchesWereScanned && !model.findsBranches)
    }

    // MARK: History

    @Test func historyKeepsBranchesApart() throws {
        let worktree = HistoryRecord(time: Date(timeIntervalSince1970: 1_800_000_000 - 120), itemID: "w", category: "Git worktrees",
                                     name: "w", bytes: 5, backupRef: "refs/mobclean/w")
        let back = record("b", minutesAgo: -5, event: .restored, restorable: nil)
        let groups = HistoryGroup.groups([back, record("a"), record("b", minutesAgo: 1), record("gone", minutesAgo: 1, restorable: false), worktree])
        #expect(groups.count == 2 && groups[0].isBranches && !groups[1].isBranches)
        #expect(groups[0].savedCopies.map(\.name) == ["a", "b"] && groups[0].wasBroughtBack(groups[0].removed[1]))
        #expect(groups[0].backups.isEmpty && groups[0].canRestore && groups[0].counts.map(\.section) == [.branches])
        #expect(groups[1].backups.count == 1 && groups[1].canRestore)
        // A branch restored under a removed worktree's name doesn't bring the worktree back.
        let folder = HistoryRecord(time: Date(timeIntervalSince1970: 1_700_000_000), itemID: "w2", category: "Git worktrees", name: "b")
        #expect(HistoryGroup.groups([back, folder])[0].broughtBack.isEmpty)
    }

    @Test func historyRecords() throws {
        let recs = try HistoryRecord.decodeList(Fixtures.data("branches", "history.json"))
        let r = try #require(recs.first)
        #expect(r.isBranch && r.restorable == true && r.restoreID == r.backupRef && r.item.onlyLocalCommits == 4)
        #expect(r.item.reasonCode == "no_pr_idle" && r.repo?.hasSuffix("bible-planner-mobile-client") == true)
        #expect(recs.last?.restoreID == recs.last?.itemID)
    }

    @Test func restoreABranch() async throws {
        let (model, stub) = try await scanned()
        let r = record("gone/one")
        await stub.set(restore: .success(RestoreResult(name: "gone/one", id: "new", path: "/r/app", repo: "/r/app", branch: "gone/one")))
        await model.restore(r)
        #expect(await stub.restoreCalls.first?.id == r.backupRef)
        #expect(model.historyAction == .idle && model.restoredBranch?.branch == "gone/one")
        // In the list at once, kept as the next scan will keep it.
        let listed = try #require(model.items(in: .branches).first { $0.id == "new" })
        #expect(listed.verdict == .keep && listed.reasonCode == "restored" && listed.facts.onlyLocal == 2)
        await model.restore(r)
        #expect(model.items(in: .branches).count { $0.id == "new" } == 1)
        model.askToRestore(r)
        #expect(model.restoredBranch == nil)
        await model.restore(r)
        model.dismissRestoredBranch()
        #expect(model.restoredBranch == nil)
    }

    @Test func restoreBeforeAnyScan() async {
        let stub = StubScanner()
        await stub.set(restore: .success(RestoreResult(name: "x", id: "new", path: "/r/app", repo: "/r/app", branch: "x")))
        let model = AppModel(scanner: stub)
        #expect(!model.isListedNow(record("x")))
        await model.restore(record("x"))
        #expect(model.isListedNow(record("x")))
    }

    @Test func restoreRefusals() async throws {
        let stdout = #"{"error":"a branch named x already exists","error_code":"branch_exists","existing":{"branch":"x","head":"92e9194a7","head_date":"2026-12-18T09:12:40Z"}}"#
        let cli = CLIScanner(locator: .fake, runner: FakeRunner(status: 1, stdout: stdout))
        let existing = ExistingBranch(branch: "x", head: "92e9194a7")
        let refused = ScannerError.restoreRefused(code: "branch_exists", message: "a branch named x already exists", existing: existing)
        await #expect(throws: refused) { try await cli.restore(id: "refs/x", path: nil, branch: nil) }
        #expect(refused.errorDescription == "a branch named x already exists")

        let (model, stub) = try await scanned()
        await stub.set(restore: .failure(refused))
        await model.restore(record("x"))
        guard case .restoreFailed(_, let f) = model.historyAction else { Issue.record("not failed"); return }
        #expect(f.kind == .branchExists(existing) && f.branch == nil)
        await model.restore(record("x"), branch: "typed")
        guard case .restoreFailed(_, let again) = model.historyAction else { Issue.record("not failed"); return }
        #expect(again.branch == "typed")
        #expect(RestoreFailure(ScannerError.restoreRefused(code: "saved_copy_gone", message: "m", existing: nil), path: nil).kind == .savedCopyGone)
        #expect(RestoreFailure(ScannerError.restoreRefused(code: "new_code", message: "m", existing: nil), path: nil).kind == .other)
    }

    @Test func deleteCopiesWithTheCLI() async throws {
        let ok = #"{"deleted":[{"id":"a","repo":"/r","branch":"x","head":"1","backup_ref":"refs/1"}],"failed":[{"id":"b","branch":"y","backup_ref":"refs/2","error":"locked"}],"not_found":["refs/3"]}"#
        let runner = FakeRunner(status: 1, stdout: ok)
        let r = try await CLIScanner(locator: .fake, runner: runner).deleteCopies(refs: ["refs/1", "refs/2", "refs/3"])
        #expect(runner.calls.first?.arguments == ["delete-copies", "--yes", "--json", "refs/1", "refs/2", "refs/3"])
        #expect(r.deleted.map(\.branch) == ["x"] && r.failed.first?.error == "locked" && r.notFound == ["refs/3"])
        let broken = CLIScanner(locator: .fake, runner: FakeRunner(status: 1, stdout: #"{"deleted":[],"error":"the history can't be read"}"#))
        await #expect(throws: ScannerError.failed(status: 1, message: "the history can't be read", log: "")) { try await broken.deleteCopies(refs: ["r"]) }
    }

    @Test func deleteCopiesFromHistory() async throws {
        let (model, stub) = try await scanned()
        let group = try #require(HistoryGroup.groups([record("a"), record("b")]).first)
        model.askToDeleteCopies(of: group)
        #expect(model.historyAction == .confirmDeleteCopies(group.savedCopies))
        await model.deleteCopies(of: group.savedCopies)
        #expect(model.historyAction == .idle)
        #expect(await stub.copiesCalls == [["refs/mobclean/branches/a", "refs/mobclean/branches/b"]])
        await stub.set(copies: .success(DeleteCopiesResult(failed: [.init(id: "a", branch: "a", backupRef: "r", error: "locked")])))
        await model.deleteCopies(of: group.savedCopies)
        #expect(model.historyAction == .deleteCopiesFailed(message: "a: locked"))
        await stub.set(copies: .failure(.failed(status: 1, message: "boom")))
        await model.deleteCopies(of: group.savedCopies)
        #expect(model.historyAction == .deleteCopiesFailed(message: "boom"))
        model.historyAction = .deletingCopies([])
        model.dismissHistoryAction()
        #expect(model.historyAction == .deletingCopies([]))
        model.historyAction = .idle
        model.askToDeleteCopies(of: try #require(HistoryGroup.groups([record("x", restorable: false)]).first))
        #expect(model.historyAction == .idle)
    }

    /// The fixtures play the whole flow, as the UI tests use it.
    @Test func fixtureFlow() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("branches"))
        let model = AppModel(scanner: scanner)
        await model.scan()
        #expect(model.branchesDeleted == 4 && model.backedUpWorktrees == 1)
        let item = try #require(model.items(in: .branches).first { $0.id == "br-qr-invite" })
        await model.clean([item])
        let deleted = try #require(model.history.first { $0.itemID == item.id })
        #expect(deleted.isBranch && deleted.restorable == true && deleted.head == item.facts.head)
        await model.restore(deleted)
        #expect(model.restoredBranch?.branch == "feature/qr-invite")
        #expect(model.historyGroups.first?.wasBroughtBack(deleted) == true && model.isListedNow(deleted))
        // Gone again, outside the app: its copy can still bring it back.
        model.update(ScanReport(items: []))
        #expect(!model.isListedNow(deleted) && model.historyGroups.first?.canRestore == true)
        await model.scan()

        let taken = try #require(model.history.first { $0.name == "spike/web-wasm" })
        await model.restore(taken)
        guard case .restoreFailed(_, let f) = model.historyAction, case .branchExists(let existing) = f.kind else { Issue.record("restored"); return }
        #expect(existing.branch == "spike/web-wasm" && existing.head.hasPrefix("7d20b1e"))
        await model.restore(taken, branch: "spike/web-wasm-restored")
        #expect(model.restoredBranch?.branch == "spike/web-wasm-restored")

        let group = try #require(model.historyGroups.first { $0.removed.contains(taken) })
        await model.deleteCopies(of: group.savedCopies)
        #expect(model.historyGroups.first { $0.id == group.id }?.savedCopies.isEmpty == true)
        #expect(try await scanner.deleteCopies(refs: ["refs/none"]).notFound == ["refs/none"])
        await #expect(throws: ScannerError.self) { try await scanner.restore(id: taken.backupRef!, path: nil, branch: "again") }
    }

    // MARK: Text

    @Test func ages() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func age(_ days: Double, _ language: String = "en") -> String {
            AppLocale.$override.withValue(language) { BranchAge.string(now.addingTimeInterval(-days * 86400), now: now) }
        }
        #expect([0, 1, 7, 13].map { age($0) } == ["Today", "Yesterday", "7 days", "13 days"])
        #expect([14, 29, 30, 130, 364].map { age($0) } == ["2 weeks", "4 weeks", "1 month", "4 months", "11 months"])
        #expect(age(800) == "2 years" && age(-3) == "Today")
        #expect(age(7, "pt-BR") == "7 dias" && age(130, "es") == "4 meses")
    }

    @Test func commands() {
        #expect(BranchCommand.switchTo("spike/web-wasm") == "git switch spike/web-wasm")
        #expect(BranchCommand.switchTo("a;rm$(x)'y") == #"git switch 'a;rm$(x)'\''y'"#)
        #expect(BranchCommand.onlyLocalCommits(repo: "/My Code/app", branch: "x", count: 2) == "git -C '/My Code/app' log --oneline -n 2 refs/heads/x --not --remotes")
        #expect(shortCommit("7d20b1e0000") == "7d20b1e")
    }
}
