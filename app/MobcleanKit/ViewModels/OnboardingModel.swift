import Foundation
import Observation

/// The onboarding's five steps and what they found on this Mac.
@MainActor
@Observable
public final class OnboardingModel {
    public enum Step: Int, CaseIterable, Sendable {
        case welcome, folders, gitHub, permissions, menuBar
    }

    public enum SignIn: Hashable, Sendable {
        case idle
        case starting
        /// Waiting for the user to enter the code on github.com.
        case waiting(DeviceCode)
        case signedIn
        case failed(String)
    }

    public let preferences: Preferences
    @ObservationIgnored public var usage: UsageTracker?
    private let scanner: any ScannerClient
    private let deviceFlow: GitHubDeviceFlow?
    private let tokens: any TokenStore

    public private(set) var step: Step = .welcome
    public private(set) var folders: [String: FolderSummary] = [:]
    public private(set) var gitHubStatus: GitHubStatus?
    public private(set) var tools: ToolsStatus?
    public private(set) var signIn: SignIn = .idle
    public private(set) var terminal: TerminalCommandStatus?
    /// Why linking the Terminal command failed, if it did.
    public private(set) var terminalError: String?
    public var prefixDraft = ""
    private var signInTask: Task<Void, Never>?
    /// Which sign-in attempt is current: an older one's result is dropped.
    private var signInAttempt = 0

    public init(preferences: Preferences, scanner: any ScannerClient, deviceFlow: GitHubDeviceFlow?, tokens: any TokenStore) {
        self.preferences = preferences
        self.scanner = scanner
        self.deviceFlow = deviceFlow
        self.tokens = tokens
        if tokens.read() != nil { signIn = .signedIn }
    }

    public var canGoBack: Bool { step != .welcome }
    /// Folders and GitHub are optional: they can be skipped.
    public var canSkip: Bool { step == .folders || step == .gitHub }
    public var isLast: Bool { step == .menuBar }

    /// Back to the first step, to go through it again.
    public func restart() { step = .welcome }

    public func next() {
        if let s = Step(rawValue: step.rawValue + 1) { step = s }
    }

    public func back() {
        if let s = Step(rawValue: step.rawValue - 1) { step = s }
    }

    /// Reads what the steps show: the folders' repositories, gh, the tools. The probes
    /// run side by side.
    public func load() async {
        // Why: onboarding and Settings share this model, and only one load may be the first.
        let firstLoad = !loadedOnce
        loadedOnce = true
        async let gh = scanner.gitHubStatus()
        async let tools = scanner.tools()
        async let terminal: Void = loadTerminal()
        if preferences.projectFolders.isEmpty && !preferences.onboarded && firstLoad {
            // Start from the usual project folders that exist. Only the first time: once
            // the user removed them, none means none.
            for dir in ScanOptions.usualProjectFolders.map({ "~/" + $0 }) {
                let summary = await scanner.inspect(folder: dir)
                if summary.exists, summary.repositories > 0 {
                    preferences.addFolder(dir)
                    folders[dir] = summary
                }
            }
        }
        for dir in preferences.projectFolders where folders[dir] == nil {
            folders[dir] = await scanner.inspect(folder: dir)
        }
        gitHubStatus = await gh
        // Only onboarding picks a mode for the user; afterwards a gh hiccup changes nothing.
        if !preferences.onboarded, gitHubStatus?.signedIn != true, preferences.gitHub == .cli {
            preferences.gitHub = signIn == .signedIn ? .browser : .none
        }
        self.tools = await tools
        await terminal
    }

    /// Reads the command's status, and during onboarding links it by default, once.
    private func loadTerminal() async {
        let changes = terminalChanges
        await forgetReplacedLink()
        if !preferences.onboarded, !preferences.terminalCommandDecided {
            // Before the try, so it is the only one, and another load doesn't start its own.
            preferences.terminalCommandDecided = true
            if let link = await scanner.linkTerminalCommandByDefault() {
                if changes != terminalChanges, !terminalWanted {
                    // Turned off by the user while it was being linked.
                    _ = try? await scanner.setTerminalCommand(false, ownedLink: link)
                } else {
                    await own(link)
                    preferences.terminalCommand = true
                }
            }
        }
        let status = await scanner.terminalCommand()
        // Why: the switch may have been used during the read, and what it set is newer.
        if changes == terminalChanges { terminal = status }
    }

    /// How many times the switch was used, and what it was last set to.
    private var terminalChanges = 0
    private var terminalWanted = false

