import MobcleanKit
import ServiceManagement
import SwiftUI
import UserNotifications

@main
struct MobcleanApp: App {
    @State private var app = AppEnvironment()

    var body: some Scene {
        @Bindable var prefs = app.preferences
        Window("mobclean", id: WindowID.main) {
            RootView()
                .environment(app.model)
                .environment(app.onboarding)
                .environment(app.preferences)
                .environment(app)
        }
        .defaultSize(width: 1280, height: 820)

        MenuBarExtra(isInserted: $prefs.showInMenuBar) {
            MenuBarPanel()
                .environment(app.model)
        } label: {
            Image(systemName: app.model.isScanning || app.model.isCleaning ? "bubbles.and.sparkles.fill" : "bubbles.and.sparkles")
                .accessibilityLabel("mobclean")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(app.model)
                .environment(app.onboarding)
                .environment(app.preferences)
        }
    }
}

enum WindowID {
    static let main = "main"
}

/// The main window's content: onboarding until it's done, then the main window.
struct RootView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(Preferences.self) private var prefs
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if prefs.onboarded {
                MainWindow()
                    .frame(minWidth: 900, minHeight: 600)
            } else {
                OnboardingView { model.startScan() }
            }
        }
        .task { await app.run() }
    }
}

/// Everything the app is made of, put together once per launch.
@MainActor
@Observable
final class AppEnvironment {
    let preferences: Preferences
    let tokens: any TokenStore
    let model: AppModel
    let onboarding: OnboardingModel
    private var started = false

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let defaults = Preferences.defaultsForLaunch(environment: environment)
        let preferences = Preferences(defaults: defaults)
        // e2e flows that aren't about onboarding start past it.
        if environment["MOBCLEAN_SKIP_ONBOARDING"] == "1" { preferences.onboarded = true }
        let fixtures = ScannerFactory.usesFixtures(environment: environment)
        // Tests and fixtures never touch the real Keychain.
        let tokens: any TokenStore = fixtures || environment["MOBCLEAN_DEFAULTS_SUITE"] != nil ? MemoryTokenStore() : KeychainTokenStore()
        let emptyConfig = FileManager.default.temporaryDirectory.appendingPathComponent("mobclean-no-github").path
        try? FileManager.default.createDirectory(atPath: emptyConfig, withIntermediateDirectories: true)
        let scanner = ScannerFactory.make(environment: environment) {
            // UserDefaults and the Keychain can be read from any thread.
            let defaults = Preferences.defaultsForLaunch(environment: environment)
            let mode = GitHubMode(rawValue: defaults.string(forKey: "gitHub") ?? "") ?? .cli
            return CLIScanner.gitHubEnvironment(mode: mode, token: tokens.read(), emptyConfigDir: emptyConfig)
        }
        let flow: GitHubDeviceFlow? = if fixtures {
            GitHubDeviceFlow(clientID: "fixture", http: FixtureHTTPClient(), sleep: { _ in })
        } else {
            GitHubDeviceFlow.bundledClientID.map { GitHubDeviceFlow(clientID: $0) }
        }
        self.preferences = preferences
        self.tokens = tokens
        model = AppModel(scanner: scanner, preferences: preferences)
        onboarding = OnboardingModel(preferences: preferences, scanner: scanner, deviceFlow: flow, tokens: tokens)
    }

    /// Runs for the app's life: the first scan, daily scans, the login item and the
    /// low-space warning.
    func run() async {
        guard !started else { return }
        started = true
        await model.refreshDiskAndHistory()
        if preferences.onboarded, case .idle = model.scanState { model.startScan() }
        var lastWarned: Date?
        while !Task.isCancelled {
            applyLoginItem()
            if preferences.onboarded, preferences.scanDaily, !model.isScanning, !model.isCleaning,
               let last = model.report?.finishedAt, Date().timeIntervalSince(last) > 24 * 3600 {
                model.startScan()
            }
            if preferences.warnLowSpace, let disk = model.disk, disk.total > 0,
               Double(disk.free) / Double(disk.total) < preferences.lowSpaceThreshold,
               lastWarned.map({ Date().timeIntervalSince($0) > 24 * 3600 }) ?? true {
                lastWarned = Date()
                await notifyLowSpace(disk)
            }
            try? await Task.sleep(for: .seconds(15 * 60))
        }
    }

    private func applyLoginItem() {
        let service = SMAppService.mainApp
        let on = service.status == .enabled
        // A build that isn't installed can't be a login item; that is not worth an alert.
        if preferences.openAtLogin && !on { try? service.register() }
        if !preferences.openAtLogin && on { try? service.unregister() }
    }

    private func notifyLowSpace(_ disk: DiskSpace) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Your Mac is running out of space")
        content.body = String(localized: "\(ByteFormat.whole(disk.free)) free. Open mobclean to see what can go.")
        try? await center.add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }
}
