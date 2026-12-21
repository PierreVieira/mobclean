import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite struct AgentReviewTests {
    private let scanner = StubScanner()
    private let requests: AgentRequests
    private let review: AgentReview

    typealias T = AgentRequestTests

    init() {
        requests = AgentRequests(scanner: scanner, preferences: Preferences(defaults: freshDefaults()))
        review = AgentReview(requests: requests, sleep: { _ in })
    }

    private func arrive(_ items: [Item], from agent: AgentConnection = claude, problems: [ScanProblem] = []) async throws -> AgentRequest {
        await scanner.set(scan: .success(ScanReport(items: items, problems: problems)))
        let r = try requests.submit(ids: items.map(\.id), from: agent)
        await requests.idle()
        return try now(r.id)
    }

    private func now(_ id: String) throws -> AgentRequest { try #require(requests.request(id)) }

    @Test func aRequestThatArrivesDoesNotSwapThePanel() async throws {
        review.panelOpened()
        #expect(review.panel == .own)
        let a = try await arrive([T.safe])
        #expect(review.panel == .own && review.notInPanel.map(\.id) == [a.id])
        review.showRequestsInPanel()
        #expect(review.panel == .request(a.id) && review.notInPanel.isEmpty)
        let b = try await arrive([T.risky], from: codex)
        #expect(review.panel == .request(a.id) && review.notInPanel.map(\.id) == [b.id])
        review.panelClosed()
        review.panelOpened()
        #expect(review.panel == .list([a.id, b.id]))
        let c = try await arrive([T.branch], from: codex)
        #expect(review.panel == .list([a.id, b.id]) && review.notInPanel.map(\.id) == [c.id])
    }

    @Test func theUsersOwnCleanComesFirst() async throws {
        var cleaning = true
        let review = AgentReview(requests: requests, ownCleanShows: { cleaning })
        let a = try await arrive([T.safe])
        review.panelOpened()
        cleaning = false
        #expect(review.panel == .own && review.notInPanel == [a])
        review.panelClosed()
        #expect(review.panel == .request(a.id))
    }

    @Test func nothingIsApprovedBeforeItWasOnScreen() async throws {
        let (held, release) = AsyncStream<Void>.makeStream()
        let review = AgentReview(requests: requests, sleep: { _ in for await _ in held {} })
        let r = try await arrive([T.safe])
        review.review(r.id)
        #expect(!review.approve(r, items: r.tickedItems, on: .sheet))
        let settling = Task { await review.settle(r.id, on: .sheet) }
        await Task.yield()
        #expect(!review.approve(r, items: r.tickedItems, on: .sheet))
        release.finish()
        await settling.value
        // Seen in the sheet says nothing of the panel.
        #expect(!review.approve(r, items: r.tickedItems, on: .panel))
        #expect(review.approve(r, items: r.tickedItems, on: .sheet))
        #expect(!review.approve(r, items: r.tickedItems, on: .sheet))
        await requests.idle()
        #expect(await scanner.approvals.count == 1)
    }

    @Test func aScreenThatClosedHasToSettleAgain() async throws {
        let r = try await arrive([T.safe])
        review.review(r.id)
        await review.settle(r.id, on: .sheet)
        review.closeReview()
        review.review(r.id)
        #expect(!review.isSettled(r.id, on: .sheet))
        review.panelOpened()
        await review.settle(r.id, on: .panel)
        #expect(review.isSettled(r.id, on: .panel))
        review.panelClosed()
        review.panelOpened()
        #expect(!review.isSettled(r.id, on: .panel))
        await review.settle(r.id, on: .panel)
        review.left(.panel)
        #expect(!review.isSettled(r.id, on: .panel))
        // The view went away before its time.
        let gone = Task { await review.settle(r.id, on: .panel) }
        gone.cancel()
        await gone.value
        #expect(!review.approve(r, items: r.tickedItems, on: .panel))
        #expect(await scanner.approvals.isEmpty)
    }

    /// Asked again for what is on screen, a surface keeps its wait.
    @Test func showingTheSameRequestAgainKeepsItSettled() async throws {
        let a = try await arrive([T.safe])
        review.review(a.id)
        await review.settle(a.id, on: .sheet)
        review.review(a.id)
        #expect(review.isSettled(a.id, on: .sheet))
        review.panelOpened()
        await review.settle(a.id, on: .panel)
        let b = try await arrive([T.risky], from: codex)
        review.deny([b.id])
        review.dismiss(b.id)
        #expect(review.panel == .request(a.id) && review.isSettled(a.id, on: .panel))
        review.review(b.id)
        #expect(!review.isSettled(b.id, on: .sheet) && !review.isSettled(a.id, on: .sheet))
    }

    @Test func onlyWhatWasSeenIsApproved() async throws {
        let r = try await arrive([T.safe, T.risky])
        await review.settle(r.id, on: .sheet)
        requests.setTicked(true, item: T.risky.id, in: r.id)
        // The screen still shows it unticked.
        #expect(!review.approve(r, items: r.tickedItems, on: .sheet))
        // Nor an item that isn't ticked.
        let unticked = try await arrive([T.risky], from: codex)
        await review.settle(unticked.id, on: .sheet)
        #expect(!review.approve(unticked, items: [T.risky], on: .sheet))
        #expect(!review.approve(unticked, items: [], on: .sheet))
        #expect(await scanner.approvals.isEmpty)
    }

    /// The menu bar's button takes the safe items, and leaves one for review even when it
    /// was ticked in the list.
    @Test func theMenuBarApprovesOnlySafeItems() async throws {
        let r = try await arrive([T.safe, T.risky, T.branch])
        requests.setTicked(true, item: T.risky.id, in: r.id)
        requests.setTicked(false, item: T.branch.id, in: r.id)
        let seen = try now(r.id)
        #expect(seen.quickItems == [T.safe] && seen.reviewItems == [T.risky])
        review.panelOpened()
        await review.settle(r.id, on: .panel)
        #expect(review.approve(seen, items: seen.quickItems, on: .panel))
        await requests.idle()
        #expect(await scanner.approvals.map(\.arguments) == [["aaaaaaaaaaaa=REMOVE:pr_merged"]])
        #expect(AgentReply.Request(try now(r.id)).items.map(\.outcome) == ["removed", "not_approved", "not_approved"])
    }

    @Test func theMenuBarSendsToTheListWhatItCantShow() async throws {
        let many = (0..<6).map { T.item("00000000000\($0)", .remove, "pr_merged") }
        #expect(try await arrive(many).quickItems.isEmpty)
        let fetch = ScanProblem(code: "fetch_failed", message: "offline", categories: ["Git worktrees"], path: "/repo")
        #expect(try await arrive([T.safe], from: codex, problems: [fetch]).quickItems.isEmpty)
    }

    @Test func aDeniedRequestSaysSoUntilThePanelCloses() async throws {
        let r = try await arrive([T.safe])
        review.panelOpened()
        review.deny([r.id])
        #expect(review.panel == .request(r.id) && review.shown.map(\.state) == [.denied])
        review.panelClosed()
        #expect(review.shown.isEmpty && review.panel == .own)
        await requests.idle()
    }

    @Test func denyingAllOfThemLeavesNoneBehind() async throws {
        let a = try await arrive([T.safe]), b = try await arrive([T.risky], from: codex), c = try await arrive([T.branch], from: codex)
        requests.cancel(agent: "claude-code")
        review.panelOpened()
        review.deny([b.id, c.id])
        #expect(review.panel == .list([a.id, b.id, c.id]))
        review.panelClosed()
        // The one the user didn't end is still news.
        #expect(review.shown.map(\.id) == [a.id])
        await requests.idle()
    }

    @Test func endingsArePutAwayOnceSeen() async throws {
        let a = try await arrive([T.safe]), b = try await arrive([T.risky], from: codex), c = try await arrive([T.branch], from: codex)
        review.panelOpened()
        requests.cancel(agent: "codex")
        // They stay in their rows.
        #expect(review.panel == .list([a.id, b.id, c.id]))
        review.dismiss(a.id)
        #expect(review.shown.count == 3)
        review.dismiss(b.id)
        #expect(review.panel == .list([a.id, c.id]))
        review.dismiss(c.id)
        review.deny([a.id])
        review.dismiss(a.id)
        #expect(review.panel == .own)
        await requests.idle()
    }

    @Test func closingTheSheetAnswersNothing() async throws {
        let r = try await arrive([T.safe])
        review.review("req-none")
        #expect(review.reviewing == nil)
        review.review(r.id)
        review.closeReview()
        #expect(review.reviewing == nil && requests.request(r.id)?.state == .waiting)
        review.review(r.id)
        requests.cancel(agent: "claude-code")
        // It stays, to say what happened.
        #expect(review.reviewing == r.id)
        review.closeReview()
        #expect(review.shown.isEmpty)
        review.closeReview()
    }

    @Test func theNotificationGoesWhenItIsAnswered() async throws {
        var over: [String] = []
        requests.onNotWaiting = { over.append($0) }
        let a = try await arrive([T.safe]), b = try await arrive([T.risky], from: codex)
        requests.setTicked(false, item: T.safe.id, in: a.id)
        requests.setTicked(true, item: T.safe.id, in: a.id)
        #expect(over.isEmpty)
        requests.approve(a.id)
        requests.deny(b.id)
        #expect(over == [a.id, b.id])
        await requests.idle()
    }

    @Test func timeLeftIsRoundedUp() async throws {
        let r = try await arrive([T.safe])
        #expect(r.minutesLeft(at: r.expiresAt.addingTimeInterval(-61)) == 2)
        #expect(r.minutesLeft(at: r.expiresAt.addingTimeInterval(-60)) == 1)
        #expect(r.minutesLeft(at: r.expiresAt.addingTimeInterval(5)) == 0)
    }

    @Test func namesAreShownOnOneLine() {
        #expect(AgentConnection(id: "x", name: "Claude\nCode\u{202E} \t!").displayName == "Claude Code !")
        #expect(AgentConnection(id: "x", name: " \u{200B}\n").displayName == "x")
        #expect(AgentConnection(id: "x", name: String(repeating: "a", count: 99)).displayName.count == 40)
        #expect("**bold** %@ [a](b)".onOneLine == "**bold** %@ [a](b)")
        // Joiners make one emoji, and some scripts need them.
        #expect("👨\u{200D}👩\u{200D}👧 می\u{200C}خواهم".onOneLine == "👨\u{200D}👩\u{200D}👧 می\u{200C}خواهم")
    }

    /// Fixtures only deliver requests: each still waits for the user.
    @Test func fixtureRequestsWaitForTheUser() async throws {
        let fixtures = FixtureScanner(directory: Fixtures.url("standard"))
        let service = try AgentService(scanner: fixtures, preferences: Preferences(defaults: freshDefaults()),
                                       requests: Fixtures.url("agents").appendingPathComponent("queue.json"))
        service.start()
        #expect(service.status == .off)
        while service.requests.waiting.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(service.requests.requests.map(\.agent.name) == ["Claude Code", "Codex"])
        #expect(try await fixtures.scan(options: ScanOptions()) { _ in }.items.contains { $0.id == "wt-shared-strings" })
        // The connection is there, so the user can approve.
        let first = service.requests.waiting[0]
        #expect(service.requests.approve(first.id))
        await service.requests.idle()
        #expect(try await !fixtures.scan(options: ScanOptions()) { _ in }.items.contains { $0.id == "wt-shared-strings" })
    }
}
