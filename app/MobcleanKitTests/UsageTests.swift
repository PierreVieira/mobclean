import Foundation
import Testing
@testable import MobcleanKit

final class RecordingUsage: UsageSink, @unchecked Sendable {
    private let sent = Collector<UsageEvent>()
    private let forgotten = Collector<Bool>()
    var events: [UsageEvent] { sent.values }
    var names: [String] { events.map(\.name) }
    var timesForgotten: Int { forgotten.values.count }
    func send(_ event: UsageEvent) { sent.add(event) }
    func forget() { forgotten.add(true) }
}

@MainActor
private final class RecordingCrashes: CrashReporter {
    var calls: [String] = []
    func start() { calls.append("start") }
    func stop() { calls.append("stop") }
}

@MainActor
@Suite("Usage data")
struct UsageTests {
    private func tracker(onboarded: Bool = true) -> (Preferences, RecordingUsage, UsageTracker) {
        let p = Preferences(defaults: freshDefaults())
        p.onboarded = onboarded
        let sink = RecordingUsage()
        return (p, sink, UsageTracker(preferences: p, sink: sink))
    }

    @Test func itIsOnByDefaultAndTheChoiceStays() {
        let d = freshDefaults()
        let p = Preferences(defaults: d)
        #expect(p.shareUsageData)
        p.shareUsageData = false
        #expect(!Preferences(defaults: d).shareUsageData)
    }

    @Test func nothingIsSentBeforeOnboardingEnds() {
        let (p, sink, usage) = tracker(onboarded: false)
        usage.launched(openedForAgent: false)
        #expect(sink.events.isEmpty)
        let onboarding = OnboardingModel(preferences: p, scanner: StubScanner(), deviceFlow: nil, tokens: MemoryTokenStore())
        onboarding.usage = usage
        onboarding.finish()
        #expect(sink.names == ["onboarding_finished"])
        // Open again later, it is no new user.
        onboarding.finish()
        #expect(sink.names == ["onboarding_finished"])
    }

    @Test func turningItOffForgetsOnceAndStops() {
        let (p, sink, usage) = tracker()
        p.shareUsageData = false
        p.shareUsageData = false
        usage.launched(openedForAgent: true)
        #expect(sink.events.isEmpty && sink.timesForgotten == 1)
        p.shareUsageData = true
        usage.launched(openedForAgent: true)
        #expect(sink.names == ["app_launched"] && sink.timesForgotten == 1)
        #expect(sink.events.first?.params["opened_for_agent"] == .text("yes"))
    }

    @Test func crashesAreReportedOnlyWhileShared() {
        let p = Preferences(defaults: freshDefaults())
        let crashes = RecordingCrashes(), sink = RecordingUsage()
        let usage = UsageTracker(preferences: p, sink: sink, crashes: crashes)
        // Before onboarding ends nothing starts. Turned off, what an earlier installation left goes.
        p.shareUsageData = false
        p.shareUsageData = true
        #expect(crashes.calls == ["stop", "stop"] && sink.timesForgotten == 1)
        crashes.calls = []
        let onboarding = OnboardingModel(preferences: p, scanner: StubScanner(), deviceFlow: nil, tokens: MemoryTokenStore())
        onboarding.usage = usage
        onboarding.finish()
        #expect(crashes.calls == ["start"])
        p.shareUsageData = false
        p.shareUsageData = true
        #expect(crashes.calls == ["start", "stop", "start"])
    }

    @Test func aLaunchWithSharingOffErasesCrashesInsteadOfReportingThem() {
        for (shares, onboarded, call) in [(true, true, "start"), (false, true, "stop"), (true, false, "stop")] {
            let p = Preferences(defaults: freshDefaults())
            p.onboarded = onboarded
            p.shareUsageData = shares
            let crashes = RecordingCrashes()
            UsageTracker(preferences: p, sink: nil, crashes: crashes).launched(openedForAgent: false)
            #expect(crashes.calls == [call])
        }
    }

    @Test func turnedOffInOnboardingNothingIsEverSent() {
        let p = Preferences(defaults: freshDefaults())
        let crashes = RecordingCrashes(), sink = RecordingUsage()
        let usage = UsageTracker(preferences: p, sink: sink, crashes: crashes)
        let onboarding = OnboardingModel(preferences: p, scanner: StubScanner(), deviceFlow: nil, tokens: MemoryTokenStore())
        onboarding.usage = usage
        p.shareUsageData = false
        onboarding.finish()
        usage.launched(openedForAgent: false)
        #expect(sink.events.isEmpty && !crashes.calls.contains("start"))
    }

    @Test func scansAndCleansAreCountedWithoutNames() async throws {
        let (p, sink, usage) = tracker()
        let stub = StubScanner()
        let report = try ScanReport.decode(Fixtures.data("standard", "scan.json"))
        await stub.set(scan: .success(report))
        let model = AppModel(scanner: stub, preferences: p)
        model.usage = usage
        await model.scan()
        await model.clean(model.checkedItems())
        #expect(sink.names == ["scan_finished", "clean_finished"])
        #expect(sink.events.last?.params["by"] == .text("user"))
        let json = String(decoding: try JSONEncoder().encode(sink.events), as: UTF8.self)
        for item in report.items {
            #expect(!json.contains(item.name) && !json.contains(item.path))
        }
    }

