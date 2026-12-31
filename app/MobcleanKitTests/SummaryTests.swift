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

    /// One big item takes minutes with no item done: what was counted keeps the bar and the line moving.
    @Test func measuringShowsTheBytesCountedWhileNoItemIsDone() throws {
        let line = #"{"event":"measuring","phase":"measure","done":0,"total":2,"counted_bytes":2500000000}"#
        let first = try JSONDecoder().decode(ScanProgress.self, from: Data(line.utf8))
        #expect(first.countedBytes == 2_500_000_000 && first.counted == ByteFormat.string(2_500_000_000))
        #expect(ScanProgress(phase: "measure", done: 0, total: 2, countedBytes: 0).counted == nil)
        #expect(ScanProgress(phase: "measure", done: 0, total: 2).counted == nil)

        let gb: Int64 = 1_000_000_000
        let items = [Item(id: "big", category: "", name: "big", path: "", bytes: 10 * gb, verdict: .remove, reason: ""),
                     Item(id: "empty", category: "", name: "empty", path: "", bytes: 0, verdict: .remove, reason: "")]
        var p = CleanProgress(items: items)
        // Before the measuring began, it says nothing.
        let early = p.receive(first)
        #expect(!early && p.activity == "Starting…")
        _ = p.receive(ScanProgress(phase: "measure", total: 2))
        // The empty one is done at once: half the items, and none of the bytes.
        _ = p.receive(ScanProgress(event: "measured", phase: "measure", done: 1, total: 2, id: "empty", bytes: 0, countedBytes: 0))
        #expect(p.activity == "Measuring sizes · 1 of 2" && p.activityFraction == 0)
        let took = p.receive(ScanProgress(event: "measuring", phase: "measure", done: 1, total: 2, countedBytes: 2_500_000_000))
        #expect(took)
        #expect(p.activity == "Measuring sizes · 1 of 2 · " + ByteFormat.string(2_500_000_000) && p.activityFraction == 0.25)
        // Late ones don't take it back: fewer bytes, fewer items, or another clean's.
        let fewerBytes = p.receive(ScanProgress(event: "measuring", phase: "measure", done: 1, total: 2, countedBytes: gb))
        let fewerItems = p.receive(ScanProgress(event: "measuring", phase: "measure", done: 0, total: 2, countedBytes: 3 * gb))
        let other = p.receive(ScanProgress(event: "measuring", phase: "measure", done: 1, total: 9, countedBytes: 3 * gb))
        #expect(!fewerBytes && !fewerItems && !other && p.activityFraction == 0.25)
        _ = p.receive(ScanProgress(event: "measuring", phase: "measure", done: 1, total: 2, countedBytes: 7 * gb))
        #expect(p.activityFraction == 0.7)
        // It grew since the scan: the bar isn't left full while the removals are still to begin.
        _ = p.receive(ScanProgress(event: "measured", phase: "measure", done: 2, total: 2, id: "big", bytes: 12 * gb, countedBytes: 12 * gb))
        #expect(p.activity == "Measuring sizes · 2 of 2 · " + ByteFormat.string(12 * gb) && p.activityFraction == nil)
        // Once the removals began, one that comes late changes nothing.
        _ = p.receive(ScanProgress(event: "clean_start", phase: "clean", total: 2, bytes: 12 * gb))
        let late = p.receive(ScanProgress(event: "measuring", phase: "measure", done: 2, total: 2, countedBytes: 13 * gb))
        #expect(!late && p.activity == "Removing…" && p.activityFraction == 0)

        // A simulator's size is known, so only the worktrees are measured, and mobclean says what
        // it leaves out: the bytes are counted against the rest, not against all the scan found.
        let mixed = [Item(id: "sim", category: "iOS simulators", name: "sim", path: "", bytes: 9 * gb, verdict: .remove, reason: ""),
                     Item(id: "wt", category: "Git worktrees", name: "wt", path: "", bytes: gb, verdict: .remove, reason: ""),
                     Item(id: "other", category: "Git worktrees", name: "other", path: "", bytes: gb, verdict: .remove, reason: "")]
        var some = CleanProgress(items: mixed)
        let start = try JSONDecoder().decode(ScanProgress.self, from: Data(#"{"event":"phase_start","phase":"measure","total":2,"known_bytes":9000000000}"#.utf8))
        #expect(start.knownBytes == 9 * gb)
        _ = some.receive(start)
        _ = some.receive(ScanProgress(event: "measuring", phase: "measure", done: 0, total: 2, countedBytes: gb))
        #expect(some.activityFraction == 0.5 && some.activity == "Measuring sizes · 0 of 2 · " + ByteFormat.string(gb))
        // The worktrees grew since the scan: with one still being read the bar stops just short
        // of full, and doesn't start moving on its own halfway.
        _ = some.receive(ScanProgress(event: "measured", phase: "measure", done: 1, total: 2, id: "wt", bytes: 3 * gb, countedBytes: 3 * gb))
        #expect(some.activityFraction == 0.99)
        _ = some.receive(ScanProgress(event: "measured", phase: "measure", done: 2, total: 2, id: "other", bytes: gb, countedBytes: 4 * gb))
        #expect(some.activityFraction == nil)
        // A branch is never measured: it doesn't count as one left out.
        let branch = Item(id: "b", category: "Git branches", name: "b", path: "", bytes: 0, verdict: .remove, reason: "")
        var withBranch = CleanProgress(items: [items[0], branch])
        _ = withBranch.receive(ScanProgress(phase: "measure", total: 1))
        _ = withBranch.receive(ScanProgress(event: "measuring", phase: "measure", done: 0, total: 1, countedBytes: 4 * gb))
        #expect(withBranch.activityFraction == 0.4)
        // Nothing to count them against: by the items.
        var none = CleanProgress(items: [items[1]])
        _ = none.receive(ScanProgress(phase: "measure", total: 1))
        _ = none.receive(ScanProgress(event: "measuring", phase: "measure", done: 0, total: 1, countedBytes: 5))
        #expect(none.activityFraction == 0)
    }

    /// Every screen that shows the measuring words it the same way, and none goes back for a late event.
    @Test func aCountIsWordedOnceAndNeverGoesBack() {
        #expect(ScanProgress(phase: "fetch", repo: "/r").countLine == nil)
        #expect(ScanProgress(phase: "measure", done: 3, total: 9).countLine == "3 of 9")
        #expect(ScanProgress(phase: "measure", done: 3, total: 9, countedBytes: 0).countLine == "3 of 9")
        #expect(ScanProgress(phase: "measure", done: 3, total: 9, countedBytes: 5_000_000_000).countLine == "3 of 9 · " + ByteFormat.string(5_000_000_000))

        let shown = ScanProgress(event: "measured", phase: "measure", done: 4, total: 9, id: "a", countedBytes: 6_000)
        func measuring(_ done: Int, _ counted: Int64, total: Int = 9) -> ScanProgress {
            ScanProgress(event: "measuring", phase: "measure", done: done, total: total, countedBytes: counted)
        }
        // Fewer items, fewer bytes, or the same again: behind.
        #expect(measuring(3, 5_000).isBehind(shown) && measuring(4, 5_000).isBehind(shown) && measuring(4, 6_000).isBehind(shown))
        #expect(measuring(3, 9_000).isBehind(shown))
        // More bytes, or more items: not behind.
        #expect(!measuring(4, 7_000).isBehind(shown) && !measuring(5, 6_000).isBehind(shown))
        #expect(!ScanProgress(event: "measured", phase: "measure", done: 5, total: 9, id: "b", countedBytes: 6_000).isBehind(shown))
        // Nothing shown yet, another measuring, or an event that counts nothing: never behind.
        #expect(!measuring(0, 1).isBehind(nil) && !measuring(0, 1, total: 2).isBehind(shown))
        #expect(!measuring(0, 1).isBehind(ScanProgress(phase: "measure", total: 9)))
        #expect(!ScanProgress(phase: "measure", total: 9).isBehind(shown) && !ScanProgress(event: "phase_end", phase: "measure").isBehind(shown))
        #expect(!measuring(0, 1).isBehind(ScanProgress(phase: "toolchain")))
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
        #expect(p.activityFraction == nil)
        // Measuring takes the longest: it says how far it is.
        _ = p.receive(ScanProgress(phase: "measure", total: 4))
        #expect(p.activity == "Measuring sizes…" && p.activityFraction == nil)
        let measured = ScanProgress(event: "measured", phase: "measure", done: 1, total: 4, id: "a", name: "a", bytes: 1)
        let took = p.receive(measured)
        #expect(took)
        #expect(p.activity == "Measuring sizes · 1 of 4" && p.activityFraction == 0.25)
        #expect(p.outcomes.isEmpty && p.freed == 0)
        // Out of order, it doesn't go back.
        let later = p.receive(ScanProgress(event: "measured", phase: "measure", done: 3, total: 4, id: "c"))
        let earlier = p.receive(ScanProgress(event: "measured", phase: "measure", done: 2, total: 4, id: "b"))
        #expect(later && !earlier)
        #expect(p.activity == "Measuring sizes · 3 of 4" && p.activityFraction == 0.75)
        // A retry of the same items: one of the first clean comes before this one measures.
        var retry = CleanProgress(items: items)
        _ = retry.receive(ScanProgress(phase: "worktrees"))
        let tookOld = retry.receive(measured)
        #expect(!tookOld && retry.activity == "Reading worktrees…")
        // All measured, the bar isn't left full while the removals are still to begin.
        var all = p
        _ = all.receive(ScanProgress(event: "measured", phase: "measure", done: 4, total: 4, id: "b"))
        #expect(all.activity == "Measuring sizes · 4 of 4" && all.activityFraction == nil)
        // One of an earlier clean, late.
        let tookOther = p.receive(ScanProgress(event: "measured", phase: "measure", done: 80, total: 113, id: "other"))
        #expect(!tookOther)
        #expect(p.activity == "Measuring sizes · 3 of 4")
        // The re-check let two through.
        _ = p.receive(ScanProgress(event: "clean_start", phase: "clean", total: 2))
        #expect(p.activity == "Removing…" && p.activityFraction == 0)
        // One that comes late changes nothing.
        let tookLate = p.receive(measured)
        #expect(!tookLate)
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