    private func own(_ link: String) async {
        preferences.terminalLink = link
        preferences.terminalLinkMark = await scanner.terminalLinkMark(link)
    }

    /// Homebrew's cask replaces the app's link with its own at the same path. From then on
    /// it isn't the app's to remove.
    private func forgetReplacedLink() async {
        guard let link = preferences.terminalLink, let mark = preferences.terminalLinkMark else { return }
        let now = await scanner.terminalLinkMark(link)
        guard now != mark, preferences.terminalLinkMark == mark else { return }
        preferences.terminalLink = nil
        preferences.terminalLinkMark = nil
    }

    private var loadedOnce = false

    /// Whether `mobclean` in Terminal runs this app's CLI now: what the toggle shows.
    public var terminalIsOn: Bool { terminal?.isLinked == true }

    /// Whether the switch can change anything: not before the status is known, nor with
    /// another mobclean or Homebrew's link in place.
    public var terminalCanChange: Bool {
        switch terminal {
        case nil, .unavailable, .other: false
        case .linked: !terminalLinkedByOther
        case .off, .stale: true
        }
    }

    /// A link Homebrew's cask made: the app leaves it alone, so the toggle can't turn it off.
    public var terminalLinkedByOther: Bool {
        if case .linked(let link) = terminal { return link != preferences.terminalLink }
        return false
    }

    /// Links or unlinks `mobclean` in Terminal, and keeps the choice. Only the link the
    /// app made is ever removed.
    public func setTerminalCommand(_ on: Bool) async {
        terminalChanges += 1
        terminalWanted = on
        preferences.terminalCommandDecided = true
        await forgetReplacedLink()
        // A link already there before the switch was used isn't one it made.
        let wasLinked = await scanner.terminalCommand().isLinked
        do {
            terminal = try await scanner.setTerminalCommand(on, ownedLink: preferences.terminalLink)
            terminalError = nil
            if on, !wasLinked, case .linked(let link) = terminal { await own(link) }
            if !on, terminal?.isLinked != true {
                preferences.terminalLink = nil
                preferences.terminalLinkMark = nil
            }
            preferences.terminalCommand = terminalIsOn
        } catch {
            terminalError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            preferences.terminalCommand = terminalIsOn
        }
    }

    public func addFolder(_ path: String) async {
        guard preferences.addFolder(path) else { return }
        let key = preferences.projectFolders.last!
        folders[key] = await scanner.inspect(folder: key)
    }

    public func removeFolder(_ path: String) {
        preferences.removeFolder(path)
        folders[path] = nil
    }

    public func addPrefix() {
        if preferences.addPrefix(prefixDraft) { prefixDraft = "" }
    }

    /// Full Disk Access matters only for folders macOS protects.
    public var needsFullDiskAccess: Bool {
        preferences.projectFolders.contains { f in
            ["~/Documents", "~/Desktop", "~/Downloads", "~/Library/Mobile Documents"].contains { f == $0 || f.hasPrefix($0 + "/") }
        }
    }

    public var browserSignInAvailable: Bool { deviceFlow != nil }

    /// Starts signing in with GitHub in the browser: a code to enter on github.com.
    public func startSignIn() {
        guard let flow = deviceFlow else {
            signIn = .failed(GitHubSignInError.notConfigured.errorDescription!)
            return
        }
        signInTask?.cancel()
        signInAttempt += 1
        let attempt = signInAttempt
        signIn = .starting
        signInTask = Task {
            do {
                let code = try await flow.start()
                guard attempt == signInAttempt, !Task.isCancelled else { return }
                signIn = .waiting(code)
                let token = try await flow.token(for: code)
                guard attempt == signInAttempt, !Task.isCancelled else { return }
                try tokens.save(token)
                signIn = .signedIn
                // The user may have picked another way meanwhile; that choice stands.
            } catch {
                // A cancelled attempt, or one a newer attempt replaced, says nothing.
                guard attempt == signInAttempt, !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
                signIn = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    public func waitForSignIn() async { await signInTask?.value }

    public func cancelSignIn() {
        signInAttempt += 1
        signInTask?.cancel()
        signIn = .idle
    }

    /// Forgets the browser token.
    public func signOut() {
        tokens.delete()
        signIn = .idle
        if preferences.gitHub == .browser { preferences.gitHub = .none }
    }

    /// Onboarding is done: the first scan can start.
    public func finish() {
        // It can be open again later, which is no new user.
        let first = !preferences.onboarded
        preferences.onboarded = true
        if first { usage?.track(.onboardingFinished(gitHub: preferences.gitHub, folders: preferences.projectFolders.count)) }
    }
}
