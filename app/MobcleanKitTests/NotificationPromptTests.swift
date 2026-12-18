import Foundation
import Testing
@testable import MobcleanKit

@MainActor
@Suite("Notification prompt")
struct NotificationPromptTests {
    func prompt(_ status: NotificationStatus, onboarded: Bool = true) -> (NotificationPrompt, Preferences, FixtureNotifications) {
        let p = Preferences(defaults: freshDefaults())
        p.onboarded = onboarded
        let n = FixtureNotifications(status)
        return (NotificationPrompt(preferences: p, authorizer: n), p, n)
    }

    @Test func asksOnceWhenNotificationsArentOn() async {
        let (prompt, prefs, n) = prompt(.notDetermined)
        await prompt.check()
        #expect(prompt.isAsking && prompt.question == .notDetermined)
        // Not "asked" until answered: a question that never showed comes back.
        #expect(!prefs.askedForNotifications)
        #expect(prompt.allow() == .askedMacOS)
        #expect(!prompt.isAsking && prefs.askedForNotifications)
        // The title stays while the alert closes.
        #expect(prompt.question == .notDetermined)
        #expect(await prompt.requesting?.value == .authorized)
        #expect(n.requests == 1)
        await prompt.check()
        #expect(!prompt.isAsking)
        #expect(prompt.allow() == nil)
    }

    @Test func deniedOpensSystemSettings() async {
        let (prompt, _, n) = prompt(.denied)
        await prompt.check()
        #expect(prompt.isAsking && prompt.question == .denied)
        #expect(prompt.allow() == .openSystemSettings)
        #expect(prompt.requesting == nil)
        #expect(n.requests == 0)
    }

    @Test func notNowIsForGood() async {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        prefs.onboarded = true
        let prompt = NotificationPrompt(preferences: prefs, authorizer: FixtureNotifications(.notDetermined))
        await prompt.check()
        prompt.notNow()
        #expect(!prompt.isAsking && prefs.askedForNotifications)
        #expect(prompt.allow() == nil)
        // A new launch, same defaults: still not asked again.
        let again = NotificationPrompt(preferences: Preferences(defaults: defaults), authorizer: FixtureNotifications(.notDetermined))
        await again.check()
        #expect(!again.isAsking)
    }

    @Test func notAskedWhenOnOrBeforeOnboarding() async {
        let (on, onPrefs, _) = prompt(.authorized)
        await on.check()
        #expect(!on.isAsking)
        #expect(!onPrefs.askedForNotifications)

        let (early, earlyPrefs, _) = prompt(.notDetermined, onboarded: false)
        await early.check()
        #expect(!early.isAsking)
        #expect(!earlyPrefs.askedForNotifications)
    }

    /// The app quit with the question up, unanswered: the next launch asks again.
    @Test func unansweredIsAskedAgain() async {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        prefs.onboarded = true
        await NotificationPrompt(preferences: prefs, authorizer: FixtureNotifications(.notDetermined)).check()
        let next = NotificationPrompt(preferences: Preferences(defaults: defaults), authorizer: FixtureNotifications(.notDetermined))
        await next.check()
        #expect(next.isAsking)
    }

    @Test func fixturesPickTheStatusFromTheEnvironment() async {
        #expect(await FixtureNotifications(environment: [:]).status() == .authorized)
        #expect(await FixtureNotifications(environment: ["MOBCLEAN_NOTIFICATIONS": "denied"]).status() == .denied)
    }
}
