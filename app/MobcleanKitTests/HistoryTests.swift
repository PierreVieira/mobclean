import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite("History")
struct HistoryTests {
    func rec(_ minutesAgo: Double, _ name: String, event: HistoryRecord.Event = .removed, category: String = "Git worktrees",
             bytes: Int64 = 10, backup: String? = nil, device: DeviceConfig? = nil) -> HistoryRecord {
        HistoryRecord(time: Date(timeIntervalSince1970: 1_800_000_000 - minutesAgo * 60), event: event, itemID: "id-\(name)",
                      category: category, name: name, bytes: bytes, backupRef: backup, device: device)
    }

    @Test func groupsByClean() {
        let avd = DeviceConfig(kind: "android-emulator", recreate: "mobclean recreate id-e")
        let records = [
            rec(0, "a"), rec(2, "b", backup: "refs/mobclean/b-1"), rec(3, "e", category: "Android emulators", device: avd),
            rec(60, "c"), rec(61, "d", category: "Old toolchain versions"), rec(62, "l", category: "Leftover worktree folders"),
            rec(-5, "b", event: .restored, backup: "refs/mobclean/b-1"), rec(-6, "e", event: .recreated, category: "Android emulators"),
        ]
        let groups = HistoryGroup.groups(records)
        #expect(groups.count == 2)
        #expect(groups[0].removed.map(\.name) == ["a", "b", "e"])
        #expect(groups[0].bytes == 30 && groups[0].backups.map(\.name) == ["b"] && groups[0].devices.map(\.name) == ["e"])
        #expect(groups[0].openBackups.isEmpty)
        #expect(groups[0].wasBroughtBack(groups[0].removed[1]) && groups[0].wasBroughtBack(groups[0].removed[2]))
        #expect(!groups[0].wasBroughtBack(groups[0].removed[0]))
        // Worktrees and leftover folders are one kind.
        #expect(groups[1].counts.map(\.section) == [.worktrees, .gradle] && groups[1].counts[0].count == 2)
        #expect(groups[0].id == groups[0].removed[0].id)
    }

    @Test func aRestoreMarksOnlyItsOwnBackup() {
        let records = [
            rec(100, "bp", backup: "refs/mobclean/bp-A"), rec(10, "bp", backup: "refs/mobclean/bp-B"),
            rec(5, "bp", event: .restored, backup: "refs/mobclean/bp-B"),
        ]
        let groups = HistoryGroup.groups(records)
        #expect(groups.map { $0.openBackups.map(\.backupRef) } == [[], ["refs/mobclean/bp-A"]])
        let local = HistoryGroup.groups([rec(10, "x", backup: "r")], restoredLocally: ["removed|id-x|\(1_800_000_000 - 600.0)"])
        #expect(local[0].openBackups.isEmpty)
    }

    @Test(arguments: [
        ("branch feature/x is checked out in another worktree (/r/x-2); restore it onto a new branch with --branch NEW", RestoreFailure.Kind.needsNewBranch),
        ("its saved work does not apply to the branch as it is now (conflict); restore it onto a new branch, as it was, with --branch NEW", .needsNewBranch),
        ("the history has no branch for x (it was on a detached HEAD, or removed before mobclean 1.0); name one with --branch", .needsNewBranch),
        ("\"x y\" is not a valid branch name", .needsNewBranch),
        ("/Users/me/Library/Application Support/x already exists; pick another folder with --path", .folderExists),
        ("a branch named x-restored already exists", .other),
        ("no removed worktree named x in mobclean history", .other),
    ])
    func restoreFailures(message: String, kind: RestoreFailure.Kind) {
        let f = RestoreFailure(message: message, path: "/p")
        #expect(f.kind == kind && f.path == "/p")
        #expect(f.suggestsNewBranch == (kind == .needsNewBranch))
    }

    @Test func releaseNotes() {
        let md = """
        - **A live disk ring**: It fills as your disk does.
        * **Restore**  Saved work comes back.
        - Plain line
        Also: 6 fixes.
        not a highlight
        """
        let p = ReleaseNotes.parse(md)
        #expect(p.highlights.map(\.title) == ["A live disk ring", "Restore", "Plain line"])
        #expect(p.highlights[0].text == "It fills as your disk does.")
        #expect(p.highlights[1].text == "Saved work comes back.")
        #expect(p.footnote == "Also: 6 fixes.")
        // What packaging/scripts/appcast.py writes.
        let html = "<ul><li>The mobclean app: a menu bar &amp; a window</li><li>Plain</li></ul><p>Also: 2 fixes.</p>"
        let h = ReleaseNotes.parse(html)
        #expect(h.highlights.map(\.title) == ["The mobclean app", "Plain"])
        #expect(h.highlights[0].text == "a menu bar & a window")
        #expect(h.footnote == "Also: 2 fixes.")
        let n = ReleaseNotes(version: "1.1", current: "1.0", highlights: p.highlights)
        #expect(n.version == "1.1" && n.date == nil)
    }

