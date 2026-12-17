import MobcleanKit
import ServiceManagement
import Sparkle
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
            MenuBarIconView(style: app.preferences.menuBarIcon, busy: app.model.isScanning || app.model.isCleaning,
                            used: app.model.disk?.usedFraction ?? 0)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(app.model)
                .environment(app.onboarding)
                .environment(app.preferences)
                .environment(app)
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
    /// Sparkle, outside tests and fixtures: those never check for updates.
    let updater: SPUStandardUpdaterController?
    /// Shown in Settings › General.
    var lastUpdateCheck: Date? { updater?.updater.lastUpdateCheckDate }
    private var started = false
    private var notifiedFoundFor: Date?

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
            // UserDefaults and the Keychain can be read from any thread. The Keychain is
            // read only in the mode that uses it.
            let mode = Preferences.gitHubMode(in: Preferences.defaultsForLaunch(environment: environment))
            return CLIScanner.gitHubEnvironment(mode: mode, token: mode == .browser ? tokens.read() : nil, emptyConfigDir: emptyConfig)
        }
        let flow: GitHubDeviceFlow? = if fixtures {
            GitHubDeviceFlow(clientID: "fixture", http: FixtureHTTPClient(), sleep: { _ in })
        } else {
            GitHubDeviceFlow.bundledClientID.map { GitHubDeviceFlow(clientID: $0) }
        }
        self.preferences = preferences
        self.tokens = tokens
        model = AppModel(scanner: scanner, preferences: preferences)
        let quiet = fixtures || environment["MOBCLEAN_DEFAULTS_SUITE"] != nil
        updater = quiet ? nil : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        onboarding = OnboardingModel(preferences: preferences, scanner: scanner, deviceFlow: flow, tokens: tokens)
        // For the app's life, not a window's: closing the window must not stop it.
        Task { await run() }
    }

    /// Runs for the app's life: the first scan, daily scans, the login item and the
    /// low-space warning.
    func run() async {
        guard !started else { return }
        started = true
        // The scan reads the disk and the history itself.
        if preferences.onboarded, case .idle = model.scanState { model.startScan() } else { await model.refreshDiskAndHistory() }
        var lastWarned: Date?
        while !Task.isCancelled {
            applyLoginItem()
            applyAppearance()
            if preferences.onboarded, let interval = preferences.scanFrequency.interval, !model.isScanning, !model.isCleaning,
               let last = model.lastScanStarted, Date().timeIntervalSince(last) > interval {
                model.startScan()
            }
            await notifyFoundSpaceIfAsked()
            // Free space changes without scans (builds): read it every time.
            if preferences.warnLowSpace { await model.refreshDisk() }
            if preferences.warnLowSpace, let disk = model.disk, disk.total > 0,
               Double(disk.free) / Double(disk.total) < preferences.lowSpaceThreshold,
               lastWarned.map({ Date().timeIntervalSince($0) > 24 * 3600 }) ?? true {
                lastWarned = Date()
                await notifyLowSpace(disk)
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    func applyAppearance() {
        switch preferences.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// "Tell me when a scan finds space to free": 5 GB or more of safe items, once per scan.
    private func notifyFoundSpaceIfAsked() async {
        guard preferences.notifyFoundSpace, let report = model.report, report.finishedAt != notifiedFoundFor,
              let summary = model.summary, summary.removeBytes >= 5_000_000_000 else { return }
        notifiedFoundFor = report.finishedAt
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(ByteFormat.string(summary.removeBytes)) is safe to remove")
        content.body = String(localized: "\(summary.removeCount) items. Open mobclean to clean them.")
        try? await center.add(UNNotificationRequest(identifier: "found-space", content: content, trigger: nil))
    }

    /// Starts onboarding again, from its first step.
    func showOnboardingAgain() {
        onboarding.restart()
        preferences.onboarded = false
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
        guard [.authorized, .provisional].contains(await center.notificationSettings().authorizationStatus) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Your Mac is running out of space")
        content.body = String(localized: "\(ByteFormat.whole(disk.free)) free. Open mobclean to see what can go.")
        try? await center.add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }
}

/// The menu bar icon: the logo, or a ring that fills as the disk does.
struct MenuBarIconView: View {
    let style: MenuBarIcon
    let busy: Bool
    let used: Double

    var body: some View {
        Group {
            switch style {
            case .logo:
                Image(systemName: busy ? "bubbles.and.sparkles.fill" : "bubbles.and.sparkles")
            case .diskRing:
                Image(nsImage: Self.ring(used: used))
            }
        }
        .accessibilityLabel("mobclean")
    }

    /// A ring as a template image: menu bar labels draw images, not shapes.
    static func ring(used: Double) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            let inset = rect.insetBy(dx: 2, dy: 2)
            let track = NSBezierPath(ovalIn: inset)
            track.lineWidth = 2
            NSColor.black.withAlphaComponent(0.35).setStroke()
            track.stroke()
            let arc = NSBezierPath()
            let center = NSPoint(x: rect.midX, y: rect.midY)
            arc.appendArc(withCenter: center, radius: inset.width / 2, startAngle: 90,
                          endAngle: 90 - 360 * min(1, max(0, used)), clockwise: true)
            arc.lineWidth = 2
            NSColor.black.setStroke()
            arc.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
