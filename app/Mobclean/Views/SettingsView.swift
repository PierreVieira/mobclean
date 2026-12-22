import AppKit
import MobcleanKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings: every choice of onboarding, and the ones it doesn't ask.
struct SettingsView: View {
    @Environment(OnboardingModel.self) private var onboarding
    @AppStorage(SettingsPane.key) private var pane = SettingsPane.general

    var body: some View {
        TabView(selection: $pane) {
            Tab("General", systemImage: "gearshape", value: .general) { GeneralPane() }
            Tab("Projects", systemImage: "folder", value: .projects) { ProjectsPane() }
            Tab("GitHub", image: "GitHubTab", value: .gitHub) { GitHubPane() }
            Tab("Agents", systemImage: "powerplug", value: .agents) { AgentsPane() }
            Tab("Notifications", systemImage: "bell", value: .notifications) { NotificationsPane() }
            Tab("Advanced", systemImage: "slider.horizontal.3", value: .advanced) { AdvancedPane() }
        }
        .frame(width: 620, height: 560)
        // Read once when Settings opens, not on every pane switch.
        .task { await onboarding.load() }
    }
}

/// The pane Settings shows: the one used last, or the one a button asked for.
enum SettingsPane: String {
    case general, projects, gitHub, agents, notifications, advanced
    static let key = "settingsPane"
}

