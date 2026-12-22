import Foundation
import Testing
@testable import MobcleanKit

/// "Remove without asking": what goes with the setting on, and everything that must not.
@MainActor
@Suite struct WithoutAskingTests {
    private typealias T = AgentRequestTests
    private let scanner = StubScanner()
    private let preferences: Preferences
    private let model: AgentRequests
    private let defaults = UserDefaults(suiteName: "without-asking-\(UUID())")!

    init() {
        preferences = Preferences(defaults: defaults)
        model = AgentRequests(scanner: scanner, preferences: preferences)
    }

    private func checked(_ items: [Item], problems: [ScanProblem] = []) async throws -> AgentRequest {
        await scanner.set(scan: .success(ScanReport(items: items, problems: problems)))
        let r = try model.submit(ids: items.map(\.id), from: claude)
        await model.idle()
        return try #require(model.request(r.id))
    }

    private var arguments: [[String]] { get async { await scanner.approvals.map(\.arguments) } }

    @Test func offByDefaultAndKeptInThePreferences() async throws {
        #expect(!preferences.agentsRemoveWithoutAsking)
        #expect(try await checked([T.safe]).state == .waiting)
        #expect(await arguments.isEmpty)
        preferences.agentsRemoveWithoutAsking = true
        #expect(Preferences(defaults: defaults).agentsRemoveWithoutAsking)
        // Turning it on doesn't answer what was already asked.
        #expect(model.waiting.count == 1)
    }

    @Test func safeItemsGo() async throws {
        preferences.agentsRemoveWithoutAsking = true
        var waited = 0, told: [AgentRequest] = [], cleaned: Set<String> = []
        model.onWaiting = { _ in waited += 1 }
        model.onRemovedWithoutAsking = { told.append($0) }
        model.onCleaned = { cleaned = $0 }
        let r = try await checked([T.safe, T.branch, T.used])
        #expect(r.endedWithoutAsking && waited == 0 && told.map(\.id) == [r.id] && cleaned == [T.safe.id, T.branch.id])
        // The verdict and reason are stated, as for what the user approves.
        #expect(await arguments == [["aaaaaaaaaaaa=REMOVE:pr_merged", "dddddddddddd@b0edce0aa=REMOVE:pr_merged"]])
        #expect(await scanner.approvals[0].answers == RequestAnswer(agent: "claude-code", requestID: r.id, asked: nil))
        #expect(await scanner.cleanOptions.map(\.noFetch) == [false])
        let reply = AgentReply.Request(r)
        #expect(reply.state == "done" && reply.items.map(\.outcome) == ["removed", "removed", "kept"])
    }

    @Test func anItemForReviewWaitsForItsTick() async throws {
        preferences.agentsRemoveWithoutAsking = true
        var waiting: [AgentRequest] = []
        model.onWaiting = { waiting.append($0) }
        let r = try await checked([T.risky, T.safe])
        // The safe one went, and the other is asked about, unticked.
        #expect(r.state == .waiting && waiting == [r] && r.offered == [T.risky] && r.ticked.isEmpty && r.askedCount == 1)
        #expect(await arguments == [["aaaaaaaaaaaa=REMOVE:pr_merged"]])
        #expect(!model.approve(r.id))
        model.setTicked(true, item: T.safe.id, in: r.id)
        #expect(model.request(r.id)?.ticked.isEmpty == true)
        let early = AgentReply.Request(r)
        #expect(early.state == "waiting" && early.items.map(\.outcome) == [nil, "removed"] && early.freed_bytes == 100)
        model.setTicked(true, item: T.risky.id, in: r.id)
        #expect(model.approve(r.id))
        await model.idle()
        #expect(await arguments.last == ["bbbbbbbbbbbb=REVIEW:unpushed_commits"])
        #expect(await scanner.approvals.last?.answers.asked == 1)
        let after = try #require(model.request(r.id))
        #expect(!after.endedWithoutAsking && after.outcome?.removedCount == 2 && after.outcome?.result.freedBytes == 200)
        #expect(AgentReply.Request(after).items.map(\.outcome) == ["removed", "removed"])
    }

