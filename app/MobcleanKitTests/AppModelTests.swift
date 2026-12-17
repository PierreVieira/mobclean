import Foundation
import Testing
@testable import MobcleanKit

/// A scanner whose answers the test sets, and that can hold a call until released.
actor StubScanner: ScannerClient {
    var scanResult: Result<ScanReport, ScannerError> = .success(ScanReport(items: []))
    var cleanResult: Result<CleanResult, ScannerError> = .success(CleanResult())
    var progressEvents: [ScanProgress] = []
    private(set) var cleanedIDs: [[String]] = []
    private(set) var scans = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var holdNext = false

    func set(scan: Result<ScanReport, ScannerError>) { scanResult = scan }
    func set(clean: Result<CleanResult, ScannerError>) { cleanResult = clean }
    func set(progress: [ScanProgress]) { progressEvents = progress }
    func hold() { holdNext = true }
    func release() { gate?.resume(); gate = nil }

    func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanReport {
        scans += 1
        progressEvents.forEach(progress)
        if holdNext {
            holdNext = false
            await withCheckedContinuation { gate = $0 }
        }
        return try scanResult.get()
    }

    func clean(ids: [String], options: ScanOptions) async throws -> CleanResult {
        cleanedIDs.append(ids)
        return try cleanResult.get()
    }

    func history() async throws -> [HistoryRecord] { [] }
    func recreate(id: String) async throws -> RecreateResult { throw ScannerError.fixture("none") }
}

@MainActor
@Suite("App model")
struct AppModelTests {
    func standard() throws -> ScanReport { try ScanReport.decode(Fixtures.data("standard", "scan.json")) }

    @Test func scanTicksRemoveItemsOnly() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub)
        #expect(model.scanState == .idle)
        await model.scan()
        guard case .finished(let report) = model.scanState else { Issue.record("not finished"); return }
        #expect(model.report == report)
        let checked = model.checkedItems()
        #expect(!checked.isEmpty)
        #expect(checked.allSatisfy { $0.verdict == .remove })
        #expect(model.checkedItems(in: .worktrees).count == 4)
    }

    @Test func toggleReviewAndNeverKeep() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub)
        await model.scan()
        let review = try #require(model.items(in: .worktrees, filter: .review).first)
        let keep = try #require(model.items(in: .worktrees, filter: .keep).first)
        #expect(!model.isChecked(review))
        model.toggle(review)
        #expect(model.isChecked(review))
        model.toggle(review)
        #expect(!model.isChecked(review))
        model.setChecked(review, true)
        #expect(model.isChecked(review))
        model.setChecked(review, false)
        #expect(!model.isChecked(review))
        model.toggle(keep)
        model.setChecked(keep, true)
        #expect(!model.isChecked(keep))
    }

    @Test func focusedItemDefaultsToFirst() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub)
        #expect(model.focusedItem(in: .worktrees) == nil)
        await model.scan()
        #expect(model.focusedItem(in: .worktrees)?.name == "remove-compose-multiplatform")
        model.focused[.worktrees] = "wt-episode-parts"
        #expect(model.focusedItem(in: .worktrees)?.name == "episode-parts")
        #expect(model.items(in: .agent).isEmpty)
    }

    @Test func scanFailure() async {
        let stub = StubScanner()
        await stub.set(scan: .failure(.cliNotFound))
        let model = AppModel(scanner: stub)
        await model.scan()
        #expect(model.scanState == .failed("The mobclean command-line tool was not found."))
        #expect(model.checkedItems().isEmpty)
    }

    @Test func progressAndNoSecondScanWhileRunning() async throws {
        let stub = StubScanner()
        await stub.set(progress: [ScanProgress(phase: "worktrees", done: 1, total: 2)])
        await stub.hold()
        let model = AppModel(scanner: stub)
        model.startScan()
        #expect(model.isScanning)
        // Wait for the progress event to reach the main actor.
        for _ in 0..<100 where model.scanState == .scanning(nil) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.scanState == .scanning(ScanProgress(phase: "worktrees", done: 1, total: 2)))
        model.startScan() // ignored
        await stub.release()
        for _ in 0..<100 where model.isScanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.scanState == .finished(ScanReport(items: [], finishedAt: model.report!.finishedAt)))
    }

    @Test func cleanRemovesThenRescans() async throws {
        let stub = StubScanner()
        let report = try standard()
        await stub.set(scan: .success(report))
        let model = AppModel(scanner: stub)
        await model.scan()
        let picked = model.checkedItems(in: .worktrees)
        let keep = try #require(model.items(in: .worktrees, filter: .keep).first)
        let removed = picked.map { CleanResult.Removed(id: $0.id, name: $0.name, bytes: $0.bytes) }
        await stub.set(clean: .success(CleanResult(removed: removed, freedBytes: 7_320_000_000)))
        await stub.set(scan: .success(ScanReport(items: report.items.filter { i in !picked.contains { $0.id == i.id } })))
        await model.clean(picked + [keep])
        #expect(await stub.cleanedIDs == [picked.map(\.id)])
        guard case .finished(let result) = model.cleanState else { Issue.record("not finished"); return }
        #expect(result.freedBytes == 7_320_000_000)
        #expect(model.items(in: .worktrees).count == 3)
        #expect(!model.isCleaning)
        model.dismissClean()
        #expect(model.cleanState == .idle)
    }

    @Test func cleanOfNothingDoesNothing() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub)
        await model.scan()
        await model.clean(model.items(in: .worktrees, filter: .keep))
        #expect(await stub.cleanedIDs.isEmpty)
        #expect(model.cleanState == .idle)
    }

    @Test func cleanThatCouldNotRun() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        await stub.set(clean: .success(CleanResult(error: "no such id")))
        let model = AppModel(scanner: stub)
        await model.scan()
        await model.clean(model.checkedItems())
        #expect(model.cleanState == .failed("no such id"))
    }

    @Test func cleanThatThrewScansAgain() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        await stub.set(clean: .failure(.failed(status: 2, message: "boom")))
        let model = AppModel(scanner: stub)
        await model.scan()
        let before = model.checkedItems()
        // The CLI died halfway: one item is gone from the disk.
        var after = try standard()
        after.items.removeAll { $0.id == before[0].id }
        await stub.set(scan: .success(after))
        await model.clean(before)
        #expect(model.cleanState == .failed("boom"))
        #expect(!model.items(in: before[0].section).contains { $0.id == before[0].id })
        #expect(await stub.scans == 2)
    }

    @Test func unticksSurviveAScan() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try standard()))
        let model = AppModel(scanner: stub)
        await model.scan()
        let remove = try #require(model.items(in: .worktrees, filter: .remove).first)
        let review = try #require(model.items(in: .worktrees, filter: .review).first)
        model.setChecked(remove, false)
        model.setChecked(review, true)
        await model.scan()
        #expect(!model.isChecked(remove))
        #expect(!model.isChecked(review))
        model.toggle(remove)
        await model.scan()
        #expect(model.isChecked(remove))
    }

    @Test func messageOfAPlainError() {
        struct Plain: Error {}
        #expect(!AppModel.message(Plain()).isEmpty)
    }
}
