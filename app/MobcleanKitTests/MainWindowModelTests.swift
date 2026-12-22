import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite("Main window models")
struct MainWindowModelTests {
    func standard() throws -> ScanReport { try ScanReport.decode(Fixtures.data("standard", "scan.json")) }

    func item(_ id: String) throws -> Item { try #require(try standard().items.first { $0.id == id }) }

    @Test func detailsOfAMergedWorktree() throws {
        let f = try item("wt-watch-page-drag-minimize").facts
        #expect(f.pr?.number == 1006)
        #expect(f.pr?.url?.absoluteString == "https://github.com/me/bible-planner/pull/1006")
        #expect(f.pr?.state == "MERGED")
        #expect(f.pr?.mergedAt != nil)
        #expect(f.branch == "feature/watch-page-drag")
        #expect(f.commitsAhead == 6 && f.unpushed == 0 && f.uncommitted == 0 && f.commitsAfterMerge == 0)
        #expect(f.lastActive != nil)
        #expect(f.linked == ["avd-BiblePlanner_watch_page_drag", "dd-OldDemo-gkqfbwnt"])
        #expect(try item("wt-watch-page-drag-minimize").deletesBranch)
        #expect(try !item("wt-mac-app-sandbox").deletesBranch) // REVIEW: its branch is kept
    }

    @Test func detailsOfOtherKinds() throws {
        #expect(try item("dd-OldDemo-gkqfbwnt").facts.project == "/Users/me/Desktop/old-demo/App.xcodeproj")
        #expect(try item("tc-gradle-9.8.2").facts.version == "9.8.2")
        #expect(try item("tc-gradle-9.8.2").facts.lastUsed != nil)
        let empty = ItemDetails(nil)
        #expect(empty.pr == nil && empty.linked.isEmpty && empty.branch == nil)
        let odd = ItemDetails(["pr": .string("#1"), "branch": .string(""), "linked": .array([.number(1), .string("x")])])
        #expect(odd.pr == nil && odd.branch == nil && odd.linked == ["x"])
    }

    @Test func unsavedWork() throws {
        #expect(try item("wt-watch-page-drag-minimize").unsavedWork == nil)
        let sandbox = try #require(try item("wt-mac-app-sandbox").unsavedWork)
        #expect(sandbox == (3, 4))
        let parts = try #require(try item("wt-episode-parts").unsavedWork)
        #expect(parts == (2, 0))
    }

    @Test func keptGroups() throws {
        let groups = KeptGroup.groups(of: try standard().items)
        #expect(groups.map(\.group) == [.inUse, .taskOpen, .yours])
        #expect(groups[0].items.map(\.name) == ["Pixel_9", "Gradle 9.9.3"])
        #expect(groups[0].bytes == 13_300_000_000)
        #expect(KeptGroup(reasonCode: "project_exists") == .projectNeedsIt)
        #expect(KeptGroup(reasonCode: "cache_in_use") == .inUse)
        #expect(KeptGroup(reasonCode: "something_new") == .yours)
        #expect(KeptGroup.inUse.id == "inUse")
    }

    @Test func scanSteps() async throws {
        #expect(ScanPhase.step(of: "pull_requests") == .pullRequests)
        #expect(ScanPhase.step(of: "emulators") == .worktrees)
        #expect(ScanPhase.section(of: "emulators") == .android)
        #expect(ScanPhase.step(of: "agent_data") == .caches)
        #expect(ScanPhase.step(of: "measure") == .sizes)
        #expect(ScanPhase.step(of: "deriveddata") == .xcode)
        #expect(ScanPhase.step(of: "clean") == nil)
        #expect(ScanStep.fetch.id == "fetch")
        let stub = StubScanner()
        await stub.set(progress: [ScanProgress(phase: "simulators")])
        await stub.holdNextScan()
        let model = AppModel(scanner: stub)
        #expect(model.scanStepStatuses.allSatisfy { $0.status == .waiting })
        model.startScan()
        try await eventually { model.scanSectionsReached == [.ios] }
        #expect(model.scanStepStatuses.map(\.status) == [.done, .done, .done, .running, .waiting, .waiting, .waiting, .waiting])
        // A phase of the next repository doesn't take the steps back.
        model.receive(ScanProgress(phase: "fetch", repo: "/r2"), generation: model.scanGeneration)
        #expect(model.scanStepStatuses.map(\.status) == [.done, .done, .done, .running, .waiting, .waiting, .waiting, .waiting])
        try await eventually { await stub.isHolding }
        await stub.release()
    }

    @Test func confirmation() throws {
        let report = try standard()
        let picked = report.items(in: .worktrees)
        let c = CleanConfirmation(items: picked, freeBefore: 100)
        #expect(c.items.count == 6) // the KEEP item is left out
        #expect(c.items.first?.verdict == .remove)
        #expect(c.bytes == 10_620_000_000)
        #expect(c.freeAfter == Int64(10_620_000_100))
        #expect(c.warnings.map(\.item.name) == ["mac-app-sandbox", "episode-parts"])
        #expect(c.branchesDeleted == 3) // reader-prefetch has no branch in its details
        #expect(c == CleanConfirmation(items: picked.reversed(), freeBefore: 100))
        #expect(Set([c, c]).count == 1)
        #expect(CleanConfirmation(items: [], freeBefore: nil).freeAfter == nil)
    }

    @Test func overviewCards() throws {
        let cards = OverviewCard.cards(try standard())
        #expect(cards.map(\.section) == [.worktrees, .android, .ios, .xcode, .gradle])
        #expect(cards[0].removeCount == 4 && cards[0].reviewCount == 2)
        #expect(cards[0].id == .worktrees)
    }

    @Test func linkedItemsAndProblems() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try ScanReport.decode(Fixtures.data("problems", "scan.json"))))
        let model = AppModel(scanner: stub)
        await model.scan()
        let wt = try #require(model.report?.items.first { $0.id == "wt-watch-page-drag-minimize" })
        #expect(model.linkedItems(of: wt).map(\.id) == ["avd-BiblePlanner_watch_page_drag"])
        #expect(model.openProblems.count == 3)
        #expect(model.openProblems[0].impact == .notChecked)
        #expect(model.openProblems[0].sections == [.ios, .xcode])
        #expect(model.openProblems[0].command == "sudo xcodebuild -license accept")
        #expect(model.openProblems[1].impact == .moreToReview)
        #expect(model.openProblems[1].path == "/Users/me/StudioProjects/blitz-split")
        model.dismissProblems()
        #expect(model.openProblems.isEmpty)
        // The sidebar's badges stay after the problems were set aside.
        #expect(model.problems(in: .ios).map(\.code) == ["simctl_failed", "gh_unavailable"])
        #expect(model.problems(in: .agent).isEmpty)
        await model.scan()
        #expect(model.openProblems.count == 3)
    }

    @Test func problemDefaultsAndRoundTrip() throws {
        let p = try JSONDecoder().decode(ScanProblem.self, from: Data(#"{"message":"m","categories":"oops"}"#.utf8))
        #expect(p.code == "" && p.categories.isEmpty && p.impact == .moreToReview && p.command == nil)
        let full = ScanProblem(code: "gh_missing", message: "m", categories: ["Git worktrees"], path: "/r")
        #expect(try JSONDecoder().decode(ScanProblem.self, from: JSONEncoder().encode(full)) == full)
        #expect(full.command == "brew install gh")
        #expect(ScanProblem(code: "gh_unavailable", message: "").command == "gh auth login")
    }

    /// A scan that ends while the confirmation waits: what it changed is not removed.
    @Test func aConfirmationLeftOpenDropsWhatANewScanChanged() async throws {
        let stub = StubScanner()
        let first = try standard()
        await stub.set(scan: .success(first))
        let model = AppModel(scanner: stub)
        await model.scan()
        let safe = model.safeItems
        let changed = try #require(safe.first)
        model.requestCleanConfirmation(of: safe)
        #expect(model.confirmation?.items.count == safe.count)

        // The same item, now with work to review.
        var second = first
        let i = try #require(second.items.firstIndex { $0.id == changed.id })
        second.items[i].verdict = .review
        second.items[i].reasonCode = "uncommitted_changes"
        await stub.set(scan: .success(second))
        await model.scan()
        #expect(Set(model.confirmation?.items.map(\.id) ?? []) == Set(safe.map(\.id)).subtracting([changed.id]))

        model.confirmClean()
        try await eventually { !model.isCleaning }
        let asked = await stub.cleanedIDs.flatMap { $0 }
        #expect(!asked.isEmpty && !asked.contains { $0.hasPrefix(changed.id) })
    }

    /// What the user was shown goes to the command with each id, so the scan it starts
    /// with skips an item that is another thing by then.
    @Test func aCleanSaysWhatWasShown() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub)
        await model.scan()
        let safe = model.safeItems
        await model.clean(safe)
        let given = try #require(await stub.cleanedArguments.first)
        #expect(Set(given) == Set(safe.map { "\($0.id)=REMOVE:\($0.reasonCode ?? "")" }))
        #expect(await stub.cleanedIDs.first.map(Set.init) == Set(safe.map(\.id)))
    }

    @Test func aWorktreeSaysWhetherItsBranchGoesToo() throws {
        var item = try item("wt-watch-page-drag-minimize")
        #expect(item.deletesBranch) // a report that doesn't say: every REMOVE worktree took its branch
        item.details?["deletes_branch"] = .bool(false)
        #expect(!item.deletesBranch) // a branch that lives on, as the command says
        item.details?["deletes_branch"] = .bool(true)
        #expect(item.deletesBranch)
        item.verdict = .review
        #expect(!item.deletesBranch)
        #expect(ScanProblem(code: "worktrees_failed", message: "").impact == .notChecked)
        #expect(ScanProblem(code: "repo_not_found", message: "").impact == .moreToReview)
    }

    @Test func theFixtureScannersSecondScan() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("confirm-changed"))
        let first = try await scanner.scan(options: ScanOptions()) { _ in }
        let second = try await scanner.scan(options: ScanOptions()) { _ in }
        #expect(first.items.first { $0.id == "wt-shared-strings" }?.verdict == .remove)
        #expect(second.items.first { $0.id == "wt-shared-strings" }?.verdict == .review)
        // =VERDICT:REASON after an id is what was approved, not part of the id.
        let cleaned = try await scanner.clean(ids: ["wt-reader-prefetch=REMOVE:pr_merged"], options: ScanOptions(), stop: nil) { _ in }
        #expect(cleaned.removed.map(\.id) == ["wt-reader-prefetch"])
    }

    @Test func aConfirmationOfOnlyChangedItemsCloses() async throws {
        let stub = StubScanner()
        let first = try standard()
        await stub.set(scan: .success(first))
        let model = AppModel(scanner: stub)
        await model.scan()
        let one = try #require(model.safeItems.first)
        model.requestCleanConfirmation(of: [one])
        var second = first
        second.items.removeAll { $0.id == one.id }
        await stub.set(scan: .success(second))
        await model.scan()
        #expect(model.confirmation == nil && !model.showsCleanSheet)
        model.confirmClean()
        #expect(model.cleanState == .idle)
        #expect(await stub.cleanedIDs.isEmpty)
    }

    /// A branch that moved keeps its verdict, but is at a commit the user was not shown.
    @Test func aConfirmationDropsABranchThatMoved() async throws {
        let stub = StubScanner()
        let first = try ScanReport.decode(Fixtures.data("branches", "scan.json"))
        await stub.set(scan: .success(first))
        let model = AppModel(scanner: stub)
        await model.scan()
        let branch = try #require(first.items.first { $0.isBranch && $0.facts.head != nil && [$0].cleanable.count == 1 })
        model.requestCleanConfirmation(of: [branch])
        #expect(model.confirmation?.items.map(\.id) == [branch.id])
        var second = first
        let i = try #require(second.items.firstIndex { $0.id == branch.id })
        second.items[i].details?["head"] = .string("ffffffffffffffffffffffffffffffffffffffff")
        #expect(second.items[i].cleanID != branch.cleanID)
        await stub.set(scan: .success(second))
        await model.scan()
        #expect(model.confirmation == nil && !model.showsCleanSheet)
    }

    @Test func tryAgainLeavesAnItemThatChanged() async throws {
        let stub = StubScanner()
        let first = try standard()
        await stub.set(scan: .success(first))
        let model = AppModel(scanner: stub)
        await model.scan()
        let item = try #require(model.safeItems.first)
        var second = first
        let i = try #require(second.items.firstIndex { $0.id == item.id })
        second.items[i].verdict = .review
        await stub.set(scan: .success(second))
        await model.scan()
        #expect(!model.canRetry(item))
        #expect(try model.canRetry(#require(model.safeItems.first)))
        model.retryClean(item)
        #expect(model.cleanState == .idle)
        #expect(await stub.cleanedIDs.isEmpty)
    }

    @Test func cleanSheetFlow() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub)
        await model.scan()
        model.requestCleanConfirmation(of: model.items(in: .worktrees, filter: .keep))
        #expect(model.confirmation == nil && !model.showsCleanSheet)
        model.requestCleanConfirmation(of: model.safeItems)
        #expect(model.showsCleanSheet)
        #expect(model.confirmation?.items.count == model.safeItems.count)
        #expect(!model.scanJustFinished)
        model.closeCleanSheet()
        #expect(model.confirmation == nil && !model.showsCleanSheet)
        model.confirmClean() // nothing pending
        #expect(model.cleanState == .idle)
        model.requestCleanConfirmation(of: model.checkedItems(in: .worktrees))
        model.confirmClean()
        #expect(model.isCleaning)
        #expect(model.showsCleanSheet)
        try await eventually { !model.isCleaning }
        model.closeCleanSheet()
        #expect(model.cleanState == .idle)

        // Done in the menu bar while the sheet shows the result closes the sheet too.
        model.requestCleanConfirmation(of: model.checkedItems(in: .xcode))
        model.confirmClean()
        try await eventually { !model.isCleaning }
        #expect(model.showsCleanSheet)
        model.dismissClean()
        #expect(!model.showsCleanSheet)

        // A scan started while the confirmation was up: Remove cleans nothing and the sheet closes.
        model.requestCleanConfirmation(of: model.checkedItems(in: .gradle))
        await stub.holdNextScan()
        model.startScan()
        model.confirmClean()
        #expect(!model.isCleaning && !model.showsCleanSheet)
        try await eventually { await stub.isHolding }
        await stub.release()
    }
}
