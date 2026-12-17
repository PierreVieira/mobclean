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
        #expect(try item("wt-watch-page-drag-minimize").deletesMergedBranch)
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
        #expect(try item("wt-mac-app-sandbox").backupRefName == "refs/mobclean/mac-app-sandbox")
    }

    @Test func keptGroups() throws {
        let groups = KeptGroup.groups(of: try standard().items)
        #expect(groups.map(\.group) == [.inUse, .taskOpen, .yours])
        #expect(groups[0].items.map(\.name) == ["Pixel_9", "Gradle 9.9.3"])
        #expect(groups[0].bytes == 13_300_000_000)
        #expect(KeptGroup(reasonCode: "project_exists") == .projectNeedsIt)
        #expect(KeptGroup(reasonCode: "something_new") == .yours)
        #expect(KeptGroup.inUse.id == "inUse")
    }

    @Test func scanSteps() async throws {
        #expect(ScanStep(phase: "prs") == .pullRequests)
        #expect(ScanStep(phase: "emulators") == .worktrees)
        #expect(ScanStep(phase: "agent") == .gradle)
        #expect(ScanStep(phase: "sizes") == .sizes)
        #expect(ScanStep(phase: "fetch")?.id == "fetch")
        #expect(ScanStep(phase: "?") == nil)
        #expect(ScanStep(phase: "simulators") == .simulators)
        #expect(ScanStep(phase: "derived_data") == .xcode)
        let stub = StubScanner()
        await stub.set(progress: [ScanProgress(phase: "simulators")])
        await stub.holdNextScan()
        let model = AppModel(scanner: stub)
        #expect(model.scanStepStatuses.allSatisfy { $0.status == .waiting })
        model.startScan()
        try await eventually { model.scanSectionsReached == [.ios] }
        #expect(model.scanStepStatuses.map(\.status) == [.done, .done, .done, .running, .waiting, .waiting, .waiting])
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
        #expect(c.mergedBranches == 3)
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
        #expect(model.openProblems[0].section == .ios)
        #expect(model.openProblems[0].command == "sudo xcodebuild -license accept")
        model.dismissProblems()
        #expect(model.openProblems.isEmpty)
        await model.scan()
        #expect(model.openProblems.count == 3)
    }

    @Test func problemDefaultsAndRoundTrip() throws {
        let p = try JSONDecoder().decode(ScanProblem.self, from: Data(#"{"message":"m","impact":"weird","section":"nowhere"}"#.utf8))
        #expect(p.impact == .moreToReview && p.section == nil)
        let full = ScanProblem(code: "c", message: "m", impact: .notChecked, section: .xcode, command: "x")
        #expect(try JSONDecoder().decode(ScanProblem.self, from: JSONEncoder().encode(full)) == full)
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
    }
}
