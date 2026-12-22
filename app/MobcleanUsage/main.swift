import AppKit
import FirebaseAnalytics
import FirebaseCore

// The only part of mobclean with Google's SDK. It is started by the app with the user's
// usage data shared, reads one event per line of JSON on its standard input
// (MobcleanKit/Usage/UsageHelper.swift), hands them to Firebase Analytics, and ends with its
// input: when mobclean quits, crashes or stops sharing. See docs/analytics.md.

/// One at a time: another may be ending, and the SDK fails when two open its files at once.
func waitForOthers() {
    let fd = open(NSHomeDirectory() + "/Library/mobclean-usage.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    if fd >= 0 { flock(fd, LOCK_EX) }
}

/// Info.plist keeps collection off until this, so forgetting collects nothing first.
@MainActor func handle(_ line: String) {
    guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return }
    if object["forget"] as? Bool == true {
        Analytics.setAnalyticsCollectionEnabled(false)
        Analytics.resetAnalyticsData()
    } else if let name = object["name"] as? String {
        Analytics.setAnalyticsCollectionEnabled(true)
        Analytics.logEvent(name, parameters: object["params"] as? [String: Any])
    }
}

guard Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil else { exit(0) }
waitForOthers()
FirebaseApp.configure()
Thread.detachNewThread {
    while let line = readLine() {
        DispatchQueue.main.async { handle(line) }
    }
    // The SDK writes on a queue of its own: what isn't sent yet goes the next time.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
}
// The SDK only sends from a running application; this one has no window and no Dock icon.
NSApplication.shared.run()
