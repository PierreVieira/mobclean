import Foundation
import Testing
@testable import MobcleanKit

let claude = AgentConnection(id: "claude-code", name: "Claude Code")
let codex = AgentConnection(id: "codex", name: "Codex")

/// A request's clock, moved by the test.
@MainActor
private final class Clock {
    var now = Date(timeIntervalSince1970: 1_800_000_000.5)
}

@MainActor
@Suite struct AgentRequestTests {
    private let scanner = StubScanner()
    private let clock = Clock()
    private let preferences: Preferences
    private let model: AgentRequests

    nonisolated static let safe = item("aaaaaaaaaaaa", .remove, "pr_merged")
    nonisolated static let risky = item("bbbbbbbbbbbb", .review, "unpushed_commits")
    nonisolated static let used = item("cccccccccccc", .keep, "task_open")
    nonisolated static let branch = item("dddddddddddd", .remove, "pr_merged", category: SidebarSection.branchCategory,
                             details: ["head": .string("b0edce0aa"), "repo": .string("/repo")])

    nonisolated static func item(_ id: String, _ verdict: Verdict, _ code: String?, category: String = "Git worktrees",
                     details: [String: JSONValue]? = nil) -> Item {
        Item(id: id, category: category, name: "name-" + id.prefix(1), path: "/repo/" + id, bytes: 100, verdict: verdict, reason: "why",
             reasonCode: code, details: details)
    }

    init() {
        preferences = Preferences(defaults: UserDefaults(suiteName: "agents-\(UUID())")!)
        let clock = clock
        model = AgentRequests(scanner: scanner, preferences: preferences, now: { clock.now })
    }

    /// A request for `items`, checked against a scan that found `found`.
    private func checked(_ items: [Item], found: [Item]? = nil, problems: [ScanProblem] = []) async throws -> AgentRequest {
        await scanner.set(scan: .success(ScanReport(items: found ?? items, problems: problems)))
        let r = try model.submit(ids: items.map(\.id), from: claude)
        #expect(r.state == .checking)
        await model.idle()
        return try #require(model.request(r.id))
    }

    private func nothingRemoved() async {
        #expect(await scanner.approvals.isEmpty)
        #expect(await scanner.cleanedIDs.isEmpty)
    }

    @Test func reviewItemsArriveUntickedAndKeptOnesCantBeTicked() async throws {
        var told: [String] = []
        model.onWaiting = { told.append($0.id) }
        let r = try await checked([Self.safe, Self.risky, Self.used])
        #expect(r.state == .waiting && told == [r.id] && model.waiting == [r])
        #expect(r.ticked == [Self.safe.id])
        #expect(r.offered.map(\.id) == [Self.safe.id, Self.risky.id] && r.kept == [Self.used])
        model.setTicked(true, item: Self.used.id, in: r.id)
        model.setTicked(true, item: "eeeeeeeeeeee", in: r.id)
        #expect(model.request(r.id)?.ticked == [Self.safe.id])
        await nothingRemoved()
    }

