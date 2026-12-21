import Foundation
import Testing
@testable import MobcleanKit

/// What an agent asks to restore or recreate: it always takes the user's approval.
@MainActor
@Suite struct BringBackTests {
    private let scanner = StubScanner()
    private let preferences = Preferences(defaults: UserDefaults(suiteName: "bring-back-\(UUID())")!)
    private let model: AgentRequests
    private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private let clock = Clock()

    init() {
        let clock = clock
        model = AgentRequests(scanner: scanner, preferences: preferences, now: { clock.now })
        // The setting for safe items says nothing about these.
        preferences.agentsRemoveWithoutAsking = true
    }

    private static func rec(_ id: String, _ daysAgo: Double = 1, event: HistoryRecord.Event = .removed, category: String = "Git worktrees",
                            ref: String? = nil, device: DeviceConfig? = nil, restorable: Bool? = nil) -> HistoryRecord {
        HistoryRecord(time: Date(timeIntervalSince1970: 1_799_000_000 - daysAgo * 86400), event: event, itemID: id, category: category, name: "name-" + id.prefix(1),
                      path: "/repo/x", bytes: 7, backupRef: ref, device: device, branch: "b", restorable: restorable)
    }

    private static let worktree = rec("aaaaaaaaaaaa", ref: "refs/mobclean/x")
    private static let device = rec("bbbbbbbbbbbb", category: "Android emulators", device: DeviceConfig(kind: "android-emulator"))
    private static let branch = rec("cccccccccccc", category: SidebarSection.branchCategory, ref: "refs/mobclean/branches/new", restorable: true)
    private static let restored = RestoreResult(name: "name-a", id: "dddddddddddd", path: "/repo/x", branch: "b", uncommitted: 2)

    private func asked(_ purpose: AgentRequest.Purpose, _ id: String, _ history: [HistoryRecord]) async throws -> AgentRequest {
        await scanner.set(history: history)
        let r = try model.submit(purpose, ids: [id], from: codex)
        await model.idle()
        return try #require(model.request(r.id))
    }

    private func nothingDone() async {
        #expect(await scanner.broughtBack.isEmpty)
        #expect(await scanner.approvals.isEmpty)
    }

    @Test func itWaitsWhateverTheSettingSays() async throws {
        var told: [String] = []
        model.onWaiting = { told.append($0.id) }
        for (purpose, record) in [(AgentRequest.Purpose.restore, Self.worktree), (.recreate, Self.device), (.restore, Self.branch)] {
            let r = try await asked(purpose, record.itemID, [record])
            #expect(r.state == .waiting && r.record == record && told.last == r.id)
            // The removal's approval isn't one of this.
            #expect(!model.approve(r.id))
            model.deny(r.id)
            #expect(!model.approveBringingBack(r.id))
        }
        await model.idle()
        #expect(await scanner.scans == 0)
        await nothingDone()
        let recorded = await scanner.recorded
        #expect(recorded.map(\.action) == ["restore", "recreate", "restore"] && recorded.allSatisfy { $0.event == .denied })
        #expect(recorded[0].items == [RequestedItem(id: "aaaaaaaaaaaa", record: Self.worktree)])
    }