    @Test func onlyItemsForReview() async throws {
        preferences.agentsRemoveWithoutAsking = true
        let r = try await checked([T.risky])
        #expect(r.state == .waiting && r.withoutAsking == nil)
        #expect(await arguments.isEmpty)
    }

    @Test func afterAFailedFetchTheUserIsAsked() async throws {
        preferences.agentsRemoveWithoutAsking = true
        let fetch = ScanProblem(code: "fetch_failed", message: "offline", categories: ["Git worktrees", SidebarSection.branchCategory], path: "/repo")
        // Ignored in the lists, and it still counts.
        preferences.ignoredProblems = [fetch]
        let simulator = T.item("eeeeeeeeeeee", .remove, "task_merged", category: "iOS simulators")
        let r = try await checked([T.safe, T.branch, simulator], problems: [fetch])
        #expect(r.state == .waiting && r.offered == [T.safe, T.branch])
        #expect(await arguments == [["eeeeeeeeeeee=REMOVE:task_merged"]])
    }

    @Test func deniedAfterSomeWentRecordsOnlyTheRest() async throws {
        preferences.agentsRemoveWithoutAsking = true
        let r = try await checked([T.safe, T.risky])
        model.deny(r.id)
        await model.idle()
        #expect(await scanner.recorded.map { $0.items.map(\.id) } == [[T.risky.id]])
        let reply = AgentReply.Request(try #require(model.request(r.id)))
        #expect(reply.state == "denied" && reply.items.map(\.outcome) == ["removed", nil] && reply.freed_bytes == 100)
        #expect(await arguments.count == 1)
    }

    @Test func turnedOffWhileItIsChecked() async throws {
        preferences.agentsRemoveWithoutAsking = true
        await scanner.set(scan: .success(ScanReport(items: [T.safe])))
        await scanner.holdNextScan()
        let r = try model.submit(ids: [T.safe.id], from: claude)
        while await !scanner.isHolding { await Task.yield() }
        preferences.agentsRemoveWithoutAsking = false
        await scanner.release()
        await model.idle()
        #expect(model.request(r.id)?.state == .waiting)
        #expect(await arguments.isEmpty)
    }

    /// The clean waits for its turn behind other work: the setting is read again then.
    @Test func turnedOffWhileItWaitsForItsTurn() async throws {
        preferences.agentsRemoveWithoutAsking = true
        await scanner.whenItsTurnComes { [preferences] in await MainActor.run { preferences.agentsRemoveWithoutAsking = false } }
        let r = try await checked([T.safe])
        #expect(r.state == .waiting && r.ticked == [T.safe.id] && r.withoutAsking == nil)
        #expect(await arguments.isEmpty)
        // Off and on again meanwhile: the user wanted to be asked.
        await scanner.whenItsTurnComes { [preferences] in
            await MainActor.run { preferences.agentsRemoveWithoutAsking = false; preferences.agentsRemoveWithoutAsking = true }
        }
        preferences.agentsRemoveWithoutAsking = true
        #expect(try await checked([T.branch]).state == .waiting)
        #expect(await arguments.isEmpty)
    }

    @Test func turnedOffWhileItRemoves() async throws {
        preferences.agentsRemoveWithoutAsking = true
        let second = T.item("eeeeeeeeeeee", .remove, "pr_merged")
        await scanner.set(scan: .success(ScanReport(items: [T.safe, second])))
        await scanner.holdNextClean()
        let id = try model.submit(ids: [T.safe.id, second.id], from: claude).id
        while await !scanner.isHolding { await Task.yield() }
        #expect(model.request(id)?.isWithoutAsking == true && model.isWorking)
        #expect(!model.approve(id))
        preferences.agentsRemoveWithoutAsking = false
        await scanner.release()
        await model.idle()
        // The one being removed ends, and the user is asked about the other.
        let r = try #require(model.request(id))
        #expect(r.state == .waiting && r.offered == [second] && r.ticked == [second.id] && r.wentWithoutAsking(T.safe.id))
        #expect(await arguments.count == 1)
    }

    /// Disconnecting stops what the agent has going without asking: nobody approved the rest.
    @Test func disconnectedWhileItRemoves() async throws {
        preferences.agentsRemoveWithoutAsking = true
        var connected = true
        model.isConnected = { _ in connected }
        let second = T.item("eeeeeeeeeeee", .remove, "pr_merged")
        await scanner.set(scan: .success(ScanReport(items: [T.safe, second])))
        await scanner.holdNextClean()
        let id = try model.submit(ids: [T.safe.id, second.id], from: claude).id
        while await !scanner.isHolding { await Task.yield() }
        connected = false
        model.cancel(agent: claude.id)
        // Connected again before the item ends: the request stays canceled.
        connected = true
        // Told once more, as turning the setting off right after would: still one stop.
        model.stopAfterCurrentItem(id)
        await scanner.release()
        await model.idle()
        let r = try #require(model.request(id))
        #expect(r.state == .canceled)
        #expect(r.wentWithoutAsking(T.safe.id) && !r.wentWithoutAsking(second.id))
        #expect(await arguments.count == 1)
    }

    @Test func disconnectedBeforeItStarts() async throws {
        preferences.agentsRemoveWithoutAsking = true
        var connected = true
        model.isConnected = { _ in connected }
        await scanner.whenItsTurnComes { await MainActor.run { connected = false } }
        #expect(try await checked([T.safe]).state == .canceled)
        #expect(await arguments.isEmpty)
    }

    @Test func aChangedItemStaysAndIsNotAskedAbout() async throws {
        preferences.agentsRemoveWithoutAsking = true
        let skip = CleanResult.Skipped(id: T.safe.id, reason: "it changed", reasonCode: "changed", itemVerdict: .review)
        await scanner.set(clean: T.safe.id, .success(CleanResult(skipped: [skip])))
        let r = try await checked([T.safe])
        #expect(r.endedWithoutAsking && r.outcome?.removedCount == 0)
        #expect(AgentReply.Request(r).items[0].outcome_code == "changed")
        #expect(await arguments.count == 1)
    }

    @Test func aCleanThatDiesAsksAboutWhatItDidNotTry() async throws {
        preferences.agentsRemoveWithoutAsking = true
        await scanner.set(cleanThrows: .failed(status: 9, message: "killed"), afterStarting: false)
        let r = try await checked([T.safe])
        #expect(r.state == .waiting && r.offered == [T.safe] && r.withoutAsking == nil)
        #expect(await arguments.count == 1)
    }

    /// `clean` prints a result even when it couldn't run: nothing was tried.
    @Test func aCleanThatCouldNotRunAsksAboutEverything() async throws {
        preferences.agentsRemoveWithoutAsking = true
        await scanner.set(clean: T.safe.id, .success(CleanResult(error: "bad flag")))
        var told = 0
        model.onRemovedWithoutAsking = { _ in told += 1 }
        let r = try await checked([T.safe, T.used])
        #expect(r.state == .waiting && r.offered == [T.safe] && r.withoutAsking == nil && told == 0)
    }

    @Test func aFailureBeforeIsNotTheEndOfWhatWasApproved() async throws {
        preferences.agentsRemoveWithoutAsking = true
        let second = T.item("eeeeeeeeeeee", .remove, "pr_merged")
        await scanner.set(cleanThrows: .failed(status: 9, message: "killed"), afterStarting: true)
        let r = try await checked([T.safe, second, T.risky, T.used])
        #expect(r.state == .waiting && r.withoutAsking?.halfway == second.id && r.offered == [T.risky])
        await scanner.stopThrowing()
        model.setTicked(true, item: T.risky.id, in: r.id)
        model.approve(r.id)
        await model.idle()
        let after = try #require(model.request(r.id))
        #expect(after.outcome?.error == nil && after.outcome?.halfway == nil && after.outcome?.failedItems.map(\.item) == [second])
        #expect(AgentReply.Request(after).state == "done")
        // The kept item was never the user's to approve.
        #expect(await scanner.approvals.last?.answers.asked == 1)
    }

    @Test func deniedWhileItRemoves() async throws {
        preferences.agentsRemoveWithoutAsking = true
        let second = T.item("eeeeeeeeeeee", .remove, "pr_merged")
        await scanner.set(scan: .success(ScanReport(items: [T.safe, second, T.risky])))
        await scanner.holdNextClean()
        var waited = 0
        model.onWaiting = { _ in waited += 1 }
        let id = try model.submit(ids: [T.safe.id, second.id, T.risky.id], from: claude).id
        while await !scanner.isHolding { await Task.yield() }
        model.deny(id)
        guard case .removing(let p) = model.request(id)?.state else { Issue.record("not removing"); return }
        #expect(p.stopRequested)
        await scanner.release()
        await model.idle()
        #expect(model.request(id)?.state == .denied && waited == 0)
        #expect(await scanner.recorded.map { $0.items.map(\.id) } == [[second.id, T.risky.id]])
    }

    @Test func theUserGetsAllTheTimeToAnswer() async throws {
        preferences.agentsRemoveWithoutAsking = true
        final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }
        let clock = Clock()
        let model = AgentRequests(scanner: scanner, preferences: preferences, now: { clock.now })
        await scanner.set(scan: .success(ScanReport(items: [T.safe, T.risky])))
        await scanner.holdNextClean()
        let id = try model.submit(ids: [T.safe.id, T.risky.id], from: claude).id
        while await !scanner.isHolding { await Task.yield() }
        clock.now += AgentRequests.lifetime + 60
        await scanner.release()
        await model.idle()
        #expect(model.request(id)?.state == .waiting && model.request(id)?.minutesLeft(at: clock.now) == 10)
        clock.now += AgentRequests.lifetime
        model.expireOverdue()
        #expect(model.request(id)?.state == .expired)
        await model.idle()
    }

