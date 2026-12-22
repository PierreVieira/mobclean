import Foundation

/// Where events go: `UsageHelper` in the app, a recorder in tests.
public protocol UsageSink: Sendable {
    func send(_ event: UsageEvent)
    /// Sends nothing more, and forgets what was kept and the id it was kept under.
    func forget()
}

/// Sends usage events while the user shares usage data (Settings > General, on by default),
/// and never before onboarding ends: it says so on its first screen.
@MainActor
public final class UsageTracker {
    private let preferences: Preferences
    private let sink: (any UsageSink)?

    /// Without a sink nothing is sent: debug builds, tests, fixtures, and builds with no
    /// Firebase settings.
    public init(preferences: Preferences, sink: (any UsageSink)?) {
        self.preferences = preferences
        self.sink = sink
        preferences.onStopSharingUsage = { sink?.forget() }
    }

    func track(_ event: UsageEvent) {
        guard preferences.shareUsageData, preferences.onboarded else { return }
        sink?.send(event)
    }

    public func launched(openedForAgent: Bool) {
        track(.appLaunched(openedForAgent: openedForAgent, scans: preferences.scanFrequency))
    }
}
