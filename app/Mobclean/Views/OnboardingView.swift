import AppKit
import MobcleanKit
import SwiftUI

/// The first launch: five steps, every one but the first optional to change later.
struct OnboardingView: View {
    @Environment(OnboardingModel.self) private var onboarding
    let onFinish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                StepDots(current: onboarding.step.rawValue, count: OnboardingModel.Step.allCases.count)
            }
            Group {
                switch onboarding.step {
                case .welcome: WelcomeStep()
                case .folders: FoldersStep()
                case .gitHub: GitHubStep()
                case .permissions: PermissionsStep()
                case .menuBar: MenuBarStep()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 24)
            Divider()
            HStack(spacing: 10) {
                Label("You can change all of this later in Settings (⌘,)", systemImage: "gearshape")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if onboarding.canSkip {
                    Button("Skip") { onboarding.next() }.buttonStyle(.link)
                        .accessibilityIdentifier("onboarding.skip")
                }
                if onboarding.canGoBack {
                    Button("Back") { onboarding.back() }.buttonStyle(.glass)
                        .accessibilityIdentifier("onboarding.back")
                }
                Button {
                    if onboarding.isLast { onboarding.finish(); onFinish() } else { onboarding.next() }
                } label: {
                    Text(nextTitle)
                }
                .buttonStyle(.glassProminent)
                // No default shortcut: Return in the prefix field adds the prefix.
                .accessibilityIdentifier("onboarding.next")
            }
            .controlSize(.large)
            .padding(.top, 16)
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
        .frame(minWidth: 720, minHeight: 600)
        .task { await onboarding.load() }
    }

    private var nextTitle: LocalizedStringKey {
        switch onboarding.step {
        case .welcome: "Get Started"
        case .menuBar: "Start First Scan"
        default: "Continue"
        }
    }
}

private struct StepDots: View {
    let current: Int
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(i <= current ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: i == current ? 22 : 6, height: 6)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Step \(current + 1) of \(count)"))
    }
}

private struct WelcomeStep: View {
    @Environment(OnboardingModel.self) private var onboarding

    var body: some View {
        @Bindable var prefs = onboarding.preferences
        VStack(spacing: 12) {
            AppMark(size: 60)
            Text("Welcome to mobclean").font(.largeTitle.bold())
            Text("It finds what coding agents and mobile toolchains leave on your Mac: finished worktrees, task emulators and simulators, old Xcode and Gradle versions. It tells you why each one can go.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 480)
            HStack(spacing: 12) {
                Promise(title: "Nothing goes on its own", text: "You confirm every clean.")
                Promise(title: "Work is never lost", text: "Unsaved changes are backed up first.")
                Promise(title: "Real sizes", text: "APFS clones counted once.")
            }
            .frame(maxWidth: 620)
            .padding(.top, 10)
            Picker(selection: $prefs.language) {
                Text("Same as macOS").tag(AppLanguage.system)
                Text(verbatim: "English").tag(AppLanguage.english)
                Text(verbatim: "Português (Brasil)").tag(AppLanguage.portuguese)
                Text(verbatim: "Español").tag(AppLanguage.spanish)
            } label: {
                Label("Language", systemImage: "globe")
            }
            .fixedSize()
            .padding(.top, 10)
            .accessibilityIdentifier("onboarding.language")
            SharingChoice(prefs: prefs).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .containerID("onboarding.welcome")
    }

    private struct Promise: View {
        let title: LocalizedStringKey
        let text: LocalizedStringKey

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        }
    }
}

/// What the switch that shares usage data and crash reports says, here and in Settings. Change it
/// together with the privacy policy.
enum SharingText {
    static var title: LocalizedStringKey { "Share usage data and crash reports" }
    static var detail: LocalizedStringKey { "Counts, such as how many cleans you run, and technical details if the app crashes. We never send your files, your code or your GitHub account, and don't collect the names of your projects and branches." }
}

/// Whether usage data and crash reports are shared, on until the user says otherwise, and the
/// texts that going on accepts. Nothing is sent before onboarding ends.
struct SharingChoice: View {
    @Bindable var prefs: Preferences
    @Environment(LegalModel.self) private var legal
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let open = OpenLegalText(model: legal, openWindow: openWindow)
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(SharingText.title).fontWeight(.semibold)
                    Text(SharingText.detail)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle(SharingText.title, isOn: $prefs.shareUsageData)
                    .toggleStyle(.switch).labelsHidden()
                    .accessibilityIdentifier("onboarding.usageData")
            }
            .padding(14)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
            HStack(spacing: 10) {
                Text("By continuing, you accept:").foregroundStyle(.secondary)
                    .accessibilityIdentifier("onboarding.agreement")
                ForEach([LegalText.terms, .privacy]) { text in
                    Button(text.title) { open(text) }.buttonStyle(.link)
                        .accessibilityIdentifier("onboarding.legal.\(text.rawValue)")
                }
            }
            .font(.caption)
        }
        .frame(maxWidth: 620)
    }
}