    /// Reading the connections again finds it disconnected: nobody is told it waits.
    @Test func canceledAsItWouldStart() async throws {
        preferences.agentsRemoveWithoutAsking = true
        model.beforeApproving = { [weak model] in model?.cancel(agent: "claude-code") }
        var waited = 0
        model.onWaiting = { _ in waited += 1 }
        #expect(try await checked([T.safe]).state == .canceled && waited == 0)
        #expect(await arguments.isEmpty)
    }

    @Test func keptItemsAndUnknownIDs() async throws {
        preferences.agentsRemoveWithoutAsking = true
        #expect(try await checked([T.used]).state == .refused(.nothingToRemove))
        await scanner.set(scan: .success(ScanReport(items: [T.safe])))
        let r = try model.submit(ids: [T.safe.id, T.risky.id], from: codex)
        await model.idle()
        #expect(model.request(r.id)?.state == .refused(.unknownIDs))
        #expect(await arguments.isEmpty)
    }

    /// The CLI is told, and it refuses an item for review (internal/scan/request.go).
    @Test func theFlags() {
        #expect(RequestAnswer(agent: "codex", requestID: "req-1", asked: nil).flags == ["--agent", "codex", "--request", "req-1", "--without-asking"])
        #expect(RequestAnswer(agent: "codex", requestID: "req-1", asked: 3).flags == ["--agent", "codex", "--request", "req-1", "--asked", "3"])
    }

