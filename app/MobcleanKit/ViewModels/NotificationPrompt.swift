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
    private var count = 0

    public init(_ status: NotificationStatus) { current = status }

    /// `MOBCLEAN_NOTIFICATIONS` picks the status in e2e. Without it, fixtures start with
    /// notifications on, so a flow that isn't about them never sees the prompt.
    public convenience init(environment: [String: String]) {
        self.init(environment["MOBCLEAN_NOTIFICATIONS"].flatMap(NotificationStatus.init(rawValue:)) ?? .authorized)
    }

    /// How many times macOS's prompt would have shown.
    public var requests: Int { lock.withLock { count } }

    public func status() async -> NotificationStatus { lock.withLock { current } }

    public func request() async -> NotificationStatus {
        lock.withLock {
            count += 1
            if current == .notDetermined { current = .authorized }
            return current
        }
    }
}

/// The main window's one-time question, after onboarding: "turn notifications on?".
/// It shows when notifications aren't on, and once answered, either way, mobclean
/// doesn't ask again (Settings > Notifications still can).
@MainActor
@Observable
public final class NotificationPrompt {
    public enum Answer: Equatable {
        /// macOS's own prompt was started (`requesting` finishes with its answer).
        case askedMacOS
        /// They're off in System Settings, the only place to turn them on.
        case openSystemSettings
    }

    /// What the question is about. It stays set while the alert closes, so its title
    /// doesn't change on the way out.
    public private(set) var question: NotificationStatus?
    /// The question is waiting to be answered.
    public private(set) var isAsking = false
    /// macOS's prompt, while it's up.
    public private(set) var requesting: Task<NotificationStatus, Never>?

    private let preferences: Preferences
    private let authorizer: any NotificationAuthorizing

    public init(preferences: Preferences, authorizer: any NotificationAuthorizing) {
        self.preferences = preferences
        self.authorizer = authorizer
    }

    /// Called when the main window opens: puts the question up if it's its time. It's
    /// only "asked" once answered: a question that never got on screen (a sheet was
    /// open, the app quit) is asked at a later launch.
    public func check() async {
        guard preferences.onboarded, !preferences.askedForNotifications, !isAsking else { return }
        let status = await authorizer.status()
        guard status != .authorized, preferences.onboarded, !preferences.askedForNotifications else { return }
        question = status
        isAsking = true
    }

    /// "Allow": macOS's own prompt when it hasn't been asked, System Settings when the
    /// user turned them off there. Nil when nothing was asked.
    public func allow() -> Answer? {
        guard isAsking, let status = question else { return nil }
        answered()
        if status == .denied { return .openSystemSettings }
        let authorizer = authorizer
        requesting = Task { await authorizer.request() }
        return .askedMacOS
    }

    /// "Not Now": gone for good.
    public func notNow() {
        guard isAsking else { return }
        answered()
    }

    private func answered() {
        isAsking = false
        preferences.askedForNotifications = true
    }
}