    @Test func approvingRemovesWhatIsTickedAsItWasShown() async throws {
        var cleaned: Set<String> = []
        model.onCleaned = { cleaned = $0 }
        let r = try await checked([Self.safe, Self.risky, Self.branch])
        #expect(model.approve(r.id))
        #expect(model.isRemoving)
        // Twice is once.
        #expect(!model.approve(r.id))
        await model.idle()
        let calls = await scanner.approvals
        #expect(calls.count == 1 && calls[0].agent == "claude-code")
        // Without a tick, the REVIEW item stays.
        #expect(calls[0].arguments == ["aaaaaaaaaaaa=REMOVE:pr_merged", "dddddddddddd@b0edce0aa=REMOVE:pr_merged"])
        #expect(cleaned == [Self.safe.id, Self.branch.id])
        guard case .done(let summary) = model.request(r.id)?.state else { Issue.record("not done"); return }
        #expect(summary.removedCount == 2 && !model.isRemoving)
        let reply = AgentReply.Request(try #require(model.request(r.id)))
        #expect(reply.state == "done" && reply.items.map(\.outcome) == ["removed", "not_approved", "removed"])
        #expect(await scanner.recorded.isEmpty)
    }

    @Test func aReviewItemGoesOnlyWithATick() async throws {
        // "Remove" is not enough, whatever else is approved: there is nothing ticked here.
        let r = try await checked([Self.risky])
        #expect(!model.approve(r.id))
        await nothingRemoved()
        #expect(model.request(r.id)?.state == .waiting)
        model.setTicked(true, item: Self.risky.id, in: r.id)
        #expect(model.approve(r.id))
        await model.idle()
        #expect(await scanner.approvals.map(\.arguments) == [["bbbbbbbbbbbb=REVIEW:unpushed_commits"]])
    }

    @Test func untickingKeepsASafeItem() async throws {
        let r = try await checked([Self.safe])
        model.setTicked(false, item: Self.safe.id, in: r.id)
        #expect(!model.approve(r.id))
        await nothingRemoved()
    }

    @Test func deniedRemovesNothingAndIsRecorded() async throws {
        let r = try await checked([Self.safe, Self.risky])
        model.deny(r.id)
        #expect(!model.approve(r.id))
        model.deny(r.id)
        await model.idle()
        #expect(model.request(r.id)?.state == .denied)
        await nothingRemoved()
        let recorded = await scanner.recorded
        #expect(recorded.count == 1 && recorded[0].event == .denied && recorded[0].agent == "claude-code" && recorded[0].id == r.id)
        #expect(recorded[0].items.map(\.verdict) == [.remove, .review])
    }

    @Test func deniedWhileItIsChecked() async throws {
        await scanner.set(scan: .success(ScanReport(items: [Self.safe])))
        await scanner.holdNextScan()
        let r = try model.submit(ids: [Self.safe.id], from: claude)
        #expect(!model.approve(r.id))
        while await !scanner.isHolding { await Task.yield() }
        model.deny(r.id)
        await scanner.release()
        await model.idle()
        // The scan that ended later changes nothing.
        #expect(model.request(r.id)?.state == .denied)
        #expect(await scanner.recorded.first?.items == [RequestedItem(id: Self.safe.id)])
        await nothingRemoved()
    }

    @Test func expiredRemovesNothingAndIsRecorded() async throws {
        let r = try await checked([Self.safe])
        #expect(r.expiresAt == Date(timeIntervalSince1970: 1_800_000_600))
        clock.now += AgentRequests.lifetime - 1
        model.expireOverdue()
        #expect(model.request(r.id)?.state == .waiting)
        clock.now += 1
        // The user clicks as it expires: too late.
        #expect(!model.approve(r.id))
        await model.idle()
        #expect(model.request(r.id)?.state == .expired)
        #expect(await scanner.recorded.map(\.event) == [.expired])
        await nothingRemoved()
    }

    @Test func expiresByItself() async throws {
        let r = try await checked([Self.safe])
        let late = try model.submit(ids: [Self.risky.id], from: codex)
        clock.now += AgentRequests.lifetime + 1
        // A server waiting for it hears about it.
        #expect(await model.settled(r.id, agent: "claude-code", wait: .seconds(5))?.state == .expired)
        #expect(model.request(late.id)?.state == .expired)
        await model.idle()
    }

    @Test func disconnectingCancelsWhatIsNotApproved() async throws {
        let mine = try await checked([Self.safe])
        let other = try model.submit(ids: [Self.safe.id], from: codex)
        await model.idle()
        model.cancel(agent: "claude-code")
        #expect(model.request(mine.id)?.state == .canceled && model.request(other.id)?.state == .waiting)
        #expect(!model.approve(mine.id))
        await model.idle()
        #expect(await scanner.recorded.isEmpty)
        await nothingRemoved()
    }

    @Test func anUnknownIDRefusesEverything() async throws {
        let r = try await checked([Self.safe, Self.risky], found: [Self.safe])
        #expect(r.state == .refused(.unknownIDs) && r.unknownIDs == [Self.risky.id])
        #expect(!model.approve(r.id))
        await nothingRemoved()
        let reply = AgentReply.Request(r)
        #expect(reply.reason == "unknown_ids" && reply.unknown_ids == [Self.risky.id])
    }

    @Test func nothingToRemove() async throws {
        // Kept, and one whose reason can't be approved.
        let r = try await checked([Self.used, Self.item("eeeeeeeeeeee", .remove, nil), Self.item("ffffffffffff", .remove, "a,bbbbbbbbbbbb")])
        #expect(r.state == .refused(.nothingToRemove))
        await nothingRemoved()
    }

    @Test func aScanThatFailsRemovesNothing() async throws {
        await scanner.set(scan: .failure(.failed(status: 1, message: "no git")))
        let r = try model.submit(ids: [Self.safe.id], from: claude)
        await model.idle()
        #expect(model.request(r.id)?.state == .checkFailed("no git"))
        #expect(!model.approve(r.id))
        #expect(AgentReply.Request(try #require(model.request(r.id))).reason == "scan_failed")
        await nothingRemoved()
    }

    @Test func scansAndCleansFetch() async throws {
        preferences.findBranches = true
        let r = try await checked([Self.safe])
        model.approve(r.id)
        await model.idle()
        #expect(await scanner.scanOptions.map(\.noFetch) == [false])
        #expect(await scanner.cleanOptions.map(\.noFetch) == [false])
        #expect(await scanner.cleanOptions.map(\.noBranches) == [true])
    }

    @Test func aFailedFetchIsShown() async throws {
        let fetch = ScanProblem(code: "fetch_failed", message: "offline", categories: ["Git worktrees", SidebarSection.branchCategory], path: "/repo")
        // Ignored in the app's own lists, and still said here.
        preferences.ignoredProblems = [fetch]
        let simulator = Self.item("eeeeeeeeeeee", .review, "sim_idle", category: "iOS simulators")
        let elsewhere = Self.item("ffffffffffff", .remove, "pr_merged", category: SidebarSection.branchCategory,
                                  details: ["head": .string("b0edce0aa"), "repo": .string("/other")])
        let r = try await checked([Self.safe, Self.branch, simulator, elsewhere], problems: [fetch])
        #expect(r.fetchProblems == [fetch])
        #expect(r.items.map(r.mayBeOutdated) == [true, true, false, false])
        #expect(AgentReply.Request(r).problems?.first?.code == "fetch_failed")
    }

    @Test func theVerdictIsTheOneOfTheAppsScanAndChoices() async throws {
        preferences.tieDevicesToTasks = false
        let device = Self.item("eeeeeeeeeeee", .remove, "task_merged", category: "Android emulators")
        let r = try await checked([device])
        #expect(r.state == .refused(.nothingToRemove) && r.kept.map(\.reasonCode) == ["tasks_off"])
    }

    @Test func aChangedItemIsReportedAndNotTriedAgain() async throws {
        let skip = CleanResult.Skipped(id: Self.safe.id, reason: "it changed", reasonCode: "changed", itemReasonCode: "unpushed_commits",
                                       itemVerdict: .review, itemReason: "1 commit not pushed")
        await scanner.set(clean: Self.safe.id, .success(CleanResult(skipped: [skip])))
        let r = try await checked([Self.safe])
        model.approve(r.id)
        await model.idle()
        #expect(await scanner.approvals.count == 1)
        let item = AgentReply.Request(try #require(model.request(r.id))).items[0]
        #expect(item.outcome == "skipped" && item.outcome_code == "changed")
        #expect(item.now == .init(verdict: "REVIEW", reason_code: "unpushed_commits", reason: "1 commit not pushed"))
    }

    @Test func stoppingLeavesTheRest() async throws {
        let second = Self.item("eeeeeeeeeeee", .remove, "pr_merged")
        await scanner.holdNextClean()
        let r = try await checked([Self.safe, second])
        model.approve(r.id)
        while await !scanner.isHolding { await Task.yield() }
        model.deny(r.id)
        #expect(model.isRemoving)
        model.stopAfterCurrentItem(r.id)
        await scanner.release()
        await model.idle()
        #expect(AgentReply.Request(try #require(model.request(r.id))).items.map(\.outcome) == ["removed", "not_reached"])
    }

    @Test func aCleanThatDiesSaysSomethingMayBeGone() async throws {
        await scanner.set(cleanThrows: .failed(status: 9, message: "killed"), afterStarting: false)
        let r = try await checked([Self.safe])
        model.approve(r.id)
        await model.idle()
        let reply = AgentReply.Request(try #require(model.request(r.id)))
        #expect(reply.state == "failed" && reply.reason == "clean_failed" && reply.message == "killed")
    }

    @Test func whatTheEventsSaidSurvivesACleanThatDies() async throws {
        let second = Self.item("eeeeeeeeeeee", .remove, "pr_merged")
        await scanner.set(cleanThrows: .failed(status: 9, message: "killed"), afterStarting: true)
        var gone: Set<String> = []
        model.onCleaned = { gone = $0 }
        let r = try await checked([Self.safe, second])
        model.approve(r.id)
        await model.idle()
        guard case .done(let summary) = model.request(r.id)?.state else { Issue.record("not done"); return }
        #expect(gone == [Self.safe.id] && summary.halfway == second.id)
    }

    @Test func aCleanThatCouldNotRunFailed() async throws {
        await scanner.set(clean: Self.safe.id, .success(CleanResult(error: "bad flag")))
        let r = try await checked([Self.safe])
        model.approve(r.id)
        await model.idle()
        let reply = AgentReply.Request(try #require(model.request(r.id)))
        #expect(reply.state == "failed" && reply.reason == "clean_failed" && reply.message == "bad flag")
    }

    @Test func severalAtOnce() async throws {
        await scanner.set(scan: .success(ScanReport(items: [Self.safe, Self.risky, Self.branch])))
        let a = try model.submit(ids: [Self.safe.id], from: claude)
        let b = try model.submit(ids: [Self.risky.id, Self.branch.id], from: codex)
        // The same items again, in any order: the request that is open.
        #expect(try model.submit(ids: [Self.branch.id, Self.risky.id], from: codex).id == b.id)
        await model.idle()
        #expect(model.waiting.map(\.id) == [a.id, b.id])
        model.approve(a.id)
        model.deny(b.id)
        await model.idle()
        #expect(await scanner.approvals.map(\.arguments) == [["aaaaaaaaaaaa=REMOVE:pr_merged"]])
        #expect(model.request(b.id)?.state == .denied)
        // Over: asking again is a new one.
        #expect(try model.submit(ids: [Self.risky.id, Self.branch.id], from: codex).id != b.id)
        await model.idle()
    }

    @Test func noAgentFillsTheScreen() async throws {
        await scanner.set(scan: .success(ScanReport(items: [])))
        await scanner.holdNextScan()
        for i in 0..<AgentRequests.maxOpenPerAgent { _ = try model.submit(ids: ["00000000000\(i)"], from: claude) }
        #expect(throws: AgentError.tooManyRequests) { try model.submit(ids: ["000000000009"], from: claude) }
        _ = try model.submit(ids: ["000000000009"], from: codex)
        while await !scanner.isHolding { await Task.yield() }
        await scanner.release()
        await model.idle()
        #expect(model.open.isEmpty)
        // Only the newest that are over stay.
        for i in 0..<(AgentRequests.keptFinished + 5) {
            _ = try model.submit(ids: [String(format: "%012x", i)], from: claude)
            await model.idle()
        }
        #expect(model.requests.count == AgentRequests.keptFinished)
        let last = try #require(model.requests.last)
        model.dismiss(last.id)
        // Off the screens, and still there for its agent.
        #expect(model.request(last.id)?.isDismissed == true)
        #expect(await model.settled(last.id, agent: "claude-code", wait: .zero)?.state == last.state)
        // What the user has seen goes before what they haven't.
        let oldest = try #require(model.requests.first)
        _ = try model.submit(ids: ["0000000000ff"], from: claude)
        await model.idle()
        #expect(model.request(last.id) == nil && model.request(oldest.id) != nil)
        #expect(model.requests.count == AgentRequests.keptFinished)
    }

    @Test func anAgentSeesOnlyItsRequests() async throws {
        let r = try await checked([Self.safe])
        #expect(await model.settled(r.id, agent: "codex", wait: .zero) == nil)
        #expect(await model.settled("req-none", agent: "claude-code", wait: .zero) == nil)
        #expect(await model.settled(r.id, agent: "claude-code", wait: .milliseconds(10))?.state == .waiting)
    }

    @Test func theListsFollowAnAgentsClean() async {
        await scanner.set(scan: .success(ScanReport(items: [Self.safe, Self.risky])))
        let app = AppModel(scanner: scanner)
        await app.scan()
        await app.removedForAgent([Self.safe.id])
        #expect(app.report?.items.map(\.id) == [Self.risky.id] && app.checked.isEmpty)
    }
}

@Suite struct AgentHistoryTests {
    @Test func oldAndNewRecordsDecode() throws {
        let recs = try HistoryRecord.decodeList(Data("""
        [{"time":"2026-12-19T09:02:11Z","event":"denied","id":"req-01234567","agent":"codex","category":"","name":"","path":"","bytes":0,
          "items":[{"id":"aaaaaaaaaaaa","category":"iOS simulators","name":"iPhone 17","verdict":"REVIEW","reason_code":"sim_idle"},{"id":"bbbbbbbbbbbb"}]},
         {"time":"2026-12-19T08:02:11Z","event":"expired","id":"req-01234568","agent":"codex","items":[{"id":"aaaaaaaaaaaa"}]},
         {"time":"2026-12-18T09:02:11Z","id":"cccccccccccc","category":"Git worktrees","name":"old","path":"/p","bytes":5}]
        """.utf8))
        #expect(recs.map(\.event) == [.denied, .expired, .removed])
        #expect(recs[0].items.map(\.verdict) == [.review, nil] && recs[2].items.isEmpty && recs[2].name == "old")
        // Nothing was removed, so History's groups and totals don't count them.
        #expect(HistoryGroup.groups(recs).flatMap(\.removed).map(\.itemID) == ["cccccccccccc"])
    }

    @Test func theCLIIsToldWhatWasApproved() async throws {
        let runner = FakeRunner(stdout: #"{"removed":[]}"#)
        let scanner = CLIScanner(locator: .fake, runner: runner)
        let approved = try #require(ApprovedItem(AgentRequestTests.branch))
        _ = try await scanner.clean(approved: [approved], answering: .init(agent: "claude-code", requestID: "req-01234567", asked: 5),
                                    options: ScanOptions(), stop: nil, mayStart: { true }) { _ in }
        try await scanner.record(RequestRecord(event: .expired, id: "req-01234567", agent: "codex", items: [RequestedItem(id: "aaaaaaaaaaaa")]))
        let calls = runner.calls.map(\.arguments)
        #expect(calls[0].starts(with: ["clean", "--agent", "claude-code", "--request", "req-01234567", "--asked", "5", "--id", "dddddddddddd@b0edce0aa=REMOVE:pr_merged", "--yes", "--json"]))
        #expect(!calls[0].contains("--no-fetch"))
        #expect(calls[1].first == "record-request" && calls[1].count == 2)
        let sent = try JSONDecoder().decode(RequestRecord.self, from: Data(calls[1][1].utf8))
        #expect(sent.event == .expired && sent.items.first?.id == "aaaaaaaaaaaa")
        // The fixtures play it out too.
        let fixture = FixtureScanner(directory: Fixtures.url("empty"))
        try await fixture.record(sent)
        #expect(try await fixture.history().first?.items.count == 1)
        let refusing = CLIScanner(locator: .fake, runner: FakeRunner(status: 2, stdout: "", stderr: "mobclean: no"))
        await #expect(throws: ScannerError.self) { try await refusing.record(sent) }
    }

    @Test func oneScanAtATime() async throws {
        let gate = WorkGate()
        let running = Collector<Int>()
        let most = Collector<Int>()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<10 {
                group.addTask {
                    try? await gate.run {
                        running.add(1)
                        most.add(running.values.reduce(0, +))
                        try await Task.sleep(for: .milliseconds(2))
                        running.add(-1)
                        if i == 3 { throw ScannerError.cliNotFound }
                    }
                }
            }
        }
        #expect(most.values.max() == 1 && most.values.count == 10)
        // One cancelled while it waits leaves the line, and the next one still runs.
        let (held, release) = AsyncStream<Void>.makeStream()
        let first = Task { try await gate.run { for await _ in held {} } }
        while true {
            let probe = Task { try await gate.run {} }
            try await Task.sleep(for: .milliseconds(5))
            probe.cancel()
            if case .failure = await probe.result { break }
        }
        release.finish()
        try await first.value
        try await gate.run {}
    }
}
