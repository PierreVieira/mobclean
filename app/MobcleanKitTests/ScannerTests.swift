import Foundation
import Testing
@testable import MobcleanKit

@Suite("Finding and running the CLI")
struct CLIScannerTests {
    @Test func locatorPrefersMobcleanCLI() {
        let l = CLILocator(environment: ["MOBCLEAN_CLI": "/x/mobclean", "PATH": "/bin"], bundled: nil, isExecutable: { _ in true })
        #expect(l.locate()?.path == "/x/mobclean")
    }

    @Test func locatorDoesNotFallBackWhenMobcleanCLIIsWrong() {
        let l = CLILocator(environment: ["MOBCLEAN_CLI": "/x/mobclean", "PATH": "/bin"], bundled: nil, isExecutable: { $0 == "/bin/mobclean" })
        #expect(l.locate() == nil)
    }

    @Test func locatorSearchesPathThenInstallFolders() {
        let onPath = CLILocator(environment: ["PATH": "/a:/b", "HOME": "/h"], isExecutable: { $0 == "/b/mobclean" })
        #expect(onPath.locate()?.path == "/b/mobclean")
        let goInstall = CLILocator(environment: ["PATH": "/a", "HOME": "/h"], isExecutable: { $0 == "/h/go/bin/mobclean" })
        #expect(goInstall.locate()?.path == "/h/go/bin/mobclean")
        let none = CLILocator(environment: ["HOME": "/h"], isExecutable: { _ in false })
        #expect(none.locate() == nil)
    }

    @Test func scanPassesOptionsAndDecodes() async throws {
        let json = String(decoding: try Fixtures.data("standard", "scan.json"), as: UTF8.self)
        let runner = FakeRunner(stdout: json, stderrLines: [
            #"{"event":"phase_start","phase":"worktrees","done":1,"total":2}"#, "mobclean: fetching", "  ",
        ])
        let scanner = CLIScanner(locator: .fake, runner: runner, reportsProgress: true)
        let seen = Collector<ScanProgress>()
        let report = try await scanner.scan(options: ScanOptions(scanDirs: ["~/S"], devicePrefixes: ["App_"])) { seen.add($0) }
        #expect(report.items.count == 21)
        #expect(runner.calls.first?.executable == "/fake/mobclean")
        #expect(runner.calls.first?.arguments == ["scan", "--json", "--progress", "--scan-dir", "/nonexistent-home/S", "--device-prefix", "App_"])
        #expect(runner.calls.first?.directory == "/nonexistent-home")
        #expect(seen.values == [ScanProgress(phase: "worktrees", done: 1, total: 2)])
        let path = try #require(runner.environments.first?["PATH"])
        #expect(path.hasPrefix("/usr/bin"))
        #expect(path.contains("/opt/homebrew/bin"))
    }

    @Test func scanWithoutProgressFlag() async throws {
        let runner = FakeRunner(stdout: "[]")
        _ = try await CLIScanner(locator: .fake, runner: runner, reportsProgress: false).scan(options: ScanOptions()) { _ in }
        #expect(runner.calls.first?.arguments == ["scan", "--json"])
    }

    @Test func locatorIgnoresRelativePathEntries() {
        let l = CLILocator(environment: ["PATH": ".:bin", "HOME": "/h"], bundled: nil, isExecutable: { _ in true })
        #expect(l.locate()?.path == "/opt/homebrew/bin/mobclean")
    }

