import MobcleanKit
import ServiceManagement
import Sparkle
import SwiftUI
import UserNotifications

@main
struct MobcleanApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var app = AppEnvironment()

    var body: some Scene {
        @Bindable var prefs = app.preferences
        Window("mobclean", id: WindowID.main) {
            RootView()
                .appLanguage(app.preferences.language)
                .environment(\.notifications, app.notifications)
                .environment(app.model)
                .environment(app.onboarding)
                .environment(app.preferences)
                .environment(app)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            UpdateCommands(updates: app.updates)
            LegalCommands(model: app.legal)
        }

        // Never opened by macOS at launch: opening it asks mobclean.app for the text.
        Window("Privacy Policy", id: WindowID.legal) {
            LegalView()
                .appLanguage(app.preferences.language)
                .environment(app.legal)
        }
        .defaultSize(width: 720, height: 760)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        MenuBarExtra(isInserted: $prefs.showInMenuBar) {
            MenuBarPanel()
                .appLanguage(app.preferences.language)
                .environment(app.model)
        } label: {
            MenuBarIconView(style: app.preferences.menuBarIcon, busy: app.isBusy,
                            used: app.model.disk?.usedFraction ?? 0)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .appLanguage(app.preferences.language)
                .environment(\.notifications, app.notifications)
                .environment(app.model)
                .environment(app.onboarding)
                .environment(app.preferences)
                .environment(app)
        }
    }
}

/// Closing the last window leaves the menu bar icon and the background scans running.
/// SwiftUI's own answer depends on how many `Window` scenes the app declares: with one, it quits.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

enum WindowID {
    static let main = "main"
    static let legal = "legal"
}

/// The main window's content: onboarding until it's done, then the main window.
struct RootView: View {
    @Environment(AppEnvironment.self) private var app
    @Environment(Preferences.self) private var prefs
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if prefs.onboarded && !app.showsOnboardingAgain {
                MainWindow(updaterInstall: app.updates.available ? { app.updates.check() } : nil)
                    .frame(minWidth: 900, minHeight: 600)
                    .modifier(NotificationQuestion(prompt: app.notificationPrompt))
            } else {
                OnboardingView {
                    app.showsOnboardingAgain = false
                    model.startScan()
                }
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
    /// The privacy policy and the terms, read only when the user opens them.
    let legal: LegalModel
    /// Notifications as macOS has them; a fixture in tests, so they never ask macOS.
    let notifications: any NotificationAuthorizing
    /// The main window's one-time "turn notifications on?".
    let notificationPrompt: NotificationPrompt
    /// Tests and fixtures post nothing.
    private let postsNotifications: Bool
    /// Sparkle, in release builds outside tests and fixtures.
    let updater: SPUStandardUpdaterController?
    /// The updater's state, observed: Settings, the update banner and the app menu use it.
    let updates: UpdaterState
    private let updaterDelegate: UpdaterDelegate
    /// What agents ask; nil in tests and fixtures, which must not touch the real files.
    let agents: AgentService?
    private var started = false

    init(environment launch: [String: String] = ProcessInfo.processInfo.environment) {
        let environment = Self.hostedTests(launch)
        let defaults = Preferences.defaultsForLaunch(environment: environment)
        let preferences = Preferences(defaults: defaults)
        // e2e flows that aren't about onboarding start past it.
        if environment["MOBCLEAN_SKIP_ONBOARDING"] == "1" { preferences.onboarded = true }
        // e2e: start in a language.
        if let lang = environment["MOBCLEAN_LANGUAGE"].flatMap(AppLanguage.init(rawValue:)) { preferences.language = lang }
        AppLocale.apply(preferences.language)
        preferences.onLanguageChange = { AppLocale.apply($0) }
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
        legal = LegalModel(scanner: scanner)
        let quiet = fixtures || environment["MOBCLEAN_DEFAULTS_SUITE"] != nil
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let delegate = UpdaterDelegate(current: current)
        updaterDelegate = delegate
        // Sparkle can't start without the appcast's public key, which only release builds
        // carry; tests and fixtures never check for updates.
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        let controller = quiet || key.isEmpty || key.hasPrefix("$(") ? nil
            : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: delegate)
        updater = controller
        updates = UpdaterState(updater: controller?.updater)
        // e2e: What's New from a file of release notes.
        if let path = environment["MOBCLEAN_WHATS_NEW"], let text = try? String(contentsOfFile: path, encoding: .utf8) {
            let parsed = ReleaseNotes.parse(text)
            model.whatsNew = ReleaseNotes(version: "1.1.0", current: current, highlights: parsed.highlights, footnote: parsed.footnote)
        }
        delegate.onNotes = { [weak model] notes in model?.whatsNew = notes }
        onboarding = OnboardingModel(preferences: preferences, scanner: scanner, deviceFlow: flow, tokens: tokens)
        // Tests and fixtures never show macOS's notification prompt.
        notifications = quiet ? FixtureNotifications(environment: environment) : SystemNotifications()
        notificationPrompt = NotificationPrompt(preferences: preferences, authorizer: notifications)
        postsNotifications = !quiet
        let agents = quiet ? nil : CLILocator.bundledPath.map {
            AgentService(scanner: scanner, preferences: preferences, helper: URL(fileURLWithPath: $0))
        }
        self.agents = agents
        agents?.requests.onCleaned = { [weak model] ids in Task { await model?.removedForAgent(ids) } }
        agents?.requests.onRecorded = { [weak model] in Task { await model?.refreshDiskAndHistory() } }
        delegate.isBusy = { [weak self] in self?.isBusy ?? false }
        applyAppearance()
        trackChoices()
        model.onScanFinished = { [weak self] report in Task { await self?.notifyFoundSpaceIfAsked(report) } }
        agents?.start()
        // For the app's life, not a window's: closing the window must not stop it.
        Task { await run() }
    }

