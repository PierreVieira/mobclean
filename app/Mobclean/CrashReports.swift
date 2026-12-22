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
        guard bundle.path(forResource: "GoogleService-Info", ofType: "plist") != nil,
              let id = bundle.bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return CrashReports(folder: caches.appendingPathComponent("com.crashlytics.data").appendingPathComponent(id))
    }

    /// Where the SDK keeps this app's reports.
    private let folder: URL

    private init(folder: URL) { self.folder = folder }

    func start() {
        if FirebaseApp.app() == nil {
            // AppKit hides exceptions otherwise, and Crashlytics never sees them.
            UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
            FirebaseApp.configure()
        }
        Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(true)
    }

    func stop() {
        guard FirebaseApp.app() != nil else {
            // The SDK isn't started just to erase.
            try? FileManager.default.removeItem(at: folder)
            return
        }
        Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(false)
        Crashlytics.crashlytics().deleteUnsentReports()
    }
}
