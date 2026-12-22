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

/// Asked to forget before anything else, it doesn't even start the SDK, which would begin as it
/// ended the last time: collecting. Everything the SDK keeps is in this program's container.
func erase() {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? FileManager.default.removeItem(at: support.appendingPathComponent("Google"))
    if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
}

enum Line {
    case forget
    case event(String, [String: Any]?)

    init?(_ line: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        if object["forget"] as? Bool == true { self = .forget }
        else if let name = object["name"] as? String { self = .event(name, object["params"] as? [String: Any]) }
        else { return nil }
    }
}

@MainActor func handle(_ line: String) {
    switch Line(line) {
    case .forget:
        Analytics.setAnalyticsCollectionEnabled(false)
        Analytics.resetAnalyticsData()
    case .event(let name, let params):
        Analytics.logEvent(name, parameters: params)
    case nil: break
    }
}

guard Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil,
      let first = readLine() else { exit(0) }
waitForOthers()
if case .forget = Line(first) { erase(); exit(0) }
FirebaseApp.configure()
// Off in Info.plist, and off since the last time it was asked to forget.
Analytics.setAnalyticsCollectionEnabled(true)
handle(first)
Thread.detachNewThread {
    while let line = readLine() {
        DispatchQueue.main.async { handle(line) }
    }
    // The SDK writes on a queue of its own: what isn't sent yet goes the next time.
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
}
// The SDK only sends from a running application; this one has no window and no Dock icon.
NSApplication.shared.run()
