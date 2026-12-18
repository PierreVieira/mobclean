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
            rec(60, "c"), rec(61, "d", category: "Old toolchain versions"),
            rec(-5, "b", event: .restored, backup: "refs/mobclean/b-1"), rec(-6, "e", event: .recreated, category: "Android emulators"),
        ]
        let groups = HistoryGroup.groups(records)
        #expect(groups.count == 2)
        #expect(groups[0].removed.map(\.name) == ["a", "b", "e"])
        #expect(groups[0].bytes == 30 && groups[0].backups.map(\.name) == ["b"] && groups[0].devices.map(\.name) == ["e"])
        #expect(groups[0].counts.map(\.count) == [2, 1])
        #expect(groups[0].restoredRecord(of: groups[0].removed[1]) != nil)
        #expect(groups[0].restoredRecord(of: groups[0].removed[0]) == nil)
        #expect(groups[0].recreatedRecord(of: groups[0].removed[2]) != nil)
        #expect(groups[1].removed.map(\.name) == ["c", "d"])
        #expect(groups[0].id == groups[0].time)
    }

    @Test(arguments: [
        ("fatal: 'feature/x' is already checked out at '/r/.claude/worktrees/x-2'", RestoreFailure.Kind.branchInUse),
        ("the branch is checked out in another worktree", .branchInUse),
        ("/r/.claude/worktrees/x exists: pick another with --path", .folderExists),
        ("the saved work no longer applies: the branch moved on", .doesNotApply),
        ("no removed worktree named x in mobclean history", .other),
    ])
    func restoreFailures(message: String, kind: RestoreFailure.Kind) {
        let f = RestoreFailure(message: message)
        #expect(f.kind == kind)
        #expect(f.suggestsNewBranch == (kind == .branchInUse || kind == .doesNotApply))
    }

    @Test func releaseNotes() {
        let text = """
        <ul><li>
        - **A live disk ring**: It fills as your disk does.
        * **Restore**  Saved work comes back.
        - Plain line
        Also: 6 fixes.
        not a highlight
        """
        let p = ReleaseNotes.parse(text)
        #expect(p.highlights.map(\.title) == ["A live disk ring", "Restore", "Plain line"])
        #expect(p.highlights[0].text == "It fills as your disk does.")
        #expect(p.highlights[1].text == "Saved work comes back.")
        #expect(p.footnote == "Also: 6 fixes.")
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

        await stub.set(restore: .failure(.failed(status: 1, message: "the branch is checked out in another worktree", log: "x")))
        await model.restore(wt)
        guard case .restoreFailed(_, let f) = model.historyAction else { Issue.record("not failed"); return }
        #expect(f.kind == .branchInUse && f.log == "x")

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