    @Test func approvedItIsRestoredWhereItWas() async throws {
        await scanner.set(restore: .success(Self.restored))
        var refreshed = 0
        model.onBroughtBack = { record, back in if record == Self.worktree, back.uncommitted == 2 { refreshed += 1 } }
        let r = try await asked(.restore, "aaaaaaaaaaaa", [Self.worktree])
        #expect(model.approveBringingBack(r.id))
        #expect(!model.approveBringingBack(r.id))
        #expect(AgentReply.Request(try #require(model.request(r.id))).state == "restoring")
        await model.idle()
        let calls = await scanner.restoreCalls
        #expect(calls.count == 1 && calls[0].id == "refs/mobclean/x" && calls[0].path == nil && calls[0].branch == nil && refreshed == 1)
        #expect(await scanner.broughtBack[0].answers == RequestAnswer(agent: "codex", requestID: r.id, asked: 1))
        let reply = AgentReply.Request(try #require(model.request(r.id)))
        #expect(reply.op == "restore" && reply.state == "done" && reply.items[0].outcome == "restored" && reply.items[0].verdict == nil)
        #expect(reply.items[0].back == .init(id: "dddddddddddd", path: "/repo/x", branch: "b", uncommitted: 2))
    }

    @Test func aDeviceIsRecreatedAndABranchGoesByItsSavedCommit() async throws {
        await scanner.set(recreate: .success(RecreateResult(name: "n", kind: "android-emulator", id: "e", path: "/avd", warning: "not recorded")))
        await scanner.set(restore: .success(Self.restored))
        let d = try await asked(.recreate, "bbbbbbbbbbbb", [Self.device])
        model.approveBringingBack(d.id)
        await model.idle()
        let item = AgentReply.Request(try #require(model.request(d.id))).items[0]
        #expect(item.outcome == "recreated" && item.outcome_text == "not recorded" && item.back?.branch == nil)
        let old = Self.rec("cccccccccccc", 5, category: SidebarSection.branchCategory, ref: "refs/mobclean/branches/old", restorable: true)
        let gone = Self.rec("cccccccccccc", 0, category: SidebarSection.branchCategory, ref: "refs/mobclean/branches/gone", restorable: false)
        let b = try await asked(.restore, "cccccccccccc", [gone, Self.branch, old])
        #expect(b.record == Self.branch)
        model.approveBringingBack(b.id)
        await model.idle()
        #expect(await scanner.broughtBack.map(\.id) == ["bbbbbbbbbbbb", "refs/mobclean/branches/new"])
    }

    @Test func workInTheWayIsNeverReplaced() async throws {
        await scanner.set(restore: .failure(.failed(status: 1, message: "/repo/x already exists; pick another folder with --path")))
        let r = try await asked(.restore, "aaaaaaaaaaaa", [Self.worktree])
        model.approveBringingBack(r.id)
        await model.idle()
        let reply = AgentReply.Request(try #require(model.request(r.id)))
        #expect(reply.state == "failed" && reply.reason == "restore_failed" && reply.message?.contains("already exists") == true && reply.op == "restore" && reply.items[0].outcome == "failed")
        // Once, with no other folder or name tried.
        #expect(await scanner.restoreCalls.count == 1)
    }

    @Test func onlyWhatTheUserSawComesBack() async throws {
        await scanner.set(restore: .success(Self.restored))
        let r = try await asked(.restore, "aaaaaaaaaaaa", [Self.worktree])
        // Removed again meanwhile, with other work: the saved commit still names the one approved.
        await scanner.set(history: [Self.rec("aaaaaaaaaaaa", 0, ref: "refs/mobclean/y"), Self.worktree])
        model.approveBringingBack(r.id)
        #expect(model.isWorking)
        await model.idle()
        #expect(await scanner.restoreCalls.map(\.id) == ["refs/mobclean/x"] && !model.isWorking)
    }

    @Test func whatChangedMeanwhileStays() async throws {
        // Gone from the history, and one with no saved commit that isn't the newest any more.
        let plain = Self.rec("eeeeeeeeeeee")
        for (record, after) in [(Self.worktree, []), (plain, [Self.rec("eeeeeeeeeeee", 0), plain])] {
            let r = try await asked(.restore, record.itemID, [record])
            await scanner.set(history: after)
            model.approveBringingBack(r.id)
            await model.idle()
            let reply = AgentReply.Request(try #require(model.request(r.id)))
            #expect(reply.state == "failed" && reply.reason == "history_changed")
        }
        await nothingDone()
    }

    @Test func whatIsBackAlreadyIsRefused() async throws {
        let restored = Self.rec("dddddddddddd", 0, event: .restored, ref: "refs/mobclean/x")
        #expect(try await asked(.restore, "aaaaaaaaaaaa", [restored, Self.worktree]).state == .refused(.alreadyBack))
        var again = Self.rec("dddddddddddd", 0, event: .recreated, category: "Android emulators")
        again.name = Self.device.name
        #expect(try await asked(.recreate, "bbbbbbbbbbbb", [again, Self.device]).state == .refused(.alreadyBack))
        // A branch can be gone again by hand, which the history doesn't say.
        let branch = Self.rec("cccccccccccc", 0, event: .restored, category: SidebarSection.branchCategory, ref: "refs/mobclean/branches/new")
        #expect(try await asked(.restore, "cccccccccccc", [branch, Self.branch]).state == .waiting)
        await nothingDone()
    }

    @Test func theListsAndHistoryFollow() async throws {
        await scanner.set(scan: .success(ScanReport(items: [])))
        await scanner.set(history: [Self.branch, Self.worktree])
        let app = AppModel(scanner: scanner)
        await app.scan()
        var branch = Self.restored
        (branch.id, branch.branch, branch.path) = ("cccccccccccc", "b", "/repo")
        await app.broughtBackForAgent(Self.branch, BroughtBack(branch))
        #expect(app.report?.items.map(\.id) == ["cccccccccccc"] && app.branchesRestoredNow == [Self.branch.id])
        // Back, but not recorded: only the app knows.
        var worktree = Self.restored
        worktree.warning = "not recorded"
        await app.broughtBackForAgent(Self.worktree, BroughtBack(worktree))
        #expect(app.historyGroups.contains { $0.wasBroughtBack(Self.worktree) })
    }

    @Test func whatTheHistoryCantBringBack() async throws {
        #expect(try await asked(.restore, "ffffffffffff", [Self.worktree]).state == .refused(.unknownIDs))
        #expect(try await asked(.restore, "bbbbbbbbbbbb", [Self.device]).state == .refused(.notRestorable))
        #expect(try await asked(.recreate, "aaaaaaaaaaaa", [Self.worktree]).state == .refused(.notRestorable))
        let leftover = Self.rec("eeeeeeeeeeee", category: "Leftover worktree folders")
        #expect(try await asked(.restore, "eeeeeeeeeeee", [leftover]).state == .refused(.notRestorable))
        let gone = Self.rec("cccccccccccc", category: SidebarSection.branchCategory, ref: "r", restorable: false)
        #expect(try await asked(.restore, "cccccccccccc", [gone]).state == .refused(.notRestorable))
        // Restored before, never removed under this id.
        #expect(try await asked(.restore, "aaaaaaaaaaaa", [Self.rec("aaaaaaaaaaaa", event: .restored)]).state == .refused(.unknownIDs))
        await nothingDone()
    }

    @Test func expiredAndCanceled() async throws {
        let late = try await asked(.restore, "aaaaaaaaaaaa", [Self.worktree])
        clock.now += AgentRequests.lifetime
        #expect(!model.approveBringingBack(late.id))
        #expect(model.request(late.id)?.state == .expired)
        let r = try await asked(.recreate, "bbbbbbbbbbbb", [Self.device])
        model.cancel(agent: "codex")
        #expect(model.request(r.id)?.state == .canceled && !model.approveBringingBack(r.id))
        await model.idle()
        #expect(await scanner.recorded.map(\.event) == [.expired])
        await nothingDone()
    }

    /// Disconnected in the file by another copy of the app, right as the user approves.
    @Test func theConnectionIsCheckedWhenItIsApproved() async throws {
        let r = try await asked(.restore, "aaaaaaaaaaaa", [Self.worktree])
        model.beforeApproving = { [weak model] in model?.cancel(agent: "codex") }
        #expect(!model.approveBringingBack(r.id))
        await model.idle()
        await nothingDone()
    }

    @Test func aRemovalAndARestoreOfTheSameIDAreTwoRequests() async throws {
        await scanner.set(history: [Self.worktree])
        let a = try model.submit(.restore, ids: ["aaaaaaaaaaaa"], from: codex)
        #expect(try model.submit(.restore, ids: ["aaaaaaaaaaaa"], from: codex).id == a.id)
        #expect(try model.submit(ids: ["aaaaaaaaaaaa"], from: codex).id != a.id)
        await model.idle()
    }

    @Test func theScreenApprovesOnlyWhatItShowed() async throws {
        await scanner.set(restore: .success(Self.restored))
        let review = AgentReview(requests: model, sleep: { _ in })
        let r = try await asked(.restore, "aaaaaaaaaaaa", [Self.worktree])
        #expect(!review.approveBringingBack(r))
        await review.settle(r.id, on: .panel)
        #expect(!review.approveBringingBack(r))
        await review.settle(r.id, on: .sheet)
        var other = r
        other.record?.name = "something else"
        #expect(!review.approveBringingBack(other))
        #expect(review.approveBringingBack(r))
        await model.idle()
        #expect(await scanner.broughtBack.count == 1)
    }

    @Test func messagesTakeAnIDAlone() throws {
        func parse(_ rest: String) throws -> AgentCall.Operation {
            try AgentCall.parse(Data(#"{"v":1,"nonce":"n","connection":"codex",\#(rest)}"#.utf8), nonce: "n").operation
        }
        #expect(try parse(#""op":"restore","id":"aaaaaaaaaaaa","approved":true"#) == .bringBack(.restore, id: "aaaaaaaaaaaa"))
        for bad in [#""op":"restore""#, #""op":"recreate","id":"refs/x""#, #""op":"restore","ids":["aaaaaaaaaaaa"]"#, #""op":"approve","id":"aaaaaaaaaaaa""#] {
            #expect(throws: AgentError.self) { try parse(bad) }
        }
    }

    @Test func theCLIIsToldWhoAsked() async throws {
        let runner = FakeRunner(stdout: #"{"name":"x","id":"y","path":"/p","branch":"b","kind":"ios-simulator"}"#)
        let cli = CLIScanner(locator: .fake, runner: runner)
        let answer = RequestAnswer(agent: "codex", requestID: "req-1", asked: 1)
        _ = try await cli.restore(id: "a", path: nil, branch: nil, answering: answer)
        _ = try await cli.recreate(id: "b", answering: answer)
        _ = try await cli.recreate(id: "c")
        #expect(runner.calls.map(\.arguments) == [["restore", "--json", "--agent", "codex", "--request", "req-1", "a"],
                                                  ["recreate", "--json", "--agent", "codex", "--request", "req-1", "b"], ["recreate", "--json", "c"]])
    }
}
