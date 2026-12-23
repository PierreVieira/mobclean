import Foundation
import Testing
@testable import MobcleanKit

@Suite("Report summaries, progress and disk space")
struct SummaryTests {
    @Test func reportSummary() throws {
        let s = ReportSummary(try ScanReport.decode(Fixtures.data("standard", "scan.json")))
        #expect(s.removeCount == 8)
        #expect(s.reviewCount == 8)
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
        ("simulators", .ios), ("deriveddata", .xcode), ("xcode", .xcode), ("toolchain", .gradle), ("build_caches", .caches),
        ("agent_data", .agent), ("fetch", nil), ("measure", nil),
    ])
    func phaseSection(phase: String, section: SidebarSection?) {
        #expect(ScanProgress(phase: phase).section == section)
    }

    @Test func progressEvents() throws {
        let line = #"{"event":"item_removed","time":"2026-12-17T21:46:11Z","phase":"clean","done":1,"total":2,"id":"a","name":"one","bytes":5}"#
        let p = try JSONDecoder().decode(ScanProgress.self, from: Data(line.utf8))
        #expect(p.event == "item_removed" && p.id == "a" && p.bytes == 5 && p.fraction == 0.5)
        let end = try JSONDecoder().decode(ScanProgress.self, from: Data(#"{"event":"clean_end","phase":"clean","freed_bytes":9,"items":3,"repo":"/r","error":"e"}"#.utf8))
        #expect(end.freedBytes == 9 && end.items == 3 && end.repo == "/r" && end.error == "e")
        #expect(try JSONDecoder().decode(ScanProgress.self, from: Data("{}".utf8)).phase == "")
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

    /// The free space a running clean ends with: known from the start, and lower when less goes.
    @Test func freeSpaceAfterAClean() {
        let items = [("a", 300), ("b", 100), ("c", 50)].map {
            Item(id: $0.0, category: "", name: $0.0, path: "", bytes: Int64($0.1), verdict: .remove, reason: "")
        }
        var p = CleanProgress(items: items, freeBefore: 10)
        // Nothing went yet, while everything is read again.
        #expect(p.freeAfter == 460)
        // The re-check left "c" out.
        _ = p.receive(ScanProgress(event: "clean_start", phase: "clean", total: 2, bytes: 400))
        #expect(p.freeAfter == 410)
        _ = p.receive(ScanProgress(event: "item_started", phase: "clean", id: "a"))
        // Stopping, only the current item still goes.
        var stopping = p
        stopping.stopRequested = true
        #expect(stopping.freeAfter == 310)
        _ = stopping.receive(ScanProgress(event: "item_removed", phase: "clean", id: "a", bytes: 300))
        #expect(stopping.freeAfter == 310)
        // What is removed was counted already; what fails is not freed.
        _ = p.receive(ScanProgress(event: "item_removed", phase: "clean", id: "a", bytes: 300))
        #expect(p.freeAfter == 410)
        _ = p.receive(ScanProgress(event: "item_failed", phase: "clean", id: "b", error: "busy"))
        #expect(p.freeAfter == 310)
        #expect(CleanProgress(items: items).freeAfter == nil)
    }

    /// An item that isn't freed counts at the size the re-check measured, as the total does.
    @Test func freeSpaceAfterUsesTheMeasuredSizes() {
        let items = [("a", 300), ("b", 100)].map {
            Item(id: $0.0, category: "", name: $0.0, path: "", bytes: Int64($0.1), verdict: .remove, reason: "")
        }
        var p = CleanProgress(items: items, freeBefore: 10)
        #expect(p.bytesToFree == 400)
        // "b" is 10 by now, not 100.
        _ = p.receive(ScanProgress(event: "clean_start", phase: "clean", total: 2, bytes: 310))
        #expect(p.bytesToFree == 310)
        _ = p.receive(ScanProgress(event: "item_started", phase: "clean", id: "b", bytes: 10))
        var stopping = p
        stopping.stopRequested = true
        #expect(stopping.freeAfter == 20)
        for event in ["item_failed", "item_skipped"] {
            var left = p
            _ = left.receive(ScanProgress(event: event, phase: "clean", id: "b", error: "in use"))
            #expect(left.freeAfter == 310)
        }
    }

    /// What a running clean says, from the CLI's events.
    @Test func activityFollowsTheEvents() {
        let items = ["a", "b", "c"].map { Item(id: $0, category: "", name: $0, path: "", bytes: 1, verdict: .remove, reason: "") }
        var p = CleanProgress(items: items)
        #expect(p.activity == "Starting…")
        _ = p.receive(ScanProgress(phase: "deriveddata"))
        #expect(p.activity == "Reading Xcode data…")
        _ = p.receive(ScanProgress(phase: "pull_requests", repo: "/code/app"))
        #expect(p.activity == "Reading pull requests · app")
        // The re-check let two through.
        _ = p.receive(ScanProgress(event: "clean_start", phase: "clean", total: 2))
        #expect(p.activity == "Removing…")
        _ = p.receive(ScanProgress(event: "item_started", phase: "clean", id: "a"))
        #expect(p.activity == "Removing 1 of 2: a")
        _ = p.receive(ScanProgress(event: "item_removed", phase: "clean", id: "a"))
        _ = p.receive(ScanProgress(event: "item_started", phase: "clean", id: "b"))
        #expect(p.activity == "Removing 2 of 2: b")
        _ = p.receive(ScanProgress(event: "item_removed", phase: "clean", id: "b"))
        #expect(p.activity == "Finishing…")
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
