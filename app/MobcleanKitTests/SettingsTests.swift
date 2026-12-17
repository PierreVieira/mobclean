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
        // The CLI's own defaults are left out, for a CLI older than these flags.
        let defaults = Preferences(defaults: freshDefaults()).scanOptions
        #expect(defaults.minIdle == nil && defaults.simIdle == nil && defaults.prLimit == nil && !defaults.keepBranches)

        let runner = FakeRunner(stdout: "[]")
        _ = try await CLIScanner(locator: .fake, runner: runner, reportsProgress: false).scan(options: o) { _ in }
        #expect(runner.calls.first?.arguments.suffix(8) == ["--keep-branches", "--min-idle", "259200s", "--sim-idle", "0s",
                                                            "--pr-limit", "50", "--no-discover"])
    }

    @Test func olderChoicesAndPaces() {
        let d = freshDefaults()
        d.set(false, forKey: "scanDaily")
        #expect(Preferences(defaults: d).scanFrequency == .manual)
        let p = Preferences(defaults: freshDefaults())
        p.scanFrequency = .weekly
        p.scanDaily = true
        #expect(p.scanFrequency == .weekly)
        p.scanDaily = false
        p.scanDaily = true
        #expect(p.scanFrequency == .daily)
        #expect(Preferences.clampedPRLimit(0) == 1 && Preferences.clampedPRLimit(9999) == 5000)
        p.pullRequestLimit = 0
        #expect(p.scanOptions.prLimit == 1)

        #expect(!p.backgroundScanDue()) // not onboarded
        p.onboarded = true
        #expect(p.backgroundScanDue())
        let now = Date()
        p.lastScanAt = now.addingTimeInterval(-3600)
        #expect(!p.backgroundScanDue(now: now))
        #expect(p.backgroundScanDue(now: now.addingTimeInterval(24 * 3600)))
        p.scanFrequency = .weekly
        #expect(!p.backgroundScanDue(now: now.addingTimeInterval(24 * 3600)))
        p.scanFrequency = .manual
        #expect(!p.backgroundScanDue(now: now.addingTimeInterval(30 * 24 * 3600)))
    }

    @Test func scansAreRememberedAcrossLaunches() async throws {
        let d = freshDefaults()
        let prefs = Preferences(defaults: d)
        await AppModel(scanner: StubScanner(), preferences: prefs).scan()
        #expect(Preferences(defaults: d).lastScanAt != nil)
    }

    @Test func theCleanKeepsBranchesAsTheSheetSays() async throws {
        let stub = StubScanner()
        await stub.set(scan: .success(try ScanReport.decode(Fixtures.data("standard", "scan.json"))))
        let prefs = Preferences(defaults: freshDefaults())
        let model = AppModel(scanner: stub, preferences: prefs)
        await model.scan()
        prefs.deleteMergedBranches = false // after the scan
        model.requestCleanConfirmation(of: model.checkedItems(in: .worktrees))
        #expect(model.confirmation?.branchesDeleted == 0)
        model.confirmClean()
        try await eventually { !model.isCleaning }
        #expect(await stub.cleanOptions.first?.keepBranches == true)
    }

    @Test func aScanTellsWhoListens() async throws {
        let stub = StubScanner()
        let model = AppModel(scanner: stub)
        let seen = Collector<Int>()
        model.onScanFinished = { r in seen.add(r.items.count) }
        await model.scan()
        #expect(seen.values == [0])
    }

    @Test func afterOnboardingAGhHiccupKeepsTheMode() async {
        let stub = StubScanner()
        await stub.set(github: GitHubStatus(installed: true, signedIn: false))
        let prefs = Preferences(defaults: freshDefaults())
        prefs.onboarded = true
        let m = OnboardingModel(preferences: prefs, scanner: stub, deviceFlow: nil, tokens: MemoryTokenStore())
        await m.load()
        #expect(prefs.gitHub == .cli)
    }

    @Test func cliVersionAndScanLog() async throws {
        let runner = FakeRunner { args in
            args == ["version"] ? (ProcessOutput(status: 0, stdout: Data("mobclean 1.0.0\n".utf8)), [])
                : (ProcessOutput(status: 0, stdout: Data("[]".utf8),
                                 stderr: "{\"event\":\"phase_start\",\"phase\":\"fetch\"}\nnote: gh is offline\n"), [])
        }
        let scanner = CLIScanner(locator: .fake, runner: runner)
        #expect(await scanner.cliVersion() == "1.0.0")
        #expect(try await scanner.scan(options: ScanOptions()) { _ in }.log == "note: gh is offline")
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
