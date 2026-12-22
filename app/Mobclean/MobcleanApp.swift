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
                .environment(app.review)
                .environment(app)
                .modifier(KeepsOpenWindow(app: app))
        }
        .defaultSize(width: 1280, height: 820)
        // Opened for an agent, it stays out of the way: the notification and the menu bar
        // icon lead to the request.
        .defaultLaunchBehavior(app.opensQuietly ? .suppressed : .automatic)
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
                .environment(app.review)
                .environment(\.reviewRequest, ReviewRequestAction { app.showRequest($0) })
        } label: {
            MenuBarIconView(style: app.preferences.menuBarIcon, busy: app.isBusy,
                            used: app.model.disk?.usedFraction ?? 0,
                            waiting: app.review?.requests.waiting.count ?? 0)
                .modifier(KeepsOpenWindow(app: app))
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
    /// Something is being removed, for the user or for an agent.
    @MainActor static var isRemoving: @MainActor () -> Bool = { false }
    /// Says why mobclean doesn't quit; replaced in tests.
    @MainActor static var explain: @MainActor () -> Void = {
        let alert = NSAlert()
        alert.messageText = appString("mobclean is still working")
        alert.informativeText = appString("Quitting now could leave an item half done. Wait for it to end, or choose Stop After This Item if it is removing, and then quit.")
        alert.runModal()
    }

    /// Runs once the app finished launching. What the app is made of is put together before
    /// that, and Crashlytics started then keeps the app from opening.
    @MainActor static var whenLaunched: @MainActor () -> Void = {}

    func applicationDidFinishLaunching(_ notification: Notification) { Self.whenLaunched() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Runs as mobclean quits.
    @MainActor static var willQuit: @MainActor () -> Void = {}
    /// The alert is on screen: another Quit doesn't show one more.
    @MainActor private static var explaining = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.isRemoving() else { return .terminateNow }
        guard !Self.explaining else { return .terminateCancel }
        Self.explaining = true
        // Not from inside this call: macOS waits for its answer.
        Task { @MainActor in
            Self.explain()
            Self.explaining = false
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { Self.willQuit() }
}

/// Keeps the way to open the main window for a click on a notification, which comes
/// from outside any view. Both the window and the menu bar icon do it: either can be off.
private struct KeepsOpenWindow: ViewModifier {
    let app: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { app.openMainWindow = { openWindow(id: WindowID.main) } }
    }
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
                .environment(app.legal)
            }
        }
        // Over onboarding too, which can be open again. It waits for the sheets of the main
        // window; nothing but the user puts it up.
        .sheet(item: Binding(get: { model.showsCleanSheet || model.historyAction != .idle ? nil : app.review?.reviewing.map(ReviewedRequest.init) },
                             set: { if $0 == nil { app.review?.closeReview() } })) { r in
            if let review = app.review { AgentSheet(review: review, id: r.id) }
        }
    }

    private struct ReviewedRequest: Identifiable { let id: String }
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
    /// Counts what happens, while the user shares usage data.
    let usage: UsageTracker
    /// What agents ask; nil in tests and fixtures, which must not touch the real files.
    let agents: AgentService?
    /// What the screens show of it.
    let review: AgentReview?
    /// A request of an agent opened the app, which was closed. It only changes what is
    /// said and that no window shows; anybody can pass the argument.
    private let openedForAgent: Bool
    var opensQuietly: Bool { openedForAgent && preferences.onboarded && preferences.showInMenuBar }
    /// Told by the views, which alone can open a window.
    @ObservationIgnored var openMainWindow: (() -> Void)?
    private let notificationClicks = NotificationClicks()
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
        // Only release builds count: a developer's own launches aren't usage.
        #if DEBUG
        let sink: (any UsageSink)? = nil
        let crashes: (any CrashReporter)? = nil
        #else
        let sink: (any UsageSink)? = quiet ? nil : UsageHelper.bundled()
        let crashes: (any CrashReporter)? = quiet ? nil : CrashReports.bundled()
        #endif
        let usage = UsageTracker(preferences: preferences, sink: sink, crashes: crashes)
        self.usage = usage
        model.usage = usage
        onboarding.usage = usage
        let agents: AgentService? = if let fixture = scanner as? FixtureScanner {
            // e2e: requests that arrive from a file, and are answered by clicking like any other.
            // MOBCLEAN_FIXTURE_AGENTS_HOME is a folder with agents' settings; a copy of it is edited.
            Self.fixtureAgents(environment, fixture, preferences)
        } else if quiet {
            nil
        } else {
            CLILocator.bundledPath.map { AgentService(scanner: scanner, preferences: preferences, helper: URL(fileURLWithPath: $0)) }
        }
        self.agents = agents
        agents?.requests.usage = usage
        agents?.connector.usage = usage
        review = agents.map { [model] in
            AgentReview(requests: $0.requests) {
                switch model.menuBarState {
                case .cleaning, .cleaned, .cleanNeedsAttention: true
                default: false
                }
            }
        }
        openedForAgent = ProcessInfo.processInfo.arguments.contains("--opened-for-agent")
        agents?.requests.onCleaned = { [weak model] ids in Task { await model?.removedForAgent(ids) } }
        agents?.requests.onBroughtBack = { [weak model] record, back in Task { await model?.broughtBackForAgent(record, back) } }
        agents?.requests.onRecorded = { [weak model] in Task { await model?.refreshDiskAndHistory() } }
        agents?.requests.onRemovedWithoutAsking = { [weak self] r in Task { await self?.notifyRemoved(r) } }
        agents?.requests.onWaiting = { [weak self] r in Task { await self?.notifyWaiting(r) } }
        agents?.requests.onNotWaiting = { [weak self] id in self?.withdrawNotification(id) }
        notificationClicks.onRequest = { [weak self] id in
            // One of what already went outlives the app, and its request doesn't: History has it.
            guard let self else { return }
            if self.agents?.requests.request(id) == nil { self.showHistory(.agents) } else { self.showRequest(id) }
        }
        if !quiet {
            notificationClicks.listen()
            notificationClicks.nameActions()
            preferences.onLanguageChange = { [notificationClicks] in
                AppLocale.apply($0)
                notificationClicks.nameActions()
            }
        }
        // Requests don't outlive the app: neither do the notifications that lead to them.
        AppDelegate.willQuit = { [weak self] in self?.withdrawAllRequestNotifications() }
        AppDelegate.isRemoving = { [weak self] in self?.isRemoving ?? false }
        delegate.isBusy = { [weak self] in self?.isBusy ?? false }
        applyAppearance()
        trackChoices()
        model.onScanFinished = { [weak self] report in Task { await self?.notifyFoundSpaceIfAsked(report) } }
        AppDelegate.whenLaunched = { [usage, openedForAgent] in usage.launched(openedForAgent: openedForAgent) }
        agents?.start()
        // For the app's life, not a window's: closing the window must not stop it.
        Task { await run() }
    }

    private static func fixtureAgents(_ environment: [String: String], _ scanner: FixtureScanner, _ preferences: Preferences) -> AgentService? {
        let requests = environment["MOBCLEAN_FIXTURE_REQUESTS"].map { URL(fileURLWithPath: $0) }
        let home = environment["MOBCLEAN_FIXTURE_AGENTS_HOME"].map { URL(fileURLWithPath: $0) }
        guard requests != nil || home != nil else { return nil }
        return try? AgentService(scanner: scanner, preferences: preferences, requests: requests, home: home)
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

    /// Something is being removed, or brought back for an agent: quitting waits for it.
    var isRemoving: Bool { model.isCleaning || agents?.requests.isWorking == true }

    /// Something is being scanned or removed, for the user or for an agent.
    var isBusy: Bool { model.isScanning || isRemoving }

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

    /// A request is ready to be answered. The notification only leads to it.
    private func notifyWaiting(_ r: AgentRequest) async {
        let wasClosed = openedForAgent && agents?.requests.requests.first?.id == r.id
        let isAuthorized = await notifications.status() == .authorized
        guard preferences.notifyAgentRequests, isAuthorized else {
            // It opened with no window for this request, and no notification says so.
            if wasClosed { await showWindowBehind(r.id) }
            return
        }
        let isClean = r.purpose == .clean
        let what = isClean ? appString("\(r.askedCount) items.") : (r.record?.name.onOneLine ?? "") + "."
        let untilThen = isClean ? appString("Nothing is removed until you answer.") : appString("Nothing changes until you answer.")
        // "Nothing is removed" isn't so once safe items went without asking.
        let alone = AgentText.wentAlone(r).map { $0 + " " + appString("What is left stays until you answer.") }
        let opened = wasClosed ? appString("mobclean was closed, so it opened to ask you.") + " " : ""
        await notify(id: NotificationClicks.prefix + r.id, title: AgentText.shortTitle(r),
                     body: [what, alone ?? opened + untilThen].joined(separator: " "),
                     category: NotificationClicks.category)
        // Answered while macOS was asked about the permission.
        if agents?.requests.request(r.id)?.state != .waiting { withdrawNotification(r.id) }
    }

    /// Safe items went without asking: the user is told each time, whatever they chose about
    /// requests that wait. The menu bar and the sidebar say it too, until it is seen.
    private func notifyRemoved(_ r: AgentRequest) async {
        guard let s = r.withoutAsking else { return }
        guard await notifications.status() == .authorized else {
            // It opened with no window for this request, and no notification says so. One
            // that still waits shows the window by itself.
            if openedForAgent, agents?.requests.requests.first?.id == r.id, r.state != .waiting { await openWindowBehind() }
            return
        }
        await notify(id: NotificationClicks.removedPrefix + r.id,
                     title: s.result.freedBytes > 0 ? appString("Freed \(ByteFormat.string(s.result.freedBytes))")
                         : s.removedCount > 0 ? r.agent.displayName : appString("Nothing was removed"),
                     body: AgentText.aloneText(s, agent: r.agent.displayName))
    }

    /// The main window, whose sidebar has the request, without taking the user's keyboard.
    private func showWindowBehind(_ id: String) async {
        await waitForWindowOpener()
        guard agents?.requests.request(id)?.state == .waiting else { return }
        openMainWindow?()
    }

    private func openWindowBehind() async {
        await waitForWindowOpener()
        openMainWindow?()
    }

    /// The view that can open it may not be there yet, this early.
    private func waitForWindowOpener() async {
        for _ in 0..<50 where openMainWindow == nil { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func withdrawAllRequestNotifications() {
        guard postsNotifications, let ids = agents?.requests.requests.map({ NotificationClicks.prefix + $0.id }), !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    private func withdrawNotification(_ id: String) {
        guard postsNotifications else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [NotificationClicks.prefix + id])
    }

    /// Opens the main window on a request: from the menu bar, or from its notification.
    func showRequest(_ id: String) {
        review?.review(id)
        showMainWindow()
    }

    /// Opens the main window on History, with these.
    func showHistory(_ filter: HistoryFilter) {
        model.showHistory(filter)
        showMainWindow()
    }

    private func showMainWindow() {
        model.acknowledgeScan()
        NSApp.activate()
        if let openMainWindow {
            openMainWindow()
        } else {
            // No view was on screen yet to say how: what a click on the Dock icon does.
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
        }
    }

    /// Posts a notification, if the user allowed them.
    private func notify(id: String, title: String, body: String, category: String? = nil) async {
        guard postsNotifications, await notifications.status() == .authorized else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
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
    /// Requests of agents to answer: a dot on the icon.
    var waiting = 0

    var body: some View {
        Group {
            if waiting > 0 {
                Image(nsImage: Self.waiting(style: busy ? .logo : style, busy: busy, used: used))
            } else if style == .diskRing && !busy {
                Image(nsImage: Self.ring(used: used))
            } else {
                Image(nsImage: busy ? AppGlyph.busyImage : AppGlyph.idleImage)
            }
        }
        .accessibilityLabel(Text(verbatim: waiting > 0 ? "mobclean, " + appString("\(waiting) requests are waiting for you") : "mobclean"))
    }

    /// The icon with a dot at its corner, as a template image.
    @MainActor
    static func waiting(style: MenuBarIcon, busy: Bool, used: Double) -> NSImage {
        .template(Group {
            if style == .diskRing {
                Ring(fraction: used, label: nil, lineWidth: 2.2, diameter: 13)
            } else {
                AppGlyph(busy: busy)
            }
        }
        // The mark has a bubble in that corner, so its dot sits further out.
        .padding(.trailing, style == .diskRing ? 5 : 7)
        .overlay(alignment: .topTrailing) { Circle().frame(width: 6, height: 6) })
    }

    /// The panel's Ring, as a template image.
    @MainActor
    static func ring(used: Double) -> NSImage {
        .template(Ring(fraction: used, label: nil, lineWidth: 2.2, diameter: 13))
    }
}

/// Where a click on a notification goes. Nothing in a notification approves anything: it
/// only opens the request.
final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let prefix = "agent-request."
    /// Of what went without asking. It leads to the same request, and stays when mobclean
    /// quits: the user has to hear about it.
    static let removedPrefix = "agent-removed."
    static let category = "agent-request"
    private static let notNow = "not-now"

    @MainActor var onRequest: @MainActor (String) -> Void = { _ in }

    /// Set at launch, so the click that opens the app is told too.
    func listen() { UNUserNotificationCenter.current().delegate = self }

    /// The buttons, in the language the app is in.
    func nameActions() {
        let actions = [UNNotificationAction(identifier: "review", title: appString("Review…"), options: .foreground),
                       UNNotificationAction(identifier: Self.notNow, title: appString("Not Now"))]
        UNUserNotificationCenter.current().setNotificationCategories([.init(identifier: Self.category, actions: actions, intentIdentifiers: [])])
    }

    /// The request a notification is about; nil when it is about something else.
    static func request(of notification: String) -> String? {
        [prefix, removedPrefix].first(where: notification.hasPrefix).map { String(notification.dropFirst($0.count)) }
    }

    /// The request a response opens; nil when the user put it off, or it isn't about one.
    static func request(notification: String, action: String) -> String? {
        guard action != notNow, action != UNNotificationDismissActionIdentifier else { return nil }
        return request(of: notification)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = Self.request(notification: response.notification.request.identifier, action: response.actionIdentifier) else { return }
        await onRequest(id)
    }

    /// With mobclean in front, only a request shows: the others have said nothing then so far.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        Self.request(of: notification.request.identifier) != nil ? [.banner, .list, .sound] : []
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
    @Environment(AgentReview.self) private var review: AgentReview?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        let free = !model.showsCleanSheet && model.historyAction == .idle && model.whatsNew == nil && review?.reviewing == nil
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
                Text("mobclean tells you when free space runs low, when there’s space to free and when an AI agent asks to remove something. You can change this later in Settings > Notifications.")
            }
    }
}