/// Project folders, and device prefixes as chips behind a switch.
struct FoldersStep: View {
    @Environment(OnboardingModel.self) private var onboarding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Where do you code?").font(.title2.bold())
            Text("mobclean checks the git worktrees in these folders. Optional: without them it still cleans simulators, emulators, Xcode, Gradle and Android Studio.")
                .foregroundStyle(.secondary).padding(.top, 6).padding(.bottom, 18)
            ProjectFoldersEditor()
            DevicePrefixesEditor().padding(.top, 22)
        }
        .containerID("onboarding.folders")
    }
}

struct ProjectFoldersEditor: View {
    @Environment(OnboardingModel.self) private var onboarding

    var body: some View {
        let folders = onboarding.preferences.projectFolders
        VStack(alignment: .leading, spacing: 12) {
            if !folders.isEmpty {
                VStack(spacing: 0) {
                    ForEach(folders, id: \.self) { folder in
                        HStack(spacing: 12) {
                            Image(systemName: "folder").foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder).fontWeight(.semibold)
                                if let s = onboarding.folders[folder] {
                                    Text(s.exists ? "Found \(s.repositories) git repositories" : "This folder doesn’t exist")
                                        .font(.caption).foregroundStyle(s.exists ? Color.secondary : Color.red)
                                }
                            }
                            Spacer()
                            Button("Remove") { onboarding.removeFolder(folder) }
                                .buttonStyle(.link)
                                .accessibilityIdentifier("folder.remove.\(folder)")
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        if folder != folders.last { Divider() }
                    }
                }
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
            }
            Button("Add Folder…") { pickFolder() }
                .buttonStyle(.glass)
                .accessibilityIdentifier("folder.add")
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = appString("Add")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            Task { await onboarding.addFolder(url.path) }
        }
    }
}

struct DevicePrefixesEditor: View {
    @Environment(OnboardingModel.self) private var onboarding

    var body: some View {
        @Bindable var prefs = onboarding.preferences
        @Bindable var model = onboarding
        VStack(alignment: .leading, spacing: 12) {
            SwitchRow(isOn: $prefs.tieDevicesToTasks, id: "prefixes.tie") {
                Text("Tie emulators and simulators to tasks").fontWeight(.semibold)
                Text("A device named after a task goes when that task’s PR merges.").font(.caption).foregroundStyle(.secondary)
            }
            if prefs.tieDevicesToTasks {
                HStack(spacing: 8) {
                    Text("Named with").font(.caption).foregroundStyle(.secondary)
                    ForEach(prefs.devicePrefixes, id: \.self) { p in
                        HStack(spacing: 4) {
                            Text(p).font(.system(.caption, design: .monospaced))
                            Button { prefs.removePrefix(p) } label: { Image(systemName: "xmark").font(.caption2) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("Remove prefix \(p)"))
                        }
                        .padding(.leading, 10).padding(.trailing, 6).frame(height: 26)
                        .background(Color.accentColor.opacity(0.14), in: .capsule)
                        .containerID("prefix.\(p)")
                    }
                    TextField(text: $model.prefixDraft, prompt: Text(verbatim: "MyApp_")) {
                        Text("New device name prefix")
                    }
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 120)
                    .onSubmit { onboarding.addPrefix() }
                    .accessibilityIdentifier("prefixes.field")
                    Button("Add") { onboarding.addPrefix() }
                        .accessibilityIdentifier("prefixes.add")
                }
                Text(prefs.devicePrefixes.isEmpty
                     ? "No prefix: mobclean matches device names to task names on its own."
                     : "Only devices named <prefix><task> count as task devices; the rest are left alone.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Off: task emulators and simulators are left alone. Simulators unused for a month still show up for your review.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
    }
}

/// A switch at the trailing edge, its text at the leading one, as in system forms.
struct SwitchRow<Label: View>: View {
    @Binding var isOn: Bool
    var id: String?
    @ViewBuilder let label: Label

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) { label }
            Spacer()
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden()
                .accessibilityIdentifier(id ?? "")
        }
    }
}

private struct GitHubStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            (Text("Connect GitHub? ") + Text("Optional").font(.callout).foregroundStyle(.secondary)).font(.title2.bold())
            Text("A squash-merged pull request leaves no trace in git. With GitHub, mobclean sees the merge and lets the worktree go; without it, those worktrees wait for your review.")
                .foregroundStyle(.secondary).padding(.top, 6).padding(.bottom, 18)
            GitHubChooser()
        }
        .containerID("onboarding.github")
    }
}

/// The three ways to reach GitHub, and the browser sign-in's code.
struct GitHubChooser: View {
    @Environment(OnboardingModel.self) private var onboarding
    @Environment(\.openURL) private var openURL

