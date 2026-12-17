import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite("Settings")
struct SettingsTests {
    @Test func choicesPersistAndBecomeFlags() async throws {
        let d = freshDefaults()
        let p = Preferences(defaults: d)
        #expect(p.scanFrequency == .daily && p.appearance == .system && p.menuBarIcon == .logo)
        #expect(p.deleteMergedBranches && p.newWorktreeGraceDays == 1 && p.simulatorIdleDays == 30)
        #expect(p.pullRequestLimit == 500 && p.findGradleProjectsWithSpotlight && !p.notifyFoundSpace)
        p.scanFrequency = .weekly
        p.appearance = .dark
        p.menuBarIcon = .diskRing
        p.deleteMergedBranches = false
        p.newWorktreeGraceDays = 3
        p.simulatorIdleDays = 0
        p.pullRequestLimit = 50
        p.findGradleProjectsWithSpotlight = false
        p.notifyFoundSpace = true
        let again = Preferences(defaults: d)
        #expect(again.scanFrequency == .weekly && again.appearance == .dark && again.menuBarIcon == .diskRing)
        #expect(again.scanDaily)
        again.scanDaily = false
        #expect(again.scanFrequency == .manual && again.scanFrequency.interval == nil)
        #expect(ScanFrequency.weekly.interval == TimeInterval(604_800))
        let o = again.scanOptions
        #expect(o.keepBranches && o.minIdle == 3 * 86400 && o.simIdle == 0 && o.prLimit == 50 && o.noDiscover)

        let runner = FakeRunner(stdout: "[]")
        _ = try await CLIScanner(locator: .fake, runner: runner, reportsProgress: false).scan(options: o) { _ in }
        #expect(runner.calls.first?.arguments.suffix(8) == ["--keep-branches", "--min-idle", "259200s", "--sim-idle", "0s",
                                                            "--pr-limit", "50", "--no-discover"])
    }

    @Test func cliVersionAndScanLog() async throws {
        let runner = FakeRunner { args in
            args == ["version"] ? (ProcessOutput(status: 0, stdout: Data("mobclean 1.0.0\n".utf8)), [])
                : (ProcessOutput(status: 0, stdout: Data("[]".utf8), stderr: "note: gh is offline\n"), [])
        }
        let scanner = CLIScanner(locator: .fake, runner: runner)
        #expect(await scanner.cliVersion() == "1.0.0")
        #expect(try await scanner.scan(options: ScanOptions()) { _ in }.log == "note: gh is offline\n")
        let failing = CLIScanner(locator: .fake, runner: FakeRunner(status: 2, stdout: ""))
        #expect(await failing.cliVersion() == nil)
        #expect(await FixtureScanner(directory: Fixtures.url("standard")).cliVersion() == "1.0.0")
    }

    @Test func keptBranchesAreNotCountedAsDeleted() throws {
        let items = try ScanReport.decode(Fixtures.data("standard", "scan.json")).items(in: .worktrees)
        #expect(CleanConfirmation(items: items, freeBefore: nil).branchesDeleted == 3)
        #expect(CleanConfirmation(items: items, freeBefore: nil, keepsBranches: true).branchesDeleted == 0)
    }

    @Test func onboardingAgainStartsAtWelcome() {
        let m = OnboardingModel(preferences: Preferences(defaults: freshDefaults()), scanner: StubScanner(), deviceFlow: nil,
                                tokens: MemoryTokenStore())
        m.next(); m.next()
        m.restart()
        #expect(m.step == .welcome)
    }
}