    /// Unit tests hosted in the app (MobcleanViewTests) start it like a launch from
    /// Finder. There it runs on fixtures that don't exist and preferences of its own, so
    /// it never scans this Mac, reads its settings or asks macOS for anything.
    static func hostedTests(_ environment: [String: String]) -> [String: String] {
        guard environment["XCTestConfigurationFilePath"] != nil, environment["MOBCLEAN_FIXTURES"] == nil else { return environment }
        var e = environment
        e["MOBCLEAN_FIXTURES"] = FileManager.default.temporaryDirectory.appendingPathComponent("mobclean-hosted-tests-no-fixtures").path
        e["MOBCLEAN_DEFAULTS_SUITE"] = "mobclean-hosted-tests"
        e["MOBCLEAN_SKIP_ONBOARDING"] = "1"
        return e
    }

    /// Something is being scanned or removed, for the user or for an agent.
    var isBusy: Bool { model.isScanning || model.isCleaning || agents?.requests.isRemoving == true }

    /// Runs for the app's life: the launch scan and background scans at the pace the
    /// user chose, and the low-space warning.
    func run() async {
        guard !started else { return }
        started = true
        // The scan reads the disk and the history itself.
        if preferences.backgroundScanDue(), case .idle = model.scanState { model.startScan() } else { await model.refreshDiskAndHistory() }
        var lastWarned: Date?
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15 * 60))
            if preferences.backgroundScanDue(), !isBusy { model.startScan() }
            // Free space changes without scans (builds): the ring and the warning read it.
            await model.refreshDisk()
            if preferences.warnLowSpace, let disk = model.disk, disk.total > 0,
               Double(disk.free) / Double(disk.total) < preferences.lowSpaceThreshold,
               lastWarned.map({ Date().timeIntervalSince($0) > 24 * 3600 }) ?? true {
                lastWarned = Date()
                await notify(id: "low-space", title: appString("Your Mac is running out of space"),
                             body: appString("\(ByteFormat.whole(disk.free)) free. Open mobclean to see what can go."))
            }
        }
    }

    /// Applies the login item and the appearance now, and again each time they change.
    private func trackChoices() {
        withObservationTracking {
            _ = preferences.openAtLogin
            _ = preferences.appearance
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applyLoginItem()
                self?.applyAppearance()
                self?.trackChoices()
            }
        }
        applyLoginItem()
    }

    func applyAppearance() {
        switch preferences.appearance {
        case .system: NSApplication.shared.appearance = nil
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// "Tell me when a scan finds space to free": 5 GB or more of safe items.
    private func notifyFoundSpaceIfAsked(_ report: ScanReport) async {
        let summary = ReportSummary(report)
        guard preferences.notifyFoundSpace, summary.removeBytes >= 5_000_000_000 else { return }
        await notify(id: "found-space", title: appString("\(ByteFormat.string(summary.removeBytes)) is safe to remove"),
                     body: appString("\(summary.removeCount) items. Open mobclean to clean them."))
    }

    /// Posts a notification, if the user allowed them.
    private func notify(id: String, title: String, body: String) async {
        guard postsNotifications, await notifications.status() == .authorized else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Onboarding again, from its first step. Until it is finished, the choices made
    /// before stand: quitting halfway doesn't stop the scans.
    var showsOnboardingAgain = false

    func showOnboardingAgain() {
        onboarding.restart()
        showsOnboardingAgain = true
    }

    private func applyLoginItem() {
        let service = SMAppService.mainApp
        let on = service.status == .enabled
        // A build that isn't installed can't be a login item; that is not worth an alert.
        if preferences.openAtLogin && !on { try? service.register() }
        if !preferences.openAtLogin && on { try? service.unregister() }
    }
}

/// The menu bar icon: the logo, or a ring that fills as the disk does. Either shows
/// the filled logo while a scan or a clean runs.
struct MenuBarIconView: View {
    let style: MenuBarIcon
    let busy: Bool
    let used: Double

    var body: some View {
        Group {
            if style == .diskRing && !busy {
                Image(nsImage: Self.ring(used: used))
            } else {
                Image(systemName: busy ? "bubbles.and.sparkles.fill" : "bubbles.and.sparkles")
            }
        }
        .accessibilityLabel("mobclean")
    }

    /// The panel's Ring, as a template image: menu bar labels draw images, not views.
    @MainActor
    static func ring(used: Double) -> NSImage {
        let renderer = ImageRenderer(content: Ring(fraction: used, label: nil, lineWidth: 2.2, diameter: 13)
            .foregroundStyle(.black).tint(.black))
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
}

/// Sparkle's "Check for Updates…" after About in the app menu. Its own `Commands`, so a
/// check starting or ending redraws this item and not every scene. Like the rest of
/// AppKit's app menu, its title follows the language the app launched in.
struct UpdateCommands: Commands {
    let updates: UpdaterState

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(String(localized: "Check for Updates…")) { updates.check() }
                .disabled(!updates.canCheck)
        }
    }
}

/// Sparkle's state, observed: whether a check can start, and the last one. Every place
/// that checks for updates (app menu, Settings, update banner) goes through `check()`.
@MainActor
@Observable
final class UpdaterState {
    private(set) var canCheck = false
    private(set) var lastCheck: Date?
    private var observations: [NSKeyValueObservation] = []
    let updater: SPUUpdater?

    /// Whether this build updates itself (release builds outside tests and fixtures).
    var available: Bool { updater != nil }

    /// A check the user asked for: Sparkle shows what it finds.
    func check() {
        guard canCheck else { return }
        updater?.checkForUpdates()
    }

    init(updater: SPUUpdater?) {
        self.updater = updater
        guard let updater else { return }
        canCheck = updater.canCheckForUpdates
        lastCheck = updater.lastUpdateCheckDate
        observations = [
            updater.observe(\.canCheckForUpdates) { [weak self] u, _ in
                let v = u.canCheckForUpdates
                Task { @MainActor in self?.canCheck = v }
            },
            updater.observe(\.lastUpdateCheckDate) { [weak self] u, _ in
                let v = u.lastUpdateCheckDate
                Task { @MainActor in self?.lastCheck = v }
            },
        ]
    }
}

/// Holds an update's relaunch while a scan or a clean runs: an item being removed is
/// never cut off.
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate, @unchecked Sendable {
    /// Gentle reminders: a scheduled update shows What's New, not Sparkle's alert; its
    /// Restart to Update asks Sparkle, which then shows its install window.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    @MainActor var isBusy: () -> Bool = { false }
    /// Hands an update's notes to What's New when Sparkle finds one.
    @MainActor var onNotes: ((ReleaseNotes) -> Void)?
    let current: String

    init(current: String) { self.current = current }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let parsed = ReleaseNotes.parse(item.itemDescription ?? "")
        let notes = ReleaseNotes(version: item.displayVersionString, current: current, date: item.date,
                                 size: Int64(item.contentLength), highlights: parsed.highlights, footnote: parsed.footnote,
                                 notesURL: item.fullReleaseNotesURL ?? item.releaseNotesURL)
        Task { @MainActor in self.onNotes?(notes) }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        let busy = MainActor.assumeIsolated { isBusy() }
        guard busy else { return false }
        nonisolated(unsafe) let handler = installHandler
        Task { @MainActor in
            while self.isBusy() { try? await Task.sleep(for: .seconds(2)) }
            handler()
        }
        return true
    }
}