    @Test func restoreAndRecreateFromTheModel() async {
        let stub = StubScanner()
        let model = AppModel(scanner: stub)
        let wt = rec(0, "wt", backup: "refs/mobclean/wt-1")
        model.askToRestore(wt)
        #expect(model.historyAction == .confirmRestore(wt))
        let ok = RestoreResult(name: "wt", id: "new", path: "/p", branch: "b", uncommitted: 2)
        await stub.set(restore: .success(ok))
        await model.restore(wt, path: "/other", branch: nil)
        #expect(model.historyAction == .restored(wt, ok))
        #expect(await stub.restoreCalls.first?.path == "/other")
        model.dismissHistoryAction()
        #expect(model.historyAction == .idle)

        await stub.set(restore: .failure(.failed(status: 1, message: "checked out in another worktree; use --branch NEW", log: "x")))
        await model.restore(wt, path: "/mine")
        guard case .restoreFailed(_, let f) = model.historyAction else { Issue.record("not failed"); return }
        #expect(f.kind == .needsNewBranch && f.log == "x" && f.path == "/mine")
        await stub.set(restore: .success(RestoreResult(name: "wt", id: "n", path: "/p", branch: "b", warning: "restored, but not recorded")))
        await model.restore(wt, branch: " b2 ")
        #expect(await stub.restoreCalls.last?.branch == "b2")
        #expect(model.restoredLocally.contains(wt.id))

        let dev = rec(0, "e", category: "Android emulators", device: DeviceConfig(kind: "android-emulator"))
        model.askToRecreate(dev)
        #expect(model.historyAction == .confirmRecreate(dev))
        await model.recreate(dev)
        #expect(model.historyAction == .recreateFailed(dev, message: "Fixture: none"))
        let made = RecreateResult(name: "e", kind: "android-emulator", id: "n", path: "/a")
        await stub.set(recreate: .success(made))
        await model.recreate(dev)
        #expect(model.historyAction == .recreated(dev, made))
        #expect(model.historyGroups.isEmpty)
        #expect(made.isAndroid)
    }

    @Test func busyActionsAreNotDismissed() {
        let model = AppModel(scanner: StubScanner())
        let wt = rec(0, "wt")
        model.historyAction = .restoring(wt)
        model.dismissHistoryAction()
        #expect(model.historyAction == .restoring(wt))
        model.historyAction = .recreating(wt)
        model.dismissHistoryAction()
        #expect(model.historyAction == .recreating(wt))
    }

    @Test func cliRestore() async throws {
        let ok = #"{"name":"x","id":"abc","path":"/p","repo":"/r","branch":"b","backup_ref":"refs/mobclean/x-1","uncommitted":3}"#
        let runner = FakeRunner(stdout: ok)
        let r = try await CLIScanner(locator: .fake, runner: runner).restore(id: "id1", path: "~/w", branch: "nb")
        #expect(r.uncommitted == 3 && r.backupRef == "refs/mobclean/x-1")
        #expect(runner.calls.first?.arguments == ["restore", "--json", "--path", "/nonexistent-home/w", "--branch", "nb", "id1"])
        let notRecorded = FakeRunner(status: 1, stdout: #"{"name":"x","id":"abc","path":"/p","branch":"b","error":"restored, but not recorded"}"#)
        #expect(try await CLIScanner(locator: .fake, runner: notRecorded).restore(id: "i", path: nil, branch: nil).warning == "restored, but not recorded")
        let refused = FakeRunner(status: 1, stdout: #"{"error":"the folder exists"}"#)
        await #expect(throws: ScannerError.failed(status: 1, message: "the folder exists", log: "")) {
            try await CLIScanner(locator: .fake, runner: refused).restore(id: "i", path: nil, branch: nil)
        }
        let decoded = try JSONDecoder().decode(RestoreResult.self, from: Data("{}".utf8))
        #expect(decoded.id.isEmpty && decoded.uncommitted == 0)
    }

    @Test func fixtureRestore() async throws {
        let f = FixtureScanner(directory: Fixtures.url("restore-errors"))
        await #expect(throws: ScannerError.self) { try await f.restore(id: "wt-bp-hero", path: nil, branch: nil) }
        let r = try await f.restore(id: "wt-bp-hero", path: "/elsewhere", branch: "feature/bp-hero-restored")
        #expect(r.branch == "feature/bp-hero-restored" && r.path == "/elsewhere")
        #expect(try await f.history().first?.event == .restored)
        await #expect(throws: ScannerError.self) {
            try await FixtureScanner(directory: URL(fileURLWithPath: "/nonexistent")).restore(id: "x", path: nil, branch: nil)
        }
    }
}
