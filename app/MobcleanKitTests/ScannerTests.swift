import Foundation
import Testing
@testable import MobcleanKit

@Suite("Finding and running the CLI")
struct CLIScannerTests {
    @Test func locatorPrefersMobcleanCLI() {
        let l = CLILocator(environment: ["MOBCLEAN_CLI": "/x/mobclean", "PATH": "/bin"], isExecutable: { _ in true })
        #expect(l.locate()?.path == "/x/mobclean")
    }

    @Test func locatorDoesNotFallBackWhenMobcleanCLIIsWrong() {
        let l = CLILocator(environment: ["MOBCLEAN_CLI": "/x/mobclean", "PATH": "/bin"], isExecutable: { $0 == "/bin/mobclean" })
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
            #"{"phase":"worktrees","done":1,"total":2}"#, "mobclean: fetching", "  ",
        ])
        let scanner = CLIScanner(locator: .fake, runner: runner, reportsProgress: true)
        let seen = Collector<ScanProgress>()
        let report = try await scanner.scan(options: ScanOptions(scanDirs: ["~/S"], devicePrefixes: ["App_"])) { seen.add($0) }
        #expect(report.items.count == 20)
        #expect(runner.calls.first?.executable == "/fake/mobclean")
        #expect(runner.calls.first?.arguments == ["scan", "--json", "--progress", "--scan-dir", "~/S", "--device-prefix", "App_"])
        #expect(seen.values == [ScanProgress(phase: "worktrees", done: 1, total: 2)])
        let path = try #require(runner.environments.first?["PATH"])
        #expect(path.hasPrefix("/usr/bin"))
        #expect(path.contains("/opt/homebrew/bin"))
    }

    @Test func scanWithoutProgressFlag() async throws {
        let runner = FakeRunner(stdout: "[]")
        _ = try await CLIScanner(locator: .fake, runner: runner).scan(options: ScanOptions()) { _ in }
        #expect(runner.calls.first?.arguments == ["scan", "--json"])
    }

    @Test func scanFailureCarriesTheLastErrorLine() async {
        let runner = FakeRunner(status: 1, stdout: "", stderr: "warning: x\nmobclean: git is not installed\n")
        await #expect(throws: ScannerError.failed(status: 1, message: "git is not installed")) {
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
        let json = String(decoding: try Fixtures.data("clean-errors", "clean.json"), as: UTF8.self)
        let runner = FakeRunner(status: 1, stdout: json)
        let result = try await CLIScanner(locator: .fake, runner: runner).clean(ids: ["a", "b"])
        #expect(runner.calls.first?.arguments == ["clean", "--id", "a", "--id", "b", "--yes", "--json"])
        #expect(result.failed.count == 1)
    }

    @Test func cleanWithoutJSONFails() async {
        let runner = FakeRunner(status: 2, stdout: "", stderr: "mobclean: clean --json needs --yes")
        await #expect(throws: ScannerError.failed(status: 2, message: "clean --json needs --yes")) {
            try await CLIScanner(locator: .fake, runner: runner).clean(ids: ["a"])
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
        await #expect(throws: ScannerError.failed(status: 1, message: "no home")) { try await failing.history() }
        let garbled = CLIScanner(locator: .fake, runner: FakeRunner(stdout: "{"))
        await #expect(throws: ScannerError.self) { try await garbled.history() }
    }

    @Test func recreateFailureUsesTheJSONError() async {
        let runner = FakeRunner(status: 1, stdout: #"{"error":"no removed emulator named x"}"#)
        await #expect(throws: ScannerError.failed(status: 1, message: "no removed emulator named x")) {
            try await CLIScanner(locator: .fake, runner: runner).recreate(id: "x")
        }
    }

    @Test func progressLines() {
        #expect(CLIScanner.parseProgress(#" {"phase":"x","message":"m"} "#) == ScanProgress(phase: "x", message: "m"))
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
            arguments: ["-c", "printf out; printf 'one\\ntwo\\nthree' >&2; exit 3"],
            environment: [:]) { lines.add($0) }
        #expect(out.status == 3)
        #expect(String(decoding: out.stdout, as: UTF8.self) == "out")
        #expect(out.stderr == "one\ntwo\nthree")
        #expect(lines.values == ["one", "two", "three"])
    }

    @Test func missingExecutableThrows() async {
        await #expect(throws: (any Error).self) {
            try await SystemProcessRunner().run(executable: URL(fileURLWithPath: "/nonexistent/x"), arguments: [],
                                                environment: [:]) { _ in }
        }
    }

    @Test func cancellingStopsTheProcess() async throws {
        let task = Task {
            try await SystemProcessRunner().run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                environment: [:]) { _ in }
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let out = try await task.value
        #expect(out.status != 0)
    }
}

@Suite("Fixture scanner")
struct FixtureScannerTests {
    @Test func playsProgressThenReports() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("standard"), stepDelay: .milliseconds(1))
        let seen = Collector<ScanProgress>()
        let report = try await scanner.scan(options: ScanOptions()) { seen.add($0) }
        #expect(seen.values.count == 4)
        #expect(report.items.count == 20)
    }

    @Test func cleanRemovesFromNextScanAndAddsToHistory() async throws {
        let scanner = FixtureScanner(directory: Fixtures.url("standard"))
        let result = try await scanner.clean(ids: ["wt-shared-strings", "wt-ios-runner-retry", "nope"])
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
        let result = try await FixtureScanner(directory: Fixtures.url("clean-errors")).clean(ids: ["x"])
        #expect(result.failed.count == 1)
    }

    @Test func emptyFolderScansEmpty() async throws {
        let scanner = FixtureScanner(directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString))
        #expect(try await scanner.scan(options: ScanOptions()) { _ in }.items.isEmpty)
        #expect(try await scanner.history().isEmpty)
        #expect(try await scanner.clean(ids: ["a"]).removed.isEmpty)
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
