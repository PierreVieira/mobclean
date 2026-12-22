import Foundation
import Testing
@testable import MobcleanKit

@Suite("Sections, totals and formatting")
struct ModelTests {
    @Test(arguments: [
        ("Git worktrees", "", SidebarSection.worktrees),
        ("Leftover worktree folders", "", .worktrees),
        ("Git branches", "/Users/me/app", .branches),
        ("Android emulators", "", .android),
        ("iOS simulators", "", .ios),
        ("Xcode DerivedData", "", .xcode),
        ("Build caches", "/Users/me/.gradle/caches/build-cache-1", .caches),
        ("Xcode leftovers", "", .xcode),
        ("Old toolchain versions", "/Applications/Xcode-26.4.app", .xcode),
        ("Old toolchain versions", "/Users/me/Library/Android/sdk/system-images/android-34/google_apis/arm64-v8a", .android),
        ("Old toolchain versions", "/Users/me/.gradle/caches/9.8.2", .gradle),
        ("Old toolchain versions", "/Applications/Android Studio 2.app", .gradle),
        ("Agent data", "", .agent),
        ("Something new", "", .agent),
    ])
    func sectionOfCategory(category: String, path: String, expected: SidebarSection) {
        #expect(SidebarSection(category: category, path: path) == expected)
    }

    @MainActor @Test func agentLogos() {
        #expect(SupportedAgent.claudeCode.logo == SupportedAgent.claudeDesktop.logo)
        #expect(Set(SupportedAgent.allCases.map(\.logo)) == ["ClaudeMark", "OpenAIMark", "AntigravityMark", "GrokMark"])
        for agent in SupportedAgent.allCases {
            #expect(AgentConnection(id: agent.id, name: "").logo == agent.logo)
        }
        // Grok is set up by hand, with the id mobclean suggests for its name.
        #expect(AgentConnection(id: "grok", name: "").logo == "GrokMark")
        #expect(AgentConnection(id: AgentConnector.suggestedID("Grok Build"), name: "").logo == "GrokMark")
        // Any other set up by hand has none, whatever its name says.
        for id in ["my-agent", "claude", "grokking"] {
            #expect(AgentConnection(id: id, name: "Claude Code").logo == nil)
        }
    }

    @Test func sectionGroupsAndSymbols() {
        #expect(SidebarSection.categories.filter { $0.group == .agentTasks } == [.worktrees, .branches, .android, .ios])
        #expect(SidebarSection.categories.filter { $0.group == .toolchains } == [.xcode, .gradle, .caches, .agent])
        #expect(SidebarSection.overview.group == nil && SidebarSection.history.group == nil)
        #expect(Set(SidebarSection.allCases.map(\.symbol)).count == SidebarSection.allCases.count)
        #expect(SidebarSection.allCases.filter { $0.brandMark != nil } == [.worktrees, .android, .xcode, .gradle])
        #expect(Set(SidebarSection.allCases.compactMap(\.brandMark)).count == 4)
        #expect(SidebarSection.worktrees.id == "worktrees")
    }

    @Test func itemsAreSortedByVerdictThenSize() throws {
        let report = try ScanReport.decode(Fixtures.data("standard", "scan.json"))
        let names = report.items(in: .worktrees).map(\.name)
        #expect(names == ["remove-compose-multiplatform", "watch-page-drag-minimize", "shared-strings", "reader-prefetch",
                          "mac-app-sandbox", "episode-parts", "ios-runner-retry"])
    }

    @Test func totals() throws {
        let report = try ScanReport.decode(Fixtures.data("standard", "scan.json"))
        let wt = report.totals(in: .worktrees)
        #expect(wt.remove == 7_320_000_000)
        #expect(wt.review == 3_300_000_000)
        #expect(report.totals().remove > wt.remove)
        #expect(!report.isClean)
        #expect(try ScanReport.decode(Fixtures.data("empty", "scan.json")).isClean)
    }

    @Test func cachesInUseDayToDayLeaveTheMacClean() throws {
        let report = try ScanReport.decode(Fixtures.data("caches", "scan.json"))
        #expect(!report.items.contains { !$0.byIDOnly })
        #expect(report.isClean)
    }

    @Test func verdictOrder() {
        #expect(Verdict.allCases.sorted() == [.remove, .review, .keep])
        #expect(Item(id: "k", category: "", name: "", path: "", bytes: 0, verdict: .keep, reason: "").isSelectable == false)
    }

    @Test(arguments: [
        (Int64(0), "0 bytes"),
        (512, "512 bytes"),
        (1_500, "2 KB"),
        (20_000_000, "20 MB"),
        (999_000_000, "1.0 GB"),
        (2_100_000_000, "2.1 GB"),
        (13_700_000_000, "13.7 GB"),
        (1_200_000_000_000, "1.2 TB"),
        (-5, "0 bytes"),
    ])
    func bytes(value: Int64, expected: String) {
        #expect(ByteFormat.string(value, locale: Locale(identifier: "en_US")) == expected)
    }

    @Test func bytesFollowTheLocale() {
        #expect(ByteFormat.string(2_100_000_000, locale: Locale(identifier: "pt_BR")) == "2,1 GB")
    }

    @Test func wholeBytes() {
        let en = Locale(identifier: "en_US")
        #expect(ByteFormat.whole(257_400_000_000, locale: en) == "257 GB")
        #expect(ByteFormat.whole(994_000_000_000, locale: en) == "994 GB")
        #expect(ByteFormat.whole(2_000_000_000_000, locale: en) == "2.0 TB")
        #expect(ByteFormat.whole(20_000_000, locale: en) == "20 MB")
    }

    @Test func progressFraction() {
        #expect(ScanProgress(phase: "a", done: 1, total: 4).fraction == 0.25)
        #expect(ScanProgress(phase: "a", done: 9, total: 4).fraction == 1)
        #expect(ScanProgress(phase: "a").fraction == nil)
        #expect(ScanProgress(phase: "a", done: 1, total: 0).fraction == nil)
    }

    @Test func errorText() {
        #expect(ScannerError.cliNotFound.errorDescription?.contains("not found") == true)
        #expect(ScannerError.failed(status: 3, message: "").errorDescription == "mobclean exited with status 3.")
        #expect(ScannerError.failed(status: 1, message: "boom").errorDescription == "boom")
        #expect(ScannerError.unreadableOutput("x").errorDescription?.hasSuffix("x") == true)
        #expect(ScannerError.fixture("y").errorDescription == "Fixture: y")
    }
}