    @Test func noFetchAndDefaultScanFolders() async throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("StudioProjects"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("code"), withIntermediateDirectories: true)
        let runner = FakeRunner(stdout: "[]")
        let locator = CLILocator(environment: ["MOBCLEAN_CLI": "/fake/mobclean", "HOME": home.path], isExecutable: { _ in true })
        _ = try await CLIScanner(locator: locator, runner: runner).scan(options: ScanOptions(noFetch: true)) { _ in }
        #expect(runner.calls.first?.arguments == ["scan", "--json", "--progress", "--scan-dir", home.path + "/StudioProjects",
                                                  "--scan-dir", home.path + "/code", "--no-fetch"])
    }

    @Test func noFoldersChosenMeansNone() async throws {
        let runner = FakeRunner(stdout: "[]")
        let locator = CLILocator(environment: ["MOBCLEAN_CLI": "/fake/mobclean", "HOME": NSHomeDirectory()], isExecutable: { _ in true })
        _ = try await CLIScanner(locator: locator, runner: runner, reportsProgress: false)
            .scan(options: ScanOptions(usesDefaultFolders: false)) { _ in }
        #expect(runner.calls.first?.arguments == ["scan", "--json"])
    }

    @Test func tilde() {
        #expect(CLIScanner.expandTilde("~", home: "/h") == "/h")
        #expect(CLIScanner.expandTilde("~/a", home: "/h") == "/h/a")
        #expect(CLIScanner.expandTilde("/x/~/a", home: "/h") == "/x/~/a")
        #expect(CLIScanner.expandTilde("~other/a", home: "/h") == "~other/a")
    }

    @Test func scanFailureCarriesTheLastErrorLine() async {
        let runner = FakeRunner(status: 1, stdout: "", stderr: "warning: x\nmobclean: git is not installed\n")
        await #expect(throws: ScannerError.failed(status: 1, message: "git is not installed", log: "warning: x\nmobclean: git is not installed\n")) {
            try await CLIScanner(locator: .fake, runner: runner).scan(options: ScanOptions()) { _ in }
        }
    }

    @Test func scanWithUnreadableOutput() async {
        let runner = FakeRunner(stdout: "Git worktrees\n  REMOVE …")
        await #expect(throws: ScannerError.self) {
            try await CLIScanner(locator: .fake, runner: runner).scan(options: ScanOptions()) { _ in }
        }
    }

    @Test func missingCLI() async {
        let scanner = CLIScanner(locator: CLILocator(environment: [:], isExecutable: { _ in false }), runner: FakeRunner(stdout: ""))
        await #expect(throws: ScannerError.cliNotFound) { try await scanner.history() }
    }

    @Test func cleanNamesEveryIDAndReadsTheResultEvenOnFailure() async throws {
        let json = #"{"removed":[],"failed":[{"id":"a","name":"a","error":"it is running"}],"skipped":[]}"#
        let runner = FakeRunner(status: 1, stdout: json)
        let result = try await CLIScanner(locator: .fake, runner: runner).clean(ids: ["a", "b"], options: ScanOptions(scanDirs: ["/p"], devicePrefixes: ["App_"]))
        #expect(runner.calls.first?.arguments == ["clean", "--id", "a", "--id", "b", "--yes", "--json", "--progress", "--scan-dir", "/p", "--device-prefix", "App_"])
        #expect(result.failed.count == 1)
    }

    @Test func cleanWithoutJSONFails() async {
        let runner = FakeRunner(status: 2, stdout: "", stderr: "mobclean: clean --json needs --yes")
        await #expect(throws: ScannerError.failed(status: 2, message: "clean --json needs --yes", log: "mobclean: clean --json needs --yes")) {
            try await CLIScanner(locator: .fake, runner: runner).clean(ids: ["a"], options: ScanOptions())
        }
    }

    @Test func historyAndRecreate() async throws {
        let history = String(decoding: try Fixtures.data("standard", "history.json"), as: UTF8.self)
        let recreated = String(decoding: try Fixtures.data("standard", "recreate.json"), as: UTF8.self)
        let runner = FakeRunner { args in
            (ProcessOutput(status: 0, stdout: Data((args[0] == "history" ? history : recreated).utf8)), [])
        }
        let scanner = CLIScanner(locator: .fake, runner: runner)
        #expect(try await scanner.history().count == 2)
        #expect(try await scanner.recreate(id: "avd-x").kind == "android-emulator")
        #expect(runner.calls.map(\.arguments) == [["history", "--json"], ["recreate", "--json", "avd-x"]])
    }

    @Test func historyFailures() async {
        let failing = CLIScanner(locator: .fake, runner: FakeRunner(status: 1, stdout: "", stderr: "mobclean: no home"))
        await #expect(throws: ScannerError.failed(status: 1, message: "no home", log: "mobclean: no home")) { try await failing.history() }
        let garbled = CLIScanner(locator: .fake, runner: FakeRunner(stdout: "{"))
        await #expect(throws: ScannerError.self) { try await garbled.history() }
    }

    @Test func recreateFailureUsesTheJSONError() async {
        let runner = FakeRunner(status: 1, stdout: #"{"error":"no removed emulator named x"}"#)
        await #expect(throws: ScannerError.failed(status: 1, message: "no removed emulator named x")) {
            try await CLIScanner(locator: .fake, runner: runner).recreate(id: "x")
        }
    }

    @Test func recreatedButNotRecorded() async throws {
        let runner = FakeRunner(status: 1, stdout: #"{"name":"A","kind":"android-emulator","id":"abc","path":"/a","error":"recreated, but not recorded in history"}"#)
        let r = try await CLIScanner(locator: .fake, runner: runner).recreate(id: "x")
        #expect(r.id == "abc")
        #expect(r.warning == "recreated, but not recorded in history")
    }

    @Test func errorPrefixIsOnlyStrippedAtTheStart() {
        let e = CLIScanner.failure(ProcessOutput(status: 1, stdout: Data(), stderr: "can't read /x/mobclean: denied"))
        #expect(e == .failed(status: 1, message: "can't read /x/mobclean: denied", log: "can't read /x/mobclean: denied"))
    }

    @Test func progressLines() {
        #expect(CLIScanner.parseProgress(#" {"event":"phase_start","phase":"x"} "#) == ScanProgress(phase: "x"))
        #expect(CLIScanner.parseProgress("plain text") == nil)
        #expect(CLIScanner.parseProgress("{broken") == nil)
    }
}

