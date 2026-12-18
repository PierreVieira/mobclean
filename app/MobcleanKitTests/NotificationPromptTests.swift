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
        #expect(prompt.shown == .notDetermined)
        #expect(prefs.askedForNotifications)
        #expect(prompt.allow() == .askMacOS)
        #expect(prompt.shown == nil)
        #expect(await prompt.request() == .authorized)
        #expect(n.requests == 1)
        await prompt.check()
        #expect(prompt.shown == nil)
    }

    @Test func deniedOpensSystemSettings() async {
        let (prompt, _, n) = prompt(.denied)
        await prompt.check()
        #expect(prompt.shown == .denied)
        #expect(prompt.allow() == .openSystemSettings)
        #expect(n.requests == 0)
    }

    @Test func notNowIsForGood() async {
        let defaults = freshDefaults()
        let prefs = Preferences(defaults: defaults)
        prefs.onboarded = true
        let prompt = NotificationPrompt(preferences: prefs, authorizer: FixtureNotifications(.notDetermined))
        await prompt.check()
        prompt.notNow()
        #expect(prompt.shown == nil)
        #expect(prompt.allow() == .none)
        // A new launch, same defaults: still not asked again.
        let again = NotificationPrompt(preferences: Preferences(defaults: defaults), authorizer: FixtureNotifications(.notDetermined))
        await again.check()
        #expect(again.shown == nil)
    }

    @Test func notAskedWhenOnOrBeforeOnboarding() async {
        let (on, onPrefs, _) = prompt(.authorized)
        await on.check()
        #expect(on.shown == nil)
        #expect(!onPrefs.askedForNotifications)

        let (early, earlyPrefs, _) = prompt(.notDetermined, onboarded: false)
        await early.check()
        #expect(early.shown == nil)
        #expect(!earlyPrefs.askedForNotifications)
    }

    @Test func fixturesPickTheStatusFromTheEnvironment() async {
        #expect(await FixtureNotifications(environment: [:]).status() == .authorized)
        #expect(await FixtureNotifications(environment: ["MOBCLEAN_NOTIFICATIONS": "denied"]).status() == .denied)
    }
}
