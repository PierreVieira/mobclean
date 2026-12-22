import AppKit
import Testing
import UserNotifications
@testable import mobclean

@Suite("App delegate")
@MainActor
struct AppDelegateTests {
    /// Asked directly: with more than one `Window` scene SwiftUI keeps the app running
    /// anyway, so the e2e test alone can't tell whether the delegate is there.
    @Test func closingTheLastWindowDoesNotQuit() {
        #expect(!AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    /// The user's clean and an agent's both hold it.
    @Test func quittingWaitsForWhatIsBeingRemoved() async {
        let (removing, explain) = (AppDelegate.isRemoving, AppDelegate.explain)
        defer { (AppDelegate.isRemoving, AppDelegate.explain) = (removing, explain) }
        var told = 0
        AppDelegate.explain = { told += 1 }
        AppDelegate.isRemoving = { true }
        #expect(AppDelegate().applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        // Quit again before the alert shows: still one alert.
        #expect(AppDelegate().applicationShouldTerminate(NSApplication.shared) == .terminateCancel)
        while told == 0 { await Task.yield() }
        AppDelegate.isRemoving = { false }
        #expect(AppDelegate().applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        #expect(told == 1)
    }

    /// A notification leads to its request, and can do nothing else.
    @Test func notificationsOnlyOpenTheirRequest() {
        #expect(NotificationClicks.request(notification: "agent-request.req-1", action: UNNotificationDefaultActionIdentifier) == "req-1")
        #expect(NotificationClicks.request(notification: "agent-request.req-1", action: "review") == "req-1")
        #expect(NotificationClicks.request(notification: "agent-request.req-1", action: "not-now") == nil)
        #expect(NotificationClicks.request(notification: "agent-request.req-1", action: UNNotificationDismissActionIdentifier) == nil)
        #expect(NotificationClicks.request(notification: "agent-removed.req-1", action: UNNotificationDefaultActionIdentifier) == "req-1")
        #expect(NotificationClicks.request(notification: "low-space", action: UNNotificationDefaultActionIdentifier) == nil)
    }

    /// Usage data and crash reports start here.
    @Test func whatWaitsForTheLaunchRunsWhenItEnds() {
        let before = AppDelegate.whenLaunched
        defer { AppDelegate.whenLaunched = before }
        var runs = 0
        AppDelegate.whenLaunched = { runs += 1 }
        AppDelegate().applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(runs == 1)
    }
}