@Suite("Running processes")
struct SystemProcessRunnerTests {
    @Test func runsAndSplitsStandardError() async throws {
        let lines = Collector<String>()
        let out = try await SystemProcessRunner().run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf out; pwd >&2; printf 'one\\ntwo\\nthree' >&2; exit 3"],
            environment: [:], directory: URL(fileURLWithPath: "/tmp")) { lines.add($0) }
        #expect(out.status == 3)
        #expect(String(decoding: out.stdout, as: UTF8.self) == "out")
        #expect(out.stderr.hasSuffix("one\ntwo\nthree"))
        #expect(lines.values.suffix(3) == ["one", "two", "three"])
        #expect(lines.values.first?.hasSuffix("tmp") == true)
    }

    @Test func missingExecutableThrows() async {
        await #expect(throws: (any Error).self) {
            try await SystemProcessRunner().run(executable: URL(fileURLWithPath: "/nonexistent/x"), arguments: [],
                                                environment: [:], directory: nil) { _ in }
        }
    }

    @Test func cancellingStopsTheProcess() async throws {
        let task = Task {
            try await SystemProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                environment: [:], directory: nil) { _ in }
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let out = try await task.value
        #expect(out.status != 0)
    }
}

extension SystemProcessRunnerTests {
    @Test func largeOutputDoesNotBlock() async throws {
        // Far more than a pipe holds, on both streams at once.
        let out = try await SystemProcessRunner().run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "head -c 3000000 /dev/zero | tr '\\0' a; head -c 300000 /dev/zero | tr '\\0' b >&2"],
            environment: [:], directory: nil) { _ in }
        #expect(out.stdout.count == 3_000_000)
        #expect(out.stdout.allSatisfy { $0 == UInt8(ascii: "a") })
        #expect(out.stderr.count == 300_000)
    }

    @Test func cancelledBeforeLaunchDoesNotRun() async throws {
        let task = Task {
            try await Task.sleep(for: .seconds(5)) // cancelled while sleeping: throws
            return try await SystemProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                       environment: [:], directory: nil) { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let state = LaunchState()
        #expect(state.cancel() == false)
        #expect(state.launched() == true)
    }

    @Test func interruptSendsSIGTERM() async throws {
        let stop = ProcessInterrupt()
        let task = Task {
            try await SystemProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                environment: [:], directory: nil, interrupt: stop) { _ in }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!stop.isRequested)
        stop.request()
        let out = try await task.value
        #expect(out.status == 15)
        // Asked before it started: it stops as it starts.
        // Asked twice: the process is told once. A second SIGTERM stops a clean at once.
        let told = Counter()
        let twice = ProcessInterrupt()
        twice.attach { told.add() }
        twice.request()
        twice.request()
        #expect(told.value == 1)
        let before = ProcessInterrupt()
        before.request()
        before.request()
        before.attach { told.add() }
        #expect(told.value == 2)
        let early = ProcessInterrupt()
        early.request()
        let quick = try await SystemProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                        environment: [:], directory: nil, interrupt: early) { _ in }
        #expect(quick.status == 15)
    }

    @Test func cleanPassesItsStopAndEvents() async throws {
        let runner = FakeRunner(status: 143, stdout: #"{"removed":[],"failed":[],"skipped":[],"stopped":true,"not_reached":[{"id":"b","name":"b","bytes":3}]}"#,
                                stderrLines: [#"{"event":"item_started","phase":"clean","id":"a"}"#, "note: x"])
        let stop = ProcessInterrupt()
        let seen = Collector<ScanProgress>()
        let r = try await CLIScanner(locator: .fake, runner: runner).clean(ids: ["a", "b"], options: ScanOptions(), stop: stop) { seen.add($0) }
        #expect(r.stopped && r.notReached.map(\.id) == ["b"] && !r.isComplete)
        #expect(runner.interrupts.first! === stop)
        #expect(seen.values.map(\.event) == ["item_started"])
    }

    @Test func exitSignalAfterFiring() async {
        let s = ExitSignal()
        s.fire()
        await s.wait()
    }
}

@Suite("Fixture scanner")
struct FixtureScannerTests {
    @Test func playsProgressThenReports() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("standard"), stepDelay: .milliseconds(1))
        let seen = Collector<ScanProgress>()
        let report = try await scanner.scan(options: ScanOptions()) { seen.add($0) }
        #expect(seen.values.count == 11)
        #expect(seen.values.compactMap(\.countedBytes) == [9_400_000_000, 30_700_000_000])
        #expect(report.items.count == 21)
    }

    @Test func playsWhatACleanReadsFirst() async throws {
        let seen = Collector<ScanProgress>()
        let result = try await FixtureScanner(directory: Fixtures.url("measuring"))
            .clean(ids: ["wt-watch-page-drag-minimize"], options: ScanOptions(), stop: nil) { seen.add($0) }
        #expect(seen.values.map(\.event) == ["phase_start", "phase_start", "measuring"] + Array(repeating: "measured", count: 4) + ["measuring"]
            + Array(repeating: "measured", count: 4) + ["item_started", "item_removed"])
        #expect(seen.values.compactMap(\.countedBytes) == seen.values.compactMap(\.countedBytes).sorted())
        #expect(result.removed.count == 1)
    }

    @Test func cleanRemovesFromNextScanAndAddsToHistory() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("standard"))
        let result = try await scanner.clean(ids: ["wt-shared-strings", "wt-ios-runner-retry", "nope"], options: ScanOptions())
        #expect(result.removed.map(\.id) == ["wt-shared-strings"])
        #expect(result.freedBytes == 1_800_000_000)
        let report = try await scanner.scan(options: ScanOptions()) { _ in }
        #expect(!report.items.contains { $0.id == "wt-shared-strings" })
        let history = try await scanner.history()
        #expect(history.first?.itemID == "wt-shared-strings")
        #expect(history.first?.category == "Git worktrees")
        #expect(history.count == 3)
    }

    @Test func cleanFromFile() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("clean-errors"))
        let failed = try await scanner.clean(ids: ["avd-BiblePlanner_watch_page_drag"], options: ScanOptions())
        #expect(failed.failed.count == 1 && failed.removed.isEmpty)
        let removed = try await scanner.clean(ids: ["wt-watch-page-drag-minimize", "tc-gradle-9.9.3"], options: ScanOptions())
        #expect(removed.removed.map(\.id) == ["wt-watch-page-drag-minimize"])
        #expect(removed.skipped.map(\.id) == ["tc-gradle-9.9.3"])
        #expect(removed.freeAfter - removed.freeBefore == 2_100_000_000)
    }

    @Test func cleanScriptedSkipAndError() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"skipped":[{"id":"a","reason":"it started running"}]}"#.write(to: dir.appendingPathComponent("clean.json"), atomically: true, encoding: .utf8)
        #expect(try await FixtureScanner(directory: dir).clean(ids: ["a"], options: ScanOptions()).skipped.first?.reason == "it started running")
        try #"{"error":"no such id"}"#.write(to: dir.appendingPathComponent("clean.json"), atomically: true, encoding: .utf8)
        #expect(try await FixtureScanner(directory: dir).clean(ids: ["a"], options: ScanOptions()).error == "no such id")
    }

    @Test func emptyFolderScansEmpty() async throws {
        let scanner = FixtureScanner(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString))
        #expect(try await scanner.scan(options: ScanOptions()) { _ in }.items.isEmpty)
        #expect(try await scanner.history().isEmpty)
        #expect(try await scanner.clean(ids: ["a"], options: ScanOptions()).skipped.map(\.id) == ["a"])
        await #expect(throws: ScannerError.self) { try await scanner.recreate(id: "a") }
    }

    @Test func scanError() async {
        await #expect(throws: ScannerError.failed(status: 1, message: "git is not installed: install the Xcode command line tools")) {
            try await FixtureScanner(directory: Fixtures.url("scan-error")).scan(options: ScanOptions()) { _ in }
        }
    }

    @Test func recreate() async throws {
        let r = try await FixtureScanner(directory: Fixtures.url("standard")).recreate(id: "avd-BiblePlanner_bp_hero")
        #expect(r.name == "BiblePlanner_bp_hero")
    }

    @Test func recreateError() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "its system image is not installed".write(to: dir.appendingPathComponent("recreate-error.txt"), atomically: true, encoding: .utf8)
        await #expect(throws: ScannerError.failed(status: 1, message: "its system image is not installed")) {
            try await FixtureScanner(directory: dir).recreate(id: "a")
        }
    }

    @Test func unreadableFixture() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        // A folder where a file is expected cannot be read.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("history.json"), withIntermediateDirectories: true)
        await #expect(throws: ScannerError.self) { try await FixtureScanner(directory: dir).history() }
    }

    @Test func factoryPicksFixturesOrCLI() {
        let byArg = ScannerFactory.make(environment: [:], arguments: ["app", "-fixtures", "/f"])
        #expect((byArg as? FixtureScanner)?.directory.path == "/f")
        let byEnv = ScannerFactory.make(environment: ["MOBCLEAN_FIXTURES": "/g", "MOBCLEAN_FIXTURE_DELAY_MS": "5"], arguments: [])
        #expect((byEnv as? FixtureScanner)?.stepDelay == .milliseconds(5))
        #expect(ScannerFactory.make(environment: ["MOBCLEAN_FIXTURES": ""], arguments: ["-fixtures"]) is CLIScanner)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
