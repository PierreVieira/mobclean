import Foundation
import Observation

/// What macOS says about mobclean's notifications.
public enum NotificationStatus: String, Sendable {
    case notDetermined, denied, authorized
}

/// Asks macOS about notifications. The app's is UNUserNotificationCenter; tests and
/// fixtures use `FixtureNotifications`, so they never show the system's prompt.
public protocol NotificationAuthorizing: Sendable {
    func status() async -> NotificationStatus
    /// Shows macOS's prompt, when it hasn't been answered, and gives back the answer.
    func request() async -> NotificationStatus
}

/// A status set up front; `request()` grants it, as a user allowing would.
public final class FixtureNotifications: NotificationAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var current: NotificationStatus
    public private(set) var requests = 0

    public init(_ status: NotificationStatus) { current = status }

    /// `MOBCLEAN_NOTIFICATIONS` picks the status in e2e. Without it, fixtures start with
    /// notifications on, so a flow that isn't about them never sees the prompt.
    public convenience init(environment: [String: String]) {
        self.init(environment["MOBCLEAN_NOTIFICATIONS"].flatMap(NotificationStatus.init(rawValue:)) ?? .authorized)
    }

    public func status() async -> NotificationStatus { lock.withLock { current } }

    public func request() async -> NotificationStatus {
        lock.withLock {
            requests += 1
            if current == .notDetermined { current = .authorized }
            return current
        }
    }
}

/// The main window's one-time question, after onboarding: "turn notifications on?".
/// It shows when notifications aren't on, once only: whatever the answer, mobclean
/// doesn't ask again (Settings > Notifications still can).
@MainActor
@Observable
public final class NotificationPrompt {
    public enum Answer: Equatable {
        /// Ask macOS (`request()`): it hasn't been asked yet.
        case askMacOS
        /// They're off in System Settings, the only place to turn them on.
        case openSystemSettings
        /// Nothing was on screen.
        case none
    }

    /// The question is on screen, about this status.
    public private(set) var shown: NotificationStatus?

    private let preferences: Preferences
    private let authorizer: any NotificationAuthorizing

    public init(preferences: Preferences, authorizer: any NotificationAuthorizing) {
        self.preferences = preferences
        self.authorizer = authorizer
    }

    /// Called when the main window opens: shows the question if it's its time.
    public func check() async {
        guard preferences.onboarded, !preferences.askedForNotifications, shown == nil else { return }
        let status = await authorizer.status()
        guard status != .authorized, preferences.onboarded, !preferences.askedForNotifications else { return }
        // Asked as soon as it shows: quitting with it open doesn't bring it back.
        preferences.askedForNotifications = true
        shown = status
    }

    /// "Allow": macOS's own prompt when it hasn't been asked, System Settings when the
    /// user turned them off there. Decided at once, before the alert goes away.
    public func allow() -> Answer {
        guard let status = shown else { return .none }
        shown = nil
        return status == .denied ? .openSystemSettings : .askMacOS
    }

    /// macOS's prompt, and its answer.
    public func request() async -> NotificationStatus { await authorizer.request() }

    /// "Not Now": gone for good.
    public func notNow() { shown = nil }
}