    var body: some View {
        let prefs = onboarding.preferences
        let gh = onboarding.gitHubStatus
        VStack(alignment: .leading, spacing: 10) {
            Option(mode: .cli, title: "Use the GitHub CLI you are signed in to",
                   text: gh?.signedIn == true
                       ? Text("Found gh signed in\(gh?.account.map { " as \($0)" } ?? ""). mobclean runs it to read your pull requests; no token is copied.")
                       : Text("gh isn’t signed in. Run gh auth login in Terminal, then come back."),
                   tag: gh?.signedIn == true ? "SIGNED IN" : "NOT SIGNED IN", ok: gh?.signedIn == true)
                .disabled(gh?.signedIn != true)
            Option(mode: .browser, title: "Sign in with GitHub",
                   text: Text("Opens github.com with a one-time code. Read-only access to pull requests, stored in your Keychain."),
                   tag: onboarding.signIn == .signedIn ? "SIGNED IN" : "BROWSER", ok: onboarding.signIn == .signedIn)
                .disabled(!onboarding.browserSignInAvailable && onboarding.signIn != .signedIn)
            Option(mode: .none, title: "Don’t use GitHub",
                   text: Text("Worktrees are judged by git alone. Squash-merged ones show as Review, so you decide."),
                   tag: "GIT ONLY", ok: false)
            if prefs.gitHub == .browser || onboarding.signIn != .idle {
                signInBox
            }
        }
    }