extension View {
    /// The app's language on a scene: SwiftUI's Text follows the locale, and the views
    /// are built again so the strings made in code (appString, sizes) follow too.
    func appLanguage(_ language: AppLanguage) -> some View {
        environment(\.locale, AppLocale.locale(for: language)).id(language)
    }
}

/// macOS's notification settings for mobclean: the one place that says what "on" is
/// (provisional counts) and asks for them.
struct SystemNotifications: NotificationAuthorizing {
    /// System Settings > Notifications.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!

    func status() async -> NotificationStatus {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional: .authorized
        case .denied: .denied
        default: .notDetermined
        }
    }

    func request() async -> NotificationStatus {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        return await status()
    }
}

extension EnvironmentValues {
    /// Where views ask about notifications: the app's (a fixture in tests).
    @Entry var notifications: any NotificationAuthorizing = SystemNotifications()
}

/// The question itself, the first time the main window opens after onboarding, once
/// no sheet is open (What's New, the clean, a restore): an alert over a sheet may never
/// show.
struct NotificationQuestion: ViewModifier {
    let prompt: NotificationPrompt
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        let free = !model.showsCleanSheet && model.historyAction == .idle && model.whatsNew == nil
        content
            .task { await prompt.check() }
            .alert(prompt.question == .denied ? "Notifications are off for mobclean" : "Turn on notifications?",
                   isPresented: Binding(get: { prompt.isAsking && free }, set: { if !$0 { prompt.notNow() } })) {
                Button(prompt.question == .denied ? "Open System Settings" : "Allow") {
                    if prompt.allow() == .openSystemSettings { openURL(SystemNotifications.settingsURL) }
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("notifications.allow")
                Button("Not Now", role: .cancel) { prompt.notNow() }
                    .accessibilityIdentifier("notifications.notNow")
            } message: {
                Text("mobclean tells you when free space runs low and when there’s space to free. You can change this later in Settings > Notifications.")
            }
    }
}
