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

    public func next() {
        if let s = Step(rawValue: step.rawValue + 1) { step = s }
    }

    public func back() {
        if let s = Step(rawValue: step.rawValue - 1) { step = s }
    }

    /// Reads what the steps show: the folders' repositories, gh, the tools.
    public func load() async {
        if preferences.projectFolders.isEmpty {
            // Start from the usual project folders that exist.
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
        gitHubStatus = await scanner.gitHubStatus()
        if gitHubStatus?.signedIn != true, preferences.gitHub == .cli {
            preferences.gitHub = signIn == .signedIn ? .browser : .none
        }
        tools = await scanner.tools()
        terminal = await scanner.terminalCommand()
    }

    /// Links or unlinks `mobclean` in Terminal, and keeps the choice.
    public func setTerminalCommand(_ on: Bool) async {
        do {
            terminal = try await scanner.setTerminalCommand(on)
            terminalError = nil
            if case .linked = terminal { preferences.terminalCommand = true } else { preferences.terminalCommand = false }
        } catch {
            terminalError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            preferences.terminalCommand = false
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
        signIn = .starting
        signInTask = Task {
            do {
                let code = try await flow.start()
                signIn = .waiting(code)
                let token = try await flow.token(for: code)
                try tokens.save(token)
                signIn = .signedIn
                preferences.gitHub = .browser
            } catch is CancellationError {
                signIn = .idle
            } catch {
                signIn = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    public func waitForSignIn() async { await signInTask?.value }

    public func cancelSignIn() {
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
        preferences.onboarded = true
    }
}
