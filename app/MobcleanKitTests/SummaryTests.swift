import Foundation
import Testing
@testable import MobcleanKit

@Suite("Report summaries, progress and disk space")
struct SummaryTests {
    @Test func reportSummary() throws {
        let s = ReportSummary(try ScanReport.decode(Fixtures.data("standard", "scan.json")))
        #expect(s.removeCount == 8)
        #expect(s.reviewCount == 7)
        #expect(s.keepCount == 5)
        #expect(s.removeSections == [.gradle, .android, .worktrees, .xcode])
        #expect(s.reviewSections.first == .ios)
        #expect(s.sections.first?.section == .gradle)
        #expect(s.bySize.first?.section == .gradle)
        #expect(s.sections.first { $0.section == .worktrees }?.all == 11_520_000_000)
        #expect(s.sections.first?.id == .gradle)
    }

    @Test(arguments: [
        ("worktrees", SidebarSection?.some(.worktrees)), ("leftovers", .worktrees), ("emulators", .android),
        ("android", .android), ("simulators", .ios), ("ios", .ios), ("xcode", .xcode), ("derived_data", .xcode),
        ("toolchains", .gradle), ("gradle", .gradle), ("agent", .agent), ("agent_data", .agent), ("fetch", nil),
    ])
    func phaseSection(phase: String, section: SidebarSection?) {
        #expect(ScanProgress(phase: phase).section == section)
    }

    @Test func progressDecodesPartialTotals() throws {
        let p = try JSONDecoder().decode(ScanProgress.self, from: Data(#"{"phase":"xcode","remove_bytes":5,"review_bytes":6}"#.utf8))
        #expect(p.removeBytes == 5 && p.reviewBytes == 6)
    }

    @Test func diskSpace() {
        #expect(DiskSpace(name: "", free: 250, total: 1000).usedFraction == 0.75)
        #expect(DiskSpace(name: "", free: 0, total: 0).usedFraction == 0)
        let home = DiskSpace.of(URL(fileURLWithPath: NSHomeDirectory()))
        #expect((home?.total ?? 0) > 0)
        #expect(DiskSpace.of(URL(fileURLWithPath: "/nonexistent/\(UUID())")) == nil)
    }

    @Test func cleanProgressFigures() {
        let a = Item(id: "a", category: "Git worktrees", name: "a", path: "", bytes: 300, verdict: .remove, reason: "")
        let b = Item(id: "b", category: "Android emulators", name: "b", path: "", bytes: 100, verdict: .remove, reason: "")
        var p = CleanProgress(items: [a, b], freeBefore: 10)
        #expect(p.fraction == 0)
        #expect(p.steps.map(\.status) == [.waiting, .waiting])
        p.outcomes["a"] = .removed(.init(id: "a", name: "a", bytes: 300))
        p.freed = 300
        p.currentID = "b"
        #expect(p.fraction == 0.75)
        #expect(p.current == b)
        #expect(p.steps.map(\.status) == [.done, .running])
        let empty = CleanProgress(items: [Item(id: "z", category: "", name: "", path: "", bytes: 0, verdict: .remove, reason: "")])
        #expect(empty.fraction == 0)
    }

    @Test func fixtureDiskGrowsWithWhatWasCleaned() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("standard"))
        let before = try #require(await scanner.diskSpace())
        #expect(before.name == "Macintosh HD")
        _ = try await scanner.clean(ids: ["wt-shared-strings"], options: ScanOptions())
        #expect(await scanner.diskSpace()?.free == before.free + 1_800_000_000)
    }

    @Test func fixtureDiskFromFile() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"name":"Data","free":5,"total":10}"#.write(to: dir.appendingPathComponent("disk.json"), atomically: true, encoding: .utf8)
        #expect(await FixtureScanner(directory: dir).diskSpace() == DiskSpace(name: "Data", free: 5, total: 10))
    }

    @Test func cliDiskSpaceReadsHome() async {
        let scanner = CLIScanner(locator: CLILocator(environment: ["HOME": NSHomeDirectory()], isExecutable: { _ in false }))
        #expect((await scanner.diskSpace()?.total ?? 0) > 0)
    }
}
