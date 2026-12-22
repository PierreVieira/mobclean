import Foundation

/// Where events go: `UsageHelper` in the app, a recorder in tests.
public protocol UsageSink: Sendable {
    func send(_ event: UsageEvent)
    /// Sends nothing more, and forgets what was kept and the id it was kept under.
    func forget()
}

/// Reports the app's crashes: `CrashReports` in the app, a recorder in tests.
@MainActor
public protocol CrashReporter {
    /// Reports crashes from now on, and sends the one the app had the last time.
    func start()
    /// Stops, and erases what wasn't sent and the installation's id. Also asked for at launch while sharing is off, for
    /// a crash since: turning sharing on later must not send it.
    func stop()
}

/// Sends usage events and crash reports while the user shares them (a switch in onboarding and
/// in Settings > General, on by default), and never before onboarding ends: its first screen has
/// the switch.
@MainActor
public final class UsageTracker {
    private let preferences: Preferences
    private let sink: (any UsageSink)?
    private let crashes: (any CrashReporter)?

    /// Without a sink or a crash reporter nothing is sent: debug builds, tests, fixtures, and
    /// builds with no Firebase settings.
    public init(preferences: Preferences, sink: (any UsageSink)?, crashes: (any CrashReporter)? = nil) {
        self.preferences = preferences
        self.sink = sink
        self.crashes = crashes
        preferences.onShareUsageDataChange = { [weak self] in self?.sharingChanged($0) }
    }

    private var shares: Bool { preferences.shareUsageData && preferences.onboarded }

    func track(_ event: UsageEvent) {
        guard shares else { return }
        sink?.send(event)
    }

    /// The app finished launching. Not sooner: AppKit fails when Crashlytics starts before it.
    public func launched(openedForAgent: Bool) {
        reportCrashesIfShared()
        track(.appLaunched(openedForAgent: openedForAgent, scans: preferences.scanFrequency))
    }

    /// Onboarding ended for the first time.
    func onboarded() {
        reportCrashesIfShared()
        track(.onboardingFinished(gitHub: preferences.gitHub, folders: preferences.projectFolders.count))
    }

    private func reportCrashesIfShared() {
        if shares { crashes?.start() } else { crashes?.stop() }
    }

    private func sharingChanged(_ on: Bool) {
        // Also before onboarding ends: an earlier installation can have left something.
        if !on { sink?.forget() }
        reportCrashesIfShared()
    }
}