private struct GeneralPane: View {
    @Environment(Preferences.self) private var prefs
    @Environment(AppEnvironment.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section {
                Toggle("Show in the menu bar", isOn: $prefs.showInMenuBar)
                    .accessibilityIdentifier("settings.menuBar")
                Toggle("Open at login", isOn: $prefs.openAtLogin)
                Picker(selection: $prefs.menuBarIcon) {
                    Label { Text("Logo") } icon: { Image(nsImage: AppGlyph.idleImage) }.tag(MenuBarIcon.logo)
                    Label("Disk ring", systemImage: "circle.dotted").tag(MenuBarIcon.diskRing)
                } label: {
                    Text("Menu bar icon")
                    Text("The ring fills as your disk does.")
                }
                .pickerStyle(.segmented)
            }
            Section {
                Picker(selection: $prefs.scanFrequency) {
                    Text("Every day").tag(ScanFrequency.daily)
                    Text("Every week").tag(ScanFrequency.weekly)
                    Text("Only when I ask").tag(ScanFrequency.manual)
                } label: {
                    Text("Scan in the background")
                    Text("A scan only reads. Nothing is removed until you confirm.")
                }
                .accessibilityIdentifier("settings.frequency")
                Picker("Appearance", selection: $prefs.appearance) {
                    Text("Match the system").tag(Appearance.system)
                    Text("Light").tag(Appearance.light)
                    Text("Dark").tag(Appearance.dark)
                }
                .onChange(of: prefs.appearance) { app.applyAppearance() }
                Picker(selection: $prefs.language) {
                    Text("Same as macOS").tag(AppLanguage.system)
                    Text(verbatim: "English").tag(AppLanguage.english)
                    Text(verbatim: "Português (Brasil)").tag(AppLanguage.portuguese)
                    Text(verbatim: "Español").tag(AppLanguage.spanish)
                } label: {
                    Text("Language")
                    Text("Changes right away. The menus in the menu bar follow the next time mobclean opens.")
                }
                .accessibilityIdentifier("settings.language")
            }
            Section("Updates") {
                UpdatesSection()
            }
            Section {
                Toggle(isOn: $prefs.shareUsageData) {
                    Text("Share usage data and crash reports")
                    Text("Counts, such as how many cleans you run, and what failed if the app crashes. We never send your files, your code, the names of your projects and branches, or your GitHub account.")
                }
                .accessibilityIdentifier("settings.usageData")
                let open = OpenLegalText(model: app.legal, openWindow: openWindow)
                HStack(spacing: 16) {
                    ForEach(LegalText.allCases) { text in
                        Button(text.title) { open(text) }.buttonStyle(.link)
                            .accessibilityIdentifier("settings.legal.\(text.rawValue)")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct UpdatesSection: View {
    @Environment(AppEnvironment.self) private var app
    @State private var automatic = false
    @State private var download = false

    var body: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        LabeledContent {
            Button("Check Now") { app.updates.check() }
                .disabled(!app.updates.canCheck)
        } label: {
            Text(verbatim: "mobclean \(version)") + Text(" (build \(build))").foregroundStyle(.secondary)
        }
        if let updater = app.updater?.updater {
            Toggle("Check for updates automatically", isOn: $automatic)
                .onChange(of: automatic) { updater.automaticallyChecksForUpdates = automatic }
            Toggle(isOn: $download) {
                Text("Download updates in the background")
                Text("It installs only when you restart mobclean, never during a scan or a clean.")
            }
            .onChange(of: download) { updater.automaticallyDownloadsUpdates = download }
            .onAppear {
                automatic = updater.automaticallyChecksForUpdates
                download = updater.automaticallyDownloadsUpdates
            }
        }
        Group {
            if let last = app.updates.lastCheck {
                Text("Last checked \(last.formatted(.relative(presentation: .named).locale(AppLocale.current))). Installed with Homebrew? `brew upgrade` works too.")
            } else {
                Text("Installed with Homebrew? `brew upgrade` works too.")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

struct ProjectsPane: View {
    @Environment(Preferences.self) private var prefs
    @Environment(OnboardingModel.self) private var onboarding
    @State private var editingPrefixes = false
    @State private var editingAlwaysKeep = false

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section("Project folders") {
                ForEach(prefs.projectFolders, id: \.self) { folder in
                    LabeledContent {
                        Button("Remove") { onboarding.removeFolder(folder) }.buttonStyle(.link)
                    } label: {
                        Text(folder)
                        if let s = onboarding.folders[folder] {
                            Text(s.exists ? "\(s.repositories) repositories" : "This folder doesn’t exist")
                        }
                    }
                }
                Button("Add Folder…") { pickFolders() }.buttonStyle(.link)
                    .accessibilityIdentifier("settings.addFolder")
            }
            Section("Branches") {
                Toggle(isOn: $prefs.findBranches) {
                    Text("Find finished branches")
                    Text("Only branches on this Mac. mobclean never deletes one on GitHub.")
                }
                .accessibilityIdentifier("settings.findBranches")
                Group {
                    Picker(selection: $prefs.branchIdleDays) {
                        Text("1 month").tag(30)
                        Text("3 months").tag(90)
                        Text("6 months").tag(180)
                        Text("Never").tag(0)
                    } label: {
                        Text("Suggest a branch with no PR after")
                        Text("Always for your review, never selected for you.")
                    }
                    .accessibilityIdentifier("settings.branchIdle")
                    LabeledContent {
                        Button("Edit…") { editingAlwaysKeep = true }.buttonStyle(.link)
                            .accessibilityIdentifier("settings.editAlwaysKeep")
                    } label: {
                        Text("Always keep")
                        Text(prefs.alwaysKeepBranches.isEmpty ? appString("Any branch you are on")
                             : appString("\(prefs.alwaysKeepBranches.joined(separator: ", ")), and any branch you are on"))
                            .accessibilityIdentifier("settings.alwaysKeep")
                    }
                }
                .disabled(!prefs.findBranches)
            }
            Section("Worktrees") {
                Toggle(isOn: $prefs.deleteMergedBranches) {
                    Text("Delete the branch of a merged worktree")
                    Text("Its commits are already in main.")
                }
                Picker(selection: $prefs.newWorktreeGraceDays) {
                    Text("1 day").tag(1)
                    Text("3 days").tag(3)
                    Text("1 week").tag(7)
                } label: {
                    Text("Leave a new worktree alone for")
                    Text("One with no commits yet may be a task just starting.")
                }
            }
            Section("Emulators and simulators") {
                LabeledContent {
                    HStack {
                        Button("Edit…") { editingPrefixes = true }.buttonStyle(.link)
                            .accessibilityIdentifier("settings.editPrefixes")
                        Toggle("", isOn: $prefs.tieDevicesToTasks).labelsHidden().toggleStyle(.switch)
                    }
                } label: {
                    Text("Tie emulators and simulators to tasks")
                    Text(prefs.devicePrefixes.isEmpty ? appString("No prefixes: names are matched to tasks")
                         : appString("Prefixes: \(prefs.devicePrefixes.joined(separator: ", "))"))
                }
                Picker(selection: $prefs.simulatorIdleDays) {
                    Text("2 weeks").tag(14)
                    Text("1 month").tag(30)
                    Text("3 months").tag(90)
                    Text("Never").tag(0)
                } label: {
                    Text("Suggest simulators unused for")
                    Text("Only ones not tied to a task. Always for your review.")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $editingPrefixes) {
            VStack(alignment: .trailing) {
                DevicePrefixesEditor()
                Button("Done") { editingPrefixes = false }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
            .frame(width: 560)
            .environment(onboarding)
        }
        .sheet(isPresented: $editingAlwaysKeep) { AlwaysKeepEditor(prefs: prefs) { editingAlwaysKeep = false } }
    }

    private func pickFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { Task { await onboarding.addFolder(url.path) } }
    }
}

/// The branches never suggested, by name or pattern.
struct AlwaysKeepEditor: View {
    let prefs: Preferences
    let done: () -> Void
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Always keep these branches").font(.headline)
                Text("A name, or a pattern: * stands for any text, so release/* keeps every release branch. It applies from the next scan.")
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                if prefs.alwaysKeepBranches.isEmpty {
                    Text("None. The default branch and any branch you are on are still kept.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                ForEach(prefs.alwaysKeepBranches, id: \.self) { p in
                    HStack {
                        Text(p).font(.system(.body, design: .monospaced)).lineLimit(1)
                        Spacer()
                        Button("Remove") { prefs.removeAlwaysKeep(p) }.buttonStyle(.link)
                            .accessibilityIdentifier("alwaysKeep.remove.\(p)")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    if p != prefs.alwaysKeepBranches.last { Divider() }
                }
            }
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
            HStack {
                TextField(text: $draft, prompt: Text(verbatim: "hotfix/*")) { Text("Branch name or pattern") }
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                    .accessibilityIdentifier("alwaysKeep.field")
                Button("Add", action: add).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || issue != nil)
                    .accessibilityIdentifier("alwaysKeep.add")
            }
            if let issue {
                Text(issue == .hasSpaces ? "A branch’s name has no spaces." : "It is already in the list.")
                    .font(.caption).foregroundStyle(.orange)
                    .accessibilityIdentifier("alwaysKeep.issue")
            }
            HStack {
                Button("Restore Defaults") { prefs.alwaysKeepBranches = Preferences.defaultAlwaysKeep }.buttonStyle(.link)
                    .disabled(prefs.alwaysKeepBranches == Preferences.defaultAlwaysKeep)
                Spacer()
                Button("Done") { add(); done() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                    .disabled(issue != nil)
                    .accessibilityIdentifier("alwaysKeep.done")
            }
        }
        .padding(20)
        .frame(width: 460)
        .containerID("alwaysKeep.editor")
    }

    private var issue: Preferences.AlwaysKeepIssue? { prefs.alwaysKeepIssue(draft) }

    private func add() {
        if prefs.addAlwaysKeep(draft) { draft = "" }
    }
}

private struct GitHubPane: View {
    @Environment(Preferences.self) private var prefs
    @Environment(OnboardingModel.self) private var onboarding

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section {
                HStack(spacing: 12) {
                    Text(connected ? "CONNECTED" : "NOT CONNECTED").font(.caption2.weight(.bold))
                        .accessibilityIdentifier(connected ? "settings.github.connected" : "settings.github.notConnected")
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background((connected ? Color.green : .secondary).opacity(0.15), in: .rect(cornerRadius: 8))
                        .foregroundStyle(connected ? Color.green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        status.fontWeight(.semibold)
                    }
                }
                .containerID("settings.githubStatus")
            }
            Section {
                GitHubChooser()
                LabeledContent {
                    TextField("", value: Binding(get: { prefs.pullRequestLimit },
                                                 set: { prefs.pullRequestLimit = Preferences.clampedPRLimit($0) }),
                              format: .number).frame(width: 80)
                        .multilineTextAlignment(.trailing)
                } label: {
                    Text("Pull requests to look at, per repository")
                    Text("The most recent ones; older worktrees fall back to git.")
                }
            }
            Text("Without GitHub, a squash-merged worktree can’t be told from unmerged work, so it shows as Review and you decide.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var connected: Bool {
        switch prefs.gitHub {
        case .cli: onboarding.gitHubStatus?.signedIn == true
        case .browser: onboarding.signIn == .signedIn
        case .none: false
        }
    }

    private var status: Text {
        switch prefs.gitHub {
        case .cli: Text("Using the GitHub CLI you are signed in to")
        case .browser: Text("Using your GitHub sign-in, kept in the Keychain")
        case .none: Text("Git only: squash-merged worktrees wait for your review")
        }
    }
}

private struct NotificationsPane: View {
    @Environment(Preferences.self) private var prefs
    @State private var status: NotificationStatus?

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section {
                NotificationPermission(status: $status)
            }
            Section {
                Toggle("Warn me when free space runs low", isOn: $prefs.warnLowSpace)
                    .accessibilityIdentifier("settings.lowSpace")
                LabeledContent("Below") {
                    HStack {
                        Slider(value: $prefs.lowSpaceThreshold, in: 0.05...0.30, step: 0.01).frame(width: 180)
                        Text("\(Int((prefs.lowSpaceThreshold * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                }
                .disabled(!prefs.warnLowSpace)
                Toggle(isOn: $prefs.notifyFoundSpace) {
                    Text("Tell me when a scan finds space to free")
                    Text("Only for 5 GB or more of safe items.")
                }
                NotifyAgentsToggle()
            }
        }
        .formStyle(.grouped)
        .tracksNotifications($status)
    }
}

/// What macOS says about mobclean's notifications, and the way to change it. Its pane
/// keeps the status (`tracksNotifications`): a view that isn't there can't ask for it.
struct NotificationPermission: View {
    @Environment(\.notifications) private var notifications
    @Environment(\.openURL) private var openURL
    @Binding var status: NotificationStatus?

    var body: some View {
        LabeledContent {
            if status == .notDetermined {
                Button("Allow…") {
                    Task { status = await notifications.request() }
                }
                .accessibilityIdentifier("settings.allowNotifications")
            } else {
                Button("Open Settings") { openURL(SystemNotifications.settingsURL) }
            }
        } label: {
            switch status {
            case .authorized: Text("Notifications are on in System Settings.")
            case .denied: Text("Notifications are off in System Settings.")
            default: Text("mobclean hasn’t asked for notifications yet.")
            }
        }
        .containerID("settings.notificationPermission")
    }
}

private struct TracksNotifications: ViewModifier {
    @Environment(\.notifications) private var notifications
    @Binding var status: NotificationStatus?

    func body(content: Content) -> some View {
        content
            .task { status = await notifications.status() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                // Back from System Settings: the status may have changed.
                Task { status = await notifications.status() }
            }
    }
}

extension View {
    func tracksNotifications(_ status: Binding<NotificationStatus?>) -> some View { modifier(TracksNotifications(status: status)) }
}

/// In Notifications, and in Agents.
struct NotifyAgentsToggle: View {
    @Environment(Preferences.self) private var prefs

    var body: some View {
        @Bindable var prefs = prefs
        Toggle(isOn: $prefs.notifyAgentRequests) {
            Text("Notify me when an agent is waiting")
            Text("A request expires after \(Int(AgentRequests.lifetime / 60)) minutes, and nothing is removed.")
        }
        .accessibilityIdentifier("settings.notifyAgents")
    }
}

private struct AdvancedPane: View {
    @Environment(Preferences.self) private var prefs
    @Environment(OnboardingModel.self) private var onboarding
    @Environment(AppModel.self) private var model
    @Environment(AppEnvironment.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var cliVersion: String?
    @State private var exportError: String?

    var body: some View {
        @Bindable var prefs = prefs
        Form {
            Section {
                Toggle(isOn: $prefs.findGradleProjectsWithSpotlight) {
                    Text("Find Gradle projects with Spotlight")
                    Text("So a Gradle version a project still uses is never removed. Off: only your project folders count.")
                }
                LabeledContent {
                    Group {
                        if cliVersion == nil {
                            Text("NOT FOUND").foregroundStyle(.red)
                        } else if isBuiltIn {
                            Text("BUILT IN").foregroundStyle(.green)
                        } else {
                            Text("ON YOUR MAC").foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2.weight(.bold))
                } label: {
                    Text("Scanner")
                    Text(cliVersion.map { appString("Version \($0).") } ?? appString("Not found."))
                }
                .accessibilityIdentifier("settings.scanner")
                LabeledContent {
                    Toggle("", isOn: Binding(get: { onboarding.terminalIsOn },
                                             set: { on in Task { await onboarding.setTerminalCommand(on) } }))
                        .labelsHidden().toggleStyle(.switch)
                        .disabled(!onboarding.terminalCanChange)
                } label: {
                    Text("The ") + Text(verbatim: "mobclean").font(.system(.body, design: .monospaced)) + Text(" command in Terminal")
                    switch onboarding.terminal {
                    case .linked(let path): Text("For scripts and AI agents. \(path) points to the copy in this app.")
                    case .stale(let path): Text("\(path) points to a copy of mobclean that moved. Turn this on to fix it.")
                    case .other(let path): Text("\(path) is another mobclean; it’s left as it is.")
                    case .unavailable: Text("This build has no mobclean inside it.")
                    default: Text("For scripts and AI agents.")
                    }
                }
                LabeledContent {
                    Button("Show…") {
                        model.section = .history
                        openWindow(id: WindowID.main)
                    }
                } label: {
                    Text("Backed-up work")
                    Text("\(model.backedUpWorktrees) worktrees saved under refs/mobclean before removal.")
                }
            }
            Section {
                if prefs.ignoredProblems.isEmpty {
                    Text("No problems are ignored.").foregroundStyle(.secondary)
                }
                ForEach(prefs.ignoredProblems, id: \.ignoreKey) { problem in
                    LabeledContent {
                        Button("Stop Ignoring") { model.stopIgnoring(problem) }
                            .accessibilityIdentifier("settings.stopIgnoring.\(problem.ignoreKey)")
                    } label: {
                        problem.title
                        if let path = problem.path {
                            Text(path).font(.system(.caption, design: .monospaced))
                        }
                    }
                }
            } header: {
                Text("Ignored Problems")
            } footer: {
                Text("Ignoring only hides a problem: what the scan decides doesn’t change.")
            }
            .containerID("settings.ignoredProblems")
            HStack {
                Button("Show Onboarding Again") {
                    app.showOnboardingAgain()
                    openWindow(id: WindowID.main)
                }
                .accessibilityIdentifier("settings.onboardingAgain")
                Button("Export Scan Log…") { exportLog() }
                    .disabled(model.report == nil && lastFailureLog.isEmpty)
            }
        }
        .formStyle(.grouped)
        .alert("The scan log couldn’t be saved", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") {}
        } message: {
            Text(exportError ?? "")
        }
        .task {
            cliVersion = await model.scanner.cliVersion()
        }
    }

    /// The CLI the scanner runs is the copy inside the app.
    private var isBuiltIn: Bool {
        guard let bundled = CLILocator.bundledPath else { return false }
        return CLILocator().locate()?.path == bundled
    }

    private var lastFailureLog: String {
        if case .failed(_, let log) = model.scanState { return log }
        return ""
    }

    private func exportLog() {
        var text = lastFailureLog.isEmpty ? (model.report?.log ?? "") : lastFailureLog
        if let problems = model.report?.problems, !problems.isEmpty {
            // Every problem, ignored ones too: the log is for finding out what went wrong.
            text += "\n\nProblems:\n" + problems.map { "\($0.code): \($0.message)" + (model.isIgnored($0) ? " (ignored)" : "") }
                .joined(separator: "\n")
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mobclean-scan.log"
        panel.allowedContentTypes = [.plainText, .log]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportError = error.localizedDescription
        }
    }
}
