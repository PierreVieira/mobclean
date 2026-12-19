import Foundation
import Testing
@testable import MobcleanKit

@Suite("Decoding the CLI's JSON")
struct DecodingTests {
    @Test func scanEnvelopeWithReasonCodesAndDetails() throws {
        let report = try ScanReport.decode(Fixtures.data("standard", "scan.json"))
        #expect(report.items.count == 21)
        #expect(report.problems.isEmpty)
        let first = try #require(report.items.first)
        #expect(first.id == "wt-watch-page-drag-minimize")
        #expect(first.verdict == .remove)
        #expect(first.reasonCode == "pr_merged")
        #expect(first.facts.pr?.number == 1006)
        #expect(first.facts.commitsAhead == 6)
        #expect(first.section == .worktrees)
    }

    @Test func branchesHaveTheirOwnSection() throws {
        let scan = #"{"items":[{"id":"b","category":"Git branches","verdict":"REMOVE"},{"id":"w","category":"Git worktrees","verdict":"REMOVE"}],"problems":[{"code":"gh_missing","categories":["Git worktrees","Git branches"]}]}"#
        let report = try ScanReport.decode(Data(scan.utf8))
        #expect(report.items(in: .branches).map(\.id) == ["b"])
        #expect(report.items(in: .worktrees).map(\.id) == ["w"])
        #expect(report.problems.first?.sections == [.worktrees, .branches])
        let history = #"[{"time":"2026-12-19T10:00:00Z","event":"removed","id":"b","category":"Git branches","name":"x"}]"#
        #expect(try HistoryRecord.decodeList(Data(history.utf8)).first?.isBranch == true)
    }

    @Test func legacyBareArray() throws {
        let report = try ScanReport.decode(Fixtures.data("legacy-array", "scan.json"))
        #expect(report.items.count == 4)
        #expect(report.items.allSatisfy { $0.reasonCode == nil && $0.details == nil })
    }

    @Test func problems() throws {
        let report = try ScanReport.decode(Fixtures.data("problems", "scan.json"))
        #expect(report.problems.map(\.code) == ["simctl_failed", "gh_unavailable", "spotlight_off"])
        #expect(report.problems[1].path == "/Users/me/StudioProjects/blitz-split")
    }

