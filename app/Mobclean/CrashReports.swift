import FirebaseCore
import FirebaseCrashlytics
import Foundation
import MobcleanKit

/// Crash reports, with Firebase Crashlytics. Unlike usage data it runs in the app itself, the
/// only place that sees the app's crashes. It can: its code is open source, and it keeps its
/// files in a folder of this app. See docs/analytics.md.
@MainActor
final class CrashReports: CrashReporter {
    /// Nil in a build without the Firebase project's settings.
    static func bundled(in bundle: Bundle = .main) -> CrashReports? {
        let files = FileManager.default
        guard bundle.path(forResource: "GoogleService-Info", ofType: "plist") != nil,
              let id = bundle.bundleIdentifier,
              let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return CrashReports(
            reports: caches.appendingPathComponent("com.crashlytics.data").appendingPathComponent(id),
            identity: support.appendingPathComponent(id).appendingPathComponent("com.crashlytics")
        )
    }

    /// Where the SDK keeps this app's reports.
    private let reports: URL
    /// Where it keeps the random id of this installation.
    private let identity: URL

    private init(reports: URL, identity: URL) {
        self.reports = reports
        self.identity = identity
    }

    func start() {
        // AppKit hides exceptions otherwise: Crashlytics never sees them, and the app goes on in an
        // unknown state, which isn't safe for one that removes files.
        UserDefaults.standard.register(defaults: [Self.crashOnExceptions: true])
        if FirebaseApp.app() == nil { FirebaseApp.configure() }
        Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(true)
    }

    func stop() {
        UserDefaults.standard.register(defaults: [Self.crashOnExceptions: false])
        if FirebaseApp.app() == nil {
            // The SDK isn't started just to erase.
            try? FileManager.default.removeItem(at: reports)
        } else {
            Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(false)
            Crashlytics.crashlytics().deleteUnsentReports()
        }
        // A running SDK still has the id in memory: the new one comes with the next launch.
        try? FileManager.default.removeItem(at: identity)
    }

    private static let crashOnExceptions = "NSApplicationCrashOnExceptions"
}
