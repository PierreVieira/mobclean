import Foundation
import Observation

/// How mobclean learns which pull requests merged.
public enum GitHubMode: String, CaseIterable, Sendable {
    /// Run the `gh` CLI the user is signed in to.
    case cli
    /// A token from signing in with GitHub in the browser, kept in the Keychain.
    case browser
    /// Git only: squash-merged worktrees wait for review.
    case none
}

/// The app's language: macOS's, or one the user picked.
public enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case portuguese = "pt-BR"
    case spanish = "es"
}

/// Everything the user chooses in onboarding and Settings, kept in UserDefaults.
@MainActor
@Observable
public final class Preferences {
    private let defaults: UserDefaults

    public var onboarded: Bool { didSet { defaults.set(onboarded, forKey: Key.onboarded) } }
    public var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: Key.language)
            // macOS reads the app's languages at launch: the change shows after a restart.
            if language == .system {
                defaults.removeObject(forKey: "AppleLanguages")
            } else {
                defaults.set([language.rawValue], forKey: "AppleLanguages")
            }
        }
    }
    /// Folders whose git repositories are scanned, as the user typed or picked them.
    public var projectFolders: [String] { didSet { defaults.set(projectFolders, forKey: Key.projectFolders) } }
    /// Devices named after a task go when the task is done.
    public var tieDevicesToTasks: Bool { didSet { defaults.set(tieDevicesToTasks, forKey: Key.tieDevices) } }
    public var devicePrefixes: [String] { didSet { defaults.set(devicePrefixes, forKey: Key.devicePrefixes) } }
    public var gitHub: GitHubMode { didSet { defaults.set(gitHub.rawValue, forKey: Key.gitHub) } }
    public var terminalCommand: Bool { didSet { defaults.set(terminalCommand, forKey: Key.terminalCommand) } }
    /// The link the app made for the Terminal command: the only one it ever removes.
    public var terminalLink: String? { didSet { defaults.set(terminalLink, forKey: Key.terminalLink) } }
    public var showInMenuBar: Bool { didSet { defaults.set(showInMenuBar, forKey: Key.showInMenuBar) } }
    public var openAtLogin: Bool { didSet { defaults.set(openAtLogin, forKey: Key.openAtLogin) } }
    public var scanDaily: Bool { didSet { defaults.set(scanDaily, forKey: Key.scanDaily) } }
    public var warnLowSpace: Bool { didSet { defaults.set(warnLowSpace, forKey: Key.warnLowSpace) } }
    /// Below this share of free space, the user is warned (0…1).
    public var lowSpaceThreshold: Double { didSet { defaults.set(lowSpaceThreshold, forKey: Key.lowSpaceThreshold) } }

    enum Key {
        static let onboarded = "onboarded"
        static let language = "language"
        static let projectFolders = "projectFolders"
        static let tieDevices = "tieDevicesToTasks"
        static let devicePrefixes = "devicePrefixes"
        static let gitHub = "gitHub"
        static let terminalCommand = "terminalCommand"
        static let terminalLink = "terminalLink"
        static let showInMenuBar = "showInMenuBar"
        static let openAtLogin = "openAtLogin"
        static let scanDaily = "scanDaily"
        static let warnLowSpace = "warnLowSpace"
        static let lowSpaceThreshold = "lowSpaceThreshold"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        onboarded = defaults.bool(forKey: Key.onboarded)
        language = AppLanguage(rawValue: defaults.string(forKey: Key.language) ?? "") ?? .system
        projectFolders = defaults.stringArray(forKey: Key.projectFolders) ?? []
        tieDevicesToTasks = defaults.object(forKey: Key.tieDevices) as? Bool ?? true
        devicePrefixes = defaults.stringArray(forKey: Key.devicePrefixes) ?? []
        gitHub = Self.gitHubMode(in: defaults)
        terminalCommand = defaults.object(forKey: Key.terminalCommand) as? Bool ?? false
        terminalLink = defaults.string(forKey: Key.terminalLink)
        showInMenuBar = defaults.object(forKey: Key.showInMenuBar) as? Bool ?? true
        openAtLogin = defaults.object(forKey: Key.openAtLogin) as? Bool ?? false
        scanDaily = defaults.object(forKey: Key.scanDaily) as? Bool ?? true
        warnLowSpace = defaults.object(forKey: Key.warnLowSpace) as? Bool ?? true
        lowSpaceThreshold = defaults.object(forKey: Key.lowSpaceThreshold) as? Double ?? 0.15
    }

    /// The GitHub mode kept in `defaults`, readable from any thread (the CLI's environment
    /// is built off the main actor).
    nonisolated public static func gitHubMode(in defaults: UserDefaults) -> GitHubMode {
        GitHubMode(rawValue: defaults.string(forKey: Key.gitHub) ?? "") ?? .cli
    }

    /// The defaults for this launch: a suite named by `MOBCLEAN_DEFAULTS_SUITE` (tests
    /// use a fresh one per launch), or the app's own.
    nonisolated public static func defaultsForLaunch(environment: [String: String] = ProcessInfo.processInfo.environment) -> UserDefaults {
        if let suite = environment["MOBCLEAN_DEFAULTS_SUITE"], !suite.isEmpty, let d = UserDefaults(suiteName: suite) {
            return d
        }
        return .standard
    }

    /// What a scan is told from these choices.
    public var scanOptions: ScanOptions {
        ScanOptions(scanDirs: projectFolders, devicePrefixes: tieDevicesToTasks ? devicePrefixes : [], usesDefaultFolders: false)
    }

    /// Adds a prefix such as `MyApp_`: trimmed, not twice, no spaces inside.
    @discardableResult
    public func addPrefix(_ raw: String) -> Bool {
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, !p.contains(where: \.isWhitespace), !devicePrefixes.contains(p) else { return false }
        devicePrefixes.append(p)
        return true
    }

    public func removePrefix(_ p: String) { devicePrefixes.removeAll { $0 == p } }

    /// Adds a folder, not twice. Paths under the home folder are kept as `~/…`.
    @discardableResult
    public func addFolder(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        var p: String
        if path == "~" || path.hasPrefix("~/") {
            p = path.count > 2 && path.hasSuffix("/") ? String(path.dropLast()) : path
        } else {
            p = (path as NSString).standardizingPath
            if p == home { p = "~" } else if p.hasPrefix(home + "/") { p = "~" + p.dropFirst(home.count) }
        }
        // APFS is case-insensitive: ~/Code and ~/code are one folder.
        guard !p.isEmpty, !projectFolders.contains(where: { $0.caseInsensitiveCompare(p) == .orderedSame }) else { return false }
        projectFolders.append(p)
        return true
    }

    public func removeFolder(_ p: String) { projectFolders.removeAll { $0 == p } }
}