    @Test func problemWithErrorFieldAndRoundTrip() throws {
        let p = try JSONDecoder().decode(ScanProblem.self, from: Data(#"{"message":"boom"}"#.utf8))
        #expect(p.message == "boom")
        let again = try JSONDecoder().decode(ScanProblem.self, from: JSONEncoder().encode(p))
        #expect(again == p)
    }

    @Test func unknownVerdictIsKeptAndMissingFieldsDefault() throws {
        let json = #"[{"id":"x","verdict":"MAYBE"},{"id":"y","verdict":"review"}]"#
        let report = try ScanReport.decode(Data(json.utf8))
        #expect(report.items[0].verdict == .keep)
        #expect(report.items[0].name == "x")
        #expect(report.items[0].bytes == 0)
        #expect(report.items[1].verdict == .review)
    }

    @Test func anUnreadableItemIsLeftOut() throws {
        let json = #"[{"name":"no id"},{"id":"ok","verdict":"REMOVE"}]"#
        #expect(try ScanReport.decode(Data(json.utf8)).items.map(\.id) == ["ok"])
        let env = #"  {"items":[{"name":"no id"},{"id":"ok"}],"problems":[{"message":"m"},42]}"#
        let report = try ScanReport.decode(Data(env.utf8))
        #expect(report.items.map(\.id) == ["ok"])
        #expect(report.problems.map(\.message) == ["m"])
    }

    @Test func oddDetailsDoNotFailTheScan() throws {
        let json = #"[{"id":"x","verdict":"REMOVE","details":["not","an","object"]}]"#
        let report = try ScanReport.decode(Data(json.utf8))
        #expect(report.items[0].details == nil)
    }

    @Test func itemRoundTrips() throws {
        let item = Item(id: "a", category: "Git worktrees", name: "a", path: "/a", bytes: 5, verdict: .review,
                        reason: "r", reasonCode: "c", details: ["k": .bool(true)], backupRef: "refs/mobclean/a")
        let again = try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(item))
        #expect(again == item)
    }

    @Test func brokenScanThrows() {
        #expect(throws: (any Error).self) { try ScanReport.decode(Data("nope".utf8)) }
    }

    @Test func cleanResult() throws {
        let json = #"{"removed":[{"id":"wt-watch-page-drag-minimize","name":"w","path":"/w","bytes":2100000000}],"failed":[{"id":"a","name":"a","error":"it is running"}],"skipped":[],"freed_bytes":2100000000,"free_before":257000000000,"free_after":259100000000}"#
        let r = try JSONDecoder().decode(CleanResult.self, from: Data(json.utf8))
        #expect(r.removed.map(\.id) == ["wt-watch-page-drag-minimize"])
        #expect(r.failed.first?.error.contains("running") == true)
        #expect(r.freedBytes == 2_100_000_000)
        #expect(r.freeBefore == 257_000_000_000)
        #expect(!r.isComplete)
        #expect(CleanResult(removed: [.init(id: "a", name: "a", bytes: 1)]).isComplete)
    }

    @Test func cleanResultWithOnlyAnError() throws {
        let r = try JSONDecoder().decode(CleanResult.self, from: Data(#"{"error":"no such id"}"#.utf8))
        #expect(r.removed.isEmpty && r.failed.isEmpty && r.skipped.isEmpty)
        #expect(r.error == "no such id")
        #expect(!r.isComplete)
    }

    @Test func history() throws {
        let recs = try HistoryRecord.decodeList(Fixtures.data("standard", "history.json"))
        #expect(recs.count == 2)
        #expect(recs[0].backupRef == "refs/mobclean/bp-hero-20261215-180211")
        #expect(recs[0].branch == "feature/bp-hero")
        #expect(recs[1].device?.isAndroid == true)
        #expect(recs[1].device?.recreate == "mobclean recreate avd-BiblePlanner_bp_hero")
        #expect(recs[0].id != recs[1].id)
    }

    @Test func skippedAsChangedSinceTheApproval() throws {
        let json = #"{"skipped":[{"id":"a","name":"a","reason":"changed since it was approved","reason_code":"changed","item_verdict":"REVIEW","item_reason":"PR #8 merged (history unreadable)","item_reason_code":"task_pr_merged","item_downgrade":"history_unreadable"},{"id":"b","reason":"not found","reason_code":"not_found"}]}"#
        let r = try JSONDecoder().decode(CleanResult.self, from: Data(json.utf8))
        #expect(r.skipped[0] == .init(id: "a", name: "a", reason: "changed since it was approved", reasonCode: "changed",
                                      itemReasonCode: "task_pr_merged", itemVerdict: .review,
                                      itemReason: "PR #8 merged (history unreadable)", itemDowngrade: "history_unreadable"))
        #expect(r.skipped[1].itemVerdict == nil && r.skipped[1].itemReason == nil && r.skipped[1].itemDowngrade == nil)
        #expect(!r.isComplete)
    }

    @Test func historySaysWhichAgentAskedAndWhatWasApproved() throws {
        let json = #"[{"time":"2026-12-19T10:00:00Z","id":"a","agent":"claude-code","approved":{"verdict":"REVIEW","reason_code":"pr_closed"}},{"time":"2026-12-19T09:00:00Z","id":"b"},{"time":"2026-12-19T08:00:00Z","id":"c","agent":1,"approved":"yes"}]"#
        let recs = try HistoryRecord.decodeList(Data(json.utf8))
        #expect(recs[0].agent == "claude-code")
        #expect(recs[0].approved == .init(verdict: .review, reasonCode: "pr_closed"))
        #expect(recs[1].agent == nil && recs[1].approved == nil)
        #expect(recs[2].itemID == "c" && recs[2].agent == nil && recs[2].approved == nil)
    }

    @Test func historyBeforeEventsAndFractionalTimes() throws {
        let json = #"[{"time":"2026-12-01T10:00:00.123456789Z","id":"a"},{"time":"2026-12-01T10:00:00Z","id":"b","event":"recreated"},{"time":"2026-12-01T10:00:00Z","id":"c","event":"teleported"}]"#
        let recs = try HistoryRecord.decodeList(Data(json.utf8))
        #expect(recs.map(\.event) == [.removed, .recreated, .unknown])
        #expect(recs[0].name == "a")
        #expect(abs(recs[0].time.timeIntervalSince(recs[1].time)) < 1)
    }

    @Test func historyWithBadTimeThrows() {
        #expect(throws: (any Error).self) {
            try HistoryRecord.decodeList(Data(#"[{"time":"yesterday","id":"a"}]"#.utf8))
        }
    }

    @Test func historyRoundTrips() throws {
        let rec = HistoryRecord(time: Date(timeIntervalSince1970: 1_800_000_000), itemID: "a", category: "c", name: "n",
                                device: DeviceConfig(kind: "ios-simulator", deviceType: "t", runtime: "r"))
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let again = try HistoryRecord.decodeList(enc.encode([rec]))
        #expect(again == [rec])
        #expect(again[0].device?.isAndroid == false)
    }

    @Test func recreateResult() throws {
        let r = try JSONDecoder().decode(RecreateResult.self, from: Data(#"{"error":"name taken"}"#.utf8))
        #expect(r.id.isEmpty && r.warning == "name taken")
        let again = try JSONDecoder().decode(RecreateResult.self, from: JSONEncoder().encode(RecreateResult(name: "a", kind: "k", id: "i", path: "/p")))
        #expect(again == RecreateResult(name: "a", kind: "k", id: "i", path: "/p"))
    }

    @Test func reportItemsChangeTheirSections() throws {
        var report = try ScanReport.decode(Fixtures.data("standard", "scan.json"))
        report.items.removeAll { $0.section == .worktrees }
        #expect(report.items(in: .worktrees).isEmpty)
        #expect(report.totals(in: .worktrees) == (0, 0))
    }

    @Test func jsonValueText() throws {
        let v = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"b":[1,2.5,true,null],"a":"x"}"#.utf8))
        #expect(v.displayText == "a: x, b: 1, 2.5, Yes, —")
        #expect(JSONValue.bool(false).displayText == "No")
        let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v))
        #expect(again == v)
    }
}