    @Test func theCLIDoesNotRunWhenItMayNotStart() async throws {
        let runner = FakeRunner(stdout: #"{"removed":[]}"#)
        let approved = try #require(ApprovedItem(T.safe))
        for scanner in [CLIScanner(locator: .fake, runner: runner), FixtureScanner(directory: Fixtures.url("standard"))] as [any ScannerClient] {
            await #expect(throws: ScannerError.notStarted) {
                try await scanner.clean(approved: [approved], answering: .init(agent: "codex", requestID: "req-1", asked: nil), options: ScanOptions(),
                                        stop: nil, mayStart: { false }) { _ in }
            }
        }
        #expect(runner.calls.isEmpty)
    }
}

@MainActor
@Suite struct AgentHistoryEntriesTests {
    private func rec(_ minutesAgo: Double, _ name: String, event: HistoryRecord.Event = .removed, category: String = "Git worktrees",
                     bytes: Int64 = 10, agent: String? = nil, request: HistoryRecord.Request? = nil) -> HistoryRecord {
        HistoryRecord(time: Date(timeIntervalSince1970: 1_800_000_000 - minutesAgo * 60), event: event, itemID: "id-\(name)", category: category,
                      name: name, bytes: bytes, agent: agent, request: request)
    }

    @Test func aRequestIsOneLine() {
        let alone = HistoryRecord.Request(id: "req-1", withoutAsking: true), approved = HistoryRecord.Request(id: "req-1", asked: 2, approved: 1)
        let branch = SidebarSection.branchCategory
        let records = [
            // In turns, and with a long worktree in between.
            rec(0, "a", agent: "codex", request: alone), rec(1, "b", category: branch, agent: "codex", request: alone), rec(20, "c", agent: "codex", request: alone),
            rec(2, "d", agent: "codex", request: approved),
            // The user's own, at the same time; and an agent's from before requests were kept.
            rec(3, "mine"), rec(4, "old", agent: "codex"),
        ]
        let groups = HistoryGroup.groups(records)
        #expect(Set(groups.map { $0.removed.map(\.name) }) == [["a", "c"], ["b"], ["d"], ["mine"], ["old"]])
        #expect(Set(groups.map(\.id)).count == 5)
        #expect(groups.first { $0.removed[0].name == "d" }?.request?.approved == 1)
    }