    @Test func aFailedScanSaysOnlyWhy() async {
        let (p, sink, usage) = tracker()
        let stub = StubScanner()
        await stub.set(scan: .failure(ScannerError.cliNotFound))
        let model = AppModel(scanner: stub, preferences: p)
        model.usage = usage
        await model.scan()
        await stub.set(scan: .failure(ScannerError.failed(status: 1, message: "/Users/me/secret")))
        await model.scan()
        #expect(sink.events.map(\.params) == [["reason": .text("command_missing")], ["reason": .text("other")]])
    }

    @Test func anAgentSetUpByHandHasNoName() throws {
        let (_, sink, usage) = tracker()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let connector = AgentConnector(store: AgentStore(directory: folder), helper: .usable("/x/mobclean"), home: folder,
                                       applications: [], directory: folder)
        connector.usage = usage
        connector.setUp(name: "My Company Bot", id: "my-company-bot")
        connector.disconnect(AgentConnection(id: "my-company-bot", name: "My Company Bot"))
        #expect(sink.names == ["agent_connected", "agent_disconnected"])
        #expect(sink.events.allSatisfy { $0.params == ["agent": .text("other")] })
        #expect(UsageEvent.agentConnected("codex").params == ["agent": .text("codex")])
    }

    @Test func sizesAreRanges() {
        let gb: Int64 = 1_000_000_000
        let ranges = [0, 1, gb, 5 * gb, 20 * gb, 100 * gb].map(UsageEvent.size)
        #expect(ranges == ["none", "under_1_gb", "1_to_5_gb", "5_to_20_gb", "20_to_100_gb", "over_100_gb"].map { .text($0) })
    }

    /// Google Analytics drops an event it doesn't like without a word.
    @Test func theCatalogHasEveryEventAndNothingElse() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("app/MobcleanKit/Usage/UsageEvent.swift"), encoding: .utf8)
        let made = source.matches(of: /\.init\("([^"]*)", \[/).map { String($0.1) }
        let docs = try String(contentsOf: root.appendingPathComponent("docs/analytics.md"), encoding: .utf8)
        let listed = docs.matches(of: /(?m)^\| `([^`]+)` \|/).map { String($0.1) }
        #expect(!made.isEmpty && Set(made).count == made.count)
        #expect(made.sorted() == listed.sorted())
        for name in made {
            #expect(name.count <= 40 && name.wholeMatch(of: /[a-z][a-z_]*/) != nil)
            #expect(!["firebase_", "google_", "ga_"].contains { name.hasPrefix($0) })
        }
    }

    // MARK: - The helper

    /// A shell script in the helper's place: it keeps the lines it is given.
    private func fakeHelper(_ body: String) throws -> (UsageHelper, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("helper"), out = folder.appendingPathComponent("out")
        try "#!/bin/sh\nout='\(out.path)'\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (UsageHelper(executable: script), out)
    }

    private func lines(_ url: URL) -> [String] {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    @Test func eventsReachTheHelperAndForgettingEndsIt() async throws {
        let (helper, out) = try fakeHelper(#"while read -r line; do echo "$line" >> "$out"; done; echo ended >> "$out""#)
        helper.send(.agentConnected("codex"))
        helper.forget()
        try await eventually { self.lines(out).last == "ended" }
        let seen = lines(out)
        #expect(seen.count == 3 && seen[1] == #"{"forget":true}"#)
        let event = try #require(try JSONSerialization.jsonObject(with: Data(seen[0].utf8)) as? [String: Any])
        #expect(event["name"] as? String == "agent_connected")
        #expect(event["params"] as? [String: String] == ["agent": "codex"])
    }

    @Test func turningItOffAlwaysReachesAHelper() async throws {
        let (helper, out) = try fakeHelper(#"while read -r line; do echo "$line" >> "$out"; done"#)
        for _ in 0..<6 {
            helper.send(.agentConnected("codex"))
            helper.forget()
        }
        try await eventually { self.lines(out).filter { $0.contains("forget") }.count == 6 }
        #expect(lines(out).count == 12)
    }

    @Test func aHelperThatDiesDoesNotTakeTheAppAlong() async throws {
        let (helper, out) = try fakeHelper(#"echo started >> "$out"; exit 1"#)
        for _ in 0..<12 {
            helper.send(.agentConnected("codex"))
            helper.flush()
            try await Task.sleep(for: .milliseconds(80))
        }
        // It isn't started forever either.
        #expect((1...3).contains(lines(out).count))
        UsageHelper(executable: URL(fileURLWithPath: "/nonexistent")).forget()
    }

    @Test func aBuildWithoutFirebaseSettingsHasNoHelper() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID()).app")
        defer { try? FileManager.default.removeItem(at: app) }
        let contents = app.appendingPathComponent(UsageHelper.inBundle + "/Contents")
        for folder in ["MacOS", "Resources"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/mobclean-usage").path)
        #expect(UsageHelper.bundled(in: app) == nil)
        try Data().write(to: contents.appendingPathComponent("Resources/GoogleService-Info.plist"))
        #expect(UsageHelper.bundled(in: app) != nil)
    }
}