    @ViewBuilder private var signInBox: some View {
        HStack(spacing: 16) {
            switch onboarding.signIn {
            case .idle:
                Text("mobclean asks only to read pull requests, and keeps the token in your Keychain.").foregroundStyle(.secondary)
                Spacer()
                Button { onboarding.startSignIn() } label: { GitHubLabel(title: "Sign In…") }.buttonStyle(.glassProminent)
                    .accessibilityIdentifier("github.signIn")
            case .starting:
                ProgressView().controlSize(.small)
                Text("Asking GitHub for a code…").foregroundStyle(.secondary)
            case .waiting(let code):
                Text(code.userCode).font(.system(.title2, design: .monospaced).bold()).textSelection(.enabled)
                    .accessibilityIdentifier("github.code")
                Text("Enter this code on github.com. mobclean asks only to read pull requests, and keeps the token in your Keychain.")
                    .foregroundStyle(.secondary)
                Button { openURL(code.verificationURI) } label: { GitHubLabel(title: "Open GitHub") }.buttonStyle(.glassProminent)
            case .signedIn:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Signed in. The token is in your Keychain.").accessibilityIdentifier("github.signedIn")
                Spacer()
                Button("Sign Out") { onboarding.signOut() }.buttonStyle(.glass)
            case .failed(let message):
                Image(systemName: "xmark.circle").foregroundStyle(.red)
                Text(message).foregroundStyle(.secondary)
                Spacer()
                Button("Try Again") { onboarding.startSignIn() }.buttonStyle(.glass)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
    }

    private struct Option: View {
        @Environment(OnboardingModel.self) private var onboarding
        @Environment(\.isEnabled) private var isEnabled
        let mode: GitHubMode
        let title: LocalizedStringKey
        let text: Text
        let tag: LocalizedStringKey
        let ok: Bool

        var body: some View {
            let on = onboarding.preferences.gitHub == mode
            Button {
                onboarding.preferences.gitHub = mode
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: on ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(on ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).fontWeight(.semibold)
                        text.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(tag).font(.caption2.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(ok ? Color.green.opacity(0.15) : Color.secondary.opacity(0.15), in: .rect(cornerRadius: 8))
                        .foregroundStyle(ok ? Color.green : .secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(on ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.08), in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(on ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(.rect)
                .opacity(isEnabled ? 1 : 0.5)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? [.isSelected] : [])
            .accessibilityIdentifier("github.\(mode.rawValue)")
        }
    }
}

private struct PermissionsStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Permissions and tools").font(.title2.bold())
            Text("mobclean asks for nothing it doesn’t use. You can change these later in System Settings.")
                .foregroundStyle(.secondary).padding(.top, 6).padding(.bottom, 18)
            PermissionsList()
        }
        .containerID("onboarding.permissions")
    }
}

struct PermissionsList: View {
    @Environment(OnboardingModel.self) private var onboarding
    @Environment(\.notifications) private var authorizer
    @Environment(\.openURL) private var openURL
    @State private var notifications: NotificationStatus?

    var body: some View {
        @Bindable var prefs = onboarding.preferences
        let tools = onboarding.tools
        VStack(spacing: 0) {
            row(title: Text("Notifications"), detail: Text("To warn you when free space runs low.")) {
                switch notifications {
                case .authorized: Badge(text: "ALLOWED", ok: true)
                case .denied: Button("Open Settings") { openURL(SystemNotifications.settingsURL) }
                default:
                    Button("Allow…") {
                        Task { notifications = await authorizer.request() }
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            Divider()
            row(title: Text("Full Disk Access") + Text(" · optional").foregroundStyle(.secondary).fontWeight(.regular),
                detail: onboarding.needsFullDiskAccess
                    ? Text("Some of your project folders are in Documents, Desktop or iCloud Drive, which macOS protects.")
                    : Text("Only for projects in Documents, Desktop or iCloud Drive. Yours aren’t there, so it isn’t needed.")) {
                Button("Open Settings") {
                    openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                .buttonStyle(.glass)
            }
            Divider()
            row(title: Text("Xcode command line tools"),
                detail: Text("For simulators, runtimes and DerivedData") + Text(tools?.xcode.map { " · \($0)" } ?? "")) {
                Badge(text: tools?.xcode != nil ? "FOUND" : "NOT FOUND", ok: tools?.xcode != nil)
            }
            Divider()
            row(title: Text("Android SDK"),
                detail: Text("For emulators and system images") + Text(tools?.androidSDK.map { " · \($0)" } ?? "")) {
                Badge(text: tools?.androidSDK != nil ? "FOUND" : "NOT FOUND", ok: tools?.androidSDK != nil)
            }
            Divider()
            row(title: Text("Spotlight"), detail: Text("Finds every Gradle project, so no version in use is removed.")) {
                Badge(text: tools?.spotlight == false ? "OFF" : "ON", ok: tools?.spotlight != false)
            }
            Divider()
            row(title: Text("The ") + Text(verbatim: "mobclean").font(.system(.body, design: .monospaced)) + Text(" command in Terminal")
                    + Text(" · optional").foregroundStyle(.secondary).fontWeight(.regular),
                detail: terminalDetail) {
                Toggle("", isOn: Binding(get: { onboarding.terminalIsOn },
                                         set: { on in Task { await onboarding.setTerminalCommand(on) } }))
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(!onboarding.terminalCanChange)
                    .accessibilityIdentifier("permissions.terminal")
            }
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        .task { notifications = await authorizer.status() }
    }

    private var terminalDetail: Text {
        if let error = onboarding.terminalError { return Text(error).foregroundStyle(.red) }
        switch onboarding.terminal {
        case .linked(let path) where onboarding.terminalLinkedByOther:
            return Text("Linked at \(path) by Homebrew. It’s the copy inside this app, so it updates with it.")
        case .linked(let path): return Text("Linked at \(path). It’s the copy inside this app, so it updates with it.")
        case .stale(let path): return Text("\(path) points to a copy of mobclean that moved. Turn this on to fix it.")
        case .other(let path): return Text("\(path) is another mobclean, from Homebrew or go install; it’s left as it is.")
        case .unavailable: return Text("This build has no mobclean inside it.")
        default: return Text("For scripts and AI agents. It’s the copy inside this app, so it updates with it.")
        }
    }

    private func row(title: Text, detail: Text, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                title.fontWeight(.semibold)
                detail.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private struct Badge: View {
        let text: LocalizedStringKey
        let ok: Bool

        var body: some View {
            Text(text).font(.caption2.weight(.bold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background((ok ? Color.green : .orange).opacity(0.15), in: .rect(cornerRadius: 8))
                .foregroundStyle(ok ? Color.green : .orange)
        }
    }
}

private struct MenuBarStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Keep it in reach").font(.title2.bold())
            Text("mobclean lives in the menu bar and scans in the background. It never cleans on its own.")
                .foregroundStyle(.secondary).padding(.top, 6).padding(.bottom, 18)
            MenuBarOptions()
        }
        .containerID("onboarding.menuBar")
    }
}

struct MenuBarOptions: View {
    @Environment(OnboardingModel.self) private var onboarding

    var body: some View {
        @Bindable var prefs = onboarding.preferences
        VStack(spacing: 0) {
            SwitchRow(isOn: $prefs.showInMenuBar, id: "options.menuBar") { Text("Show in the menu bar").fontWeight(.semibold) }
                .padding(14)
            Divider()
            SwitchRow(isOn: $prefs.openAtLogin, id: "options.login") { Text("Open at login").fontWeight(.semibold) }
                .padding(14)
            Divider()
            SwitchRow(isOn: $prefs.scanDaily, id: "options.daily") {
                Text("Scan every day").fontWeight(.semibold)
                Text("A scan reads only; it removes nothing.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            Divider()
            SwitchRow(isOn: $prefs.warnLowSpace, id: "options.lowSpace") {
                Text("Warn me below \(Int(prefs.lowSpaceThreshold * 100))% free space").fontWeight(.semibold)
                Text("Needs notifications.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
    }
}