    @Test func theFilter() async {
        let scanner = StubScanner()
        await scanner.set(history: [
            rec(0, "a", agent: "codex", request: .init(id: "req-1", withoutAsking: true)), rec(5, "b", bytes: 7, agent: "codex", request: .init(id: "req-2", asked: 5, approved: 4)),
            rec(6, "mine"), rec(7, "req-3", event: .denied, agent: "codex"), rec(8, "req-4", event: .expired, agent: "codex"),
            rec(9, "back", event: .restored, agent: "codex"), rec(10, "myback", event: .restored), rec(11, "new", event: .unknown),
        ])
        let model = AppModel(scanner: scanner)
        await model.refreshDiskAndHistory()
        #expect(model.shownHistory.count == 6)
        #expect(model.shownHistory.map(\.time) == model.shownHistory.map(\.time).sorted(by: >))
        model.historyFilter = .mine
        #expect(model.shownHistory.map(\.agent) == [nil])
        model.historyOnlyBackups = true
        #expect(model.shownHistory.isEmpty)
        model.showHistory(.agents)
        #expect(model.section == .history && model.shownHistory.count == 5 && model.shownHistory.allSatisfy { $0.agent == "codex" })
        #expect(model.agentsFreed.withoutAsking == 10 && model.agentsFreed.approved == 7 && model.agentsFreed.total == 17)
    }

    @Test func recordsWithAndWithoutARequestDecode() throws {
        let recs = try HistoryRecord.decodeList(Data("""
        [{"time":"2026-12-19T09:02:11Z","event":"removed","id":"a","agent":"codex","request":{"id":"req-01234567","asked":5,"approved":4}},
         {"time":"2026-12-19T09:02:11Z","event":"removed","id":"b","agent":"codex","request":{"id":"req-01234567","without_asking":true,"later":1}},
         {"time":"2026-12-19T09:02:11Z","event":"removed","id":"c","agent":"codex","request":"another shape"},
         {"time":"2026-12-19T09:02:11Z","id":"d"}]
        """.utf8))
        #expect(recs.map(\.request) == [.init(id: "req-01234567", asked: 5, approved: 4), .init(id: "req-01234567", withoutAsking: true), nil, nil])
    }
}
