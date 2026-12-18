import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite("Ignored problems")
struct IgnoreProblemsTests {
    func scanned(_ defaults: UserDefaults) async throws -> (AppModel, Preferences) {
        let stub = StubScanner()
        await stub.set(scan: .success(try ScanReport.decode(Fixtures.data("problems", "scan.json"))))
        let prefs = Preferences(defaults: defaults)
        let model = AppModel(scanner: stub, preferences: prefs)
        await model.scan()
        return (model, prefs)
    }

    @Test func ignoredIsLeftOutEverywhereAndStaysSo() async throws {
        let defaults = freshDefaults()
        let (model, prefs) = try await scanned(defaults)
        let gh = try #require(model.openProblems.first { $0.code == "gh_unavailable" })
        let verdicts = model.report?.items.map(\.verdict)

        model.ignore(gh)
        model.ignore(gh)
        #expect(prefs.ignoredProblems.map(\.ignoreKey) == ["gh_unavailable|/Users/me/StudioProjects/blitz-split"])
        #expect(model.openProblems.map(\.code) == ["simctl_failed", "spotlight_off"])
        // The sidebar's badges: worktrees had only this problem.
        #expect(model.problems(in: .worktrees).isEmpty)
        #expect(model.problems(in: .ios).map(\.code) == ["simctl_failed"])
        // What the scan decided stays, and the report keeps every problem (the log).
        #expect(model.report?.items.map(\.verdict) == verdicts)
        #expect(model.report?.problems.count == 3)
        #expect(model.isIgnored(gh))

        // The next launch, the next scan: still left out.
        let (again, _) = try await scanned(defaults)
        #expect(again.openProblems.map(\.code) == ["simctl_failed", "spotlight_off"])
    }

    @Test func stopIgnoringBringsItBackAtOnce() async throws {
        let (model, prefs) = try await scanned(freshDefaults())
        let spotlight = try #require(model.openProblems.first { $0.code == "spotlight_off" })
        model.ignore(spotlight)
        #expect(model.problems(in: .gradle).isEmpty)
        model.stopIgnoring(try #require(prefs.ignoredProblems.first))
        #expect(prefs.ignoredProblems.isEmpty)
        #expect(model.openProblems.map(\.code) == ["simctl_failed", "gh_unavailable", "spotlight_off"])
        #expect(model.problems(in: .gradle).map(\.code) == ["spotlight_off"])
    }

    /// Keyed by code and repository: another repository's same problem still shows.
    @Test func sameCodeElsewhereStillShows() {
        let a = ScanProblem(code: "fetch_failed", message: "git fetch of /a failed", categories: ["Git worktrees"], path: "/a")
        let b = ScanProblem(code: "fetch_failed", message: "git fetch of /b failed", categories: ["Git worktrees"], path: "/b")
        let reworded = ScanProblem(code: "fetch_failed", message: "other words", categories: ["Git worktrees"], path: "/a")
        #expect(AppModel.notIgnored([a, b], ignored: [reworded]) == [b])
    }

    /// A category that wasn't checked keeps saying so, and a problem with no code
    /// can't be told from the next: neither can be ignored.
    @Test func notEveryProblemCanBeIgnored() async throws {
        let (model, prefs) = try await scanned(freshDefaults())
        let simctl = try #require(model.openProblems.first { $0.code == "simctl_failed" })
        #expect(!simctl.canBeIgnored)
        model.ignore(simctl)
        #expect(prefs.ignoredProblems.isEmpty)
        #expect(model.problems(in: .ios).map(\.code).contains("simctl_failed"))
        #expect(!ScanProblem(code: "", message: "something").canBeIgnored)
        #expect(ScanProblem(code: "spotlight_off", message: "m").canBeIgnored)
    }

    @Test func unreadableListIsEmpty() {
        let defaults = freshDefaults()
        defaults.set(Data("not json".utf8), forKey: "ignoredProblems")
        #expect(Preferences(defaults: defaults).ignoredProblems.isEmpty)
    }
}
