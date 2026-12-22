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

/// How often the app scans on its own. A scan only reads.
public enum ScanFrequency: String, CaseIterable, Sendable {
    case daily, weekly, manual

    /// Seconds between two background scans, or nil for none.
    public var interval: TimeInterval? {
        switch self {
        case .daily: 24 * 3600
        case .weekly: 7 * 24 * 3600
        case .manual: nil
        }
    }
}

public enum Appearance: String, CaseIterable, Sendable { case system, light, dark }

public enum MenuBarIcon: String, CaseIterable, Sendable { case logo, diskRing }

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
    /// The main window asked once to turn notifications on; it never asks again.
    public var askedForNotifications: Bool { didSet { defaults.set(askedForNotifications, forKey: Key.askedForNotifications) } }
    public var language: AppLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: Key.language)
            // The app's own strings change at once (the app applies it); AppKit's menus
            // read AppleLanguages at launch, so they follow at the next one.
            onLanguageChange?(language)
            if language == .system {
                defaults.removeObject(forKey: "AppleLanguages")
            } else {
                defaults.set([language.rawValue], forKey: "AppleLanguages")
            }
        }
    }
    /// Told when the language changes, before the views that show it are built again.
    public var onLanguageChange: ((AppLanguage) -> Void)?
    /// Folders whose git repositories are scanned, as the user typed or picked them.
    public var projectFolders: [String] { didSet { defaults.set(projectFolders, forKey: Key.projectFolders) } }
    /// Devices named after a task go when the task is done.
    public var tieDevicesToTasks: Bool { didSet { defaults.set(tieDevicesToTasks, forKey: Key.tieDevices) } }
    public var devicePrefixes: [String] { didSet { defaults.set(devicePrefixes, forKey: Key.devicePrefixes) } }
    /// Scan problems the user chose to ignore, as they were when ignored (Settings lists
    /// them). Kept as JSON; one that can't be read is dropped.
    public var ignoredProblems: [ScanProblem] {
        didSet { defaults.set(try? JSONEncoder().encode(ignoredProblems), forKey: Key.ignoredProblems) }
    }
    public var gitHub: GitHubMode { didSet { defaults.set(gitHub.rawValue, forKey: Key.gitHub) } }
    public var terminalCommand: Bool { didSet { defaults.set(terminalCommand, forKey: Key.terminalCommand) } }
    /// The link the app made for the Terminal command: the only one it ever removes.
    public var terminalLink: String? { didSet { defaults.set(terminalLink, forKey: Key.terminalLink) } }
    /// Which link that was: one made later at the same path isn't the app's.
    public var terminalLinkMark: String? { didSet { defaults.set(terminalLinkMark, forKey: Key.terminalLinkMark) } }
    public var showInMenuBar: Bool { didSet { defaults.set(showInMenuBar, forKey: Key.showInMenuBar) } }
    public var openAtLogin: Bool { didSet { defaults.set(openAtLogin, forKey: Key.openAtLogin) } }
    public var scanFrequency: ScanFrequency { didSet { defaults.set(scanFrequency.rawValue, forKey: Key.scanFrequency) } }
    /// Onboarding's switch: background scans on or off. On keeps a weekly choice.
    public var scanDaily: Bool {
        get { scanFrequency != .manual }
        set {
            if !newValue { scanFrequency = .manual } else if scanFrequency == .manual { scanFrequency = .daily }
        }
    }
    /// When the last scan started, kept across launches so background scans keep
    /// their pace.
    public var lastScanAt: Date? { didSet { defaults.set(lastScanAt, forKey: Key.lastScanAt) } }
    public var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) } }
    public var menuBarIcon: MenuBarIcon { didSet { defaults.set(menuBarIcon.rawValue, forKey: Key.menuBarIcon) } }
    /// Delete a removed worktree's branch (the CLI's default); off passes --keep-branches.
    public var deleteMergedBranches: Bool { didSet { defaults.set(deleteMergedBranches, forKey: Key.deleteBranches) } }
    /// Linking the command by default was tried once, whatever came of it, or the user
    /// used its switch: from then on only the switch changes it.
    public var terminalCommandDecided: Bool { didSet { defaults.set(terminalCommandDecided, forKey: Key.terminalCommandDecided) } }
    /// Look for finished branches (the CLI's default); off passes --no-branches.
    public var findBranches: Bool { didSet { defaults.set(findBranches, forKey: Key.findBranches) } }
    /// Days a branch with no PR goes untouched before it is suggested; 0 never suggests one.
    public var branchIdleDays: Int { didSet { defaults.set(branchIdleDays, forKey: Key.branchIdleDays) } }
    /// Names and patterns (`release/*`) of branches never to suggest.
    public var alwaysKeepBranches: [String] { didSet { defaults.set(alwaysKeepBranches, forKey: Key.alwaysKeepBranches) } }
    /// The CLI's own list.
    nonisolated public static let defaultAlwaysKeep = ["main", "develop", "release/*"]
    /// Days a worktree with no commits is left alone.
    public var newWorktreeGraceDays: Int { didSet { defaults.set(newWorktreeGraceDays, forKey: Key.minIdleDays) } }
    /// Days a simulator not tied to a task may sit unused; 0 never suggests one.
    public var simulatorIdleDays: Int { didSet { defaults.set(simulatorIdleDays, forKey: Key.simIdleDays) } }
    public var pullRequestLimit: Int { didSet { defaults.set(pullRequestLimit, forKey: Key.prLimit) } }
    public var findGradleProjectsWithSpotlight: Bool { didSet { defaults.set(findGradleProjectsWithSpotlight, forKey: Key.spotlight) } }
    /// Notify when a scan finds this much or more safe to remove.
    public var notifyFoundSpace: Bool { didSet { defaults.set(notifyFoundSpace, forKey: Key.notifyFound) } }
    /// Tell the user when an agent waits for an answer.
    public var notifyAgentRequests: Bool { didSet { defaults.set(notifyAgentRequests, forKey: Key.notifyAgentRequests) } }
    /// Agents remove safe items without asking the user. Only Settings > Agents turns it on:
    /// no tool or message of an agent reads it or changes it. What needs a review, or
    /// brings something back, asks whatever it says.
    public var agentsRemoveWithoutAsking: Bool {
        didSet {
            defaults.set(agentsRemoveWithoutAsking, forKey: Key.agentsRemoveWithoutAsking)
            if !agentsRemoveWithoutAsking { onAskAgain?() }
        }
    }
    /// Usage events and crash reports go to Google (docs/analytics.md). On by default, with a
    /// switch on onboarding's first screen and in Settings > General.
    public var shareUsageData: Bool {
        didSet {
            defaults.set(shareUsageData, forKey: Key.shareUsageData)
            if oldValue != shareUsageData { onShareUsageDataChange?(shareUsageData) }
        }
    }
    /// Told when the user turns it off, so what was kept to send is forgotten, or on again.
    @ObservationIgnored var onShareUsageDataChange: ((Bool) -> Void)?
    /// Told when the user wants to be asked again, which holds from that moment.
    @ObservationIgnored var onAskAgain: (() -> Void)?
    public var warnLowSpace: Bool { didSet { defaults.set(warnLowSpace, forKey: Key.warnLowSpace) } }
    /// Below this share of free space, the user is warned (0…1).
    public var lowSpaceThreshold: Double { didSet { defaults.set(lowSpaceThreshold, forKey: Key.lowSpaceThreshold) } }

    enum Key {
        static let onboarded = "onboarded"
        static let askedForNotifications = "askedForNotifications"
        static let language = "language"
        static let projectFolders = "projectFolders"
        static let tieDevices = "tieDevicesToTasks"
        static let devicePrefixes = "devicePrefixes"
        static let ignoredProblems = "ignoredProblems"
        static let gitHub = "gitHub"
        static let terminalCommand = "terminalCommand"
        static let terminalLink = "terminalLink"
        static let terminalLinkMark = "terminalLinkMark"
        static let terminalCommandDecided = "terminalCommandDecided"
        static let showInMenuBar = "showInMenuBar"
        static let openAtLogin = "openAtLogin"
        static let scanFrequency = "scanFrequency"
        static let lastScanAt = "lastScanAt"
        /// Before Settings, onboarding kept only daily scans on or off.
        static let legacyScanDaily = "scanDaily"
        static let appearance = "appearance"
        static let menuBarIcon = "menuBarIcon"
        static let deleteBranches = "deleteMergedBranches"
        static let findBranches = "findBranches"
        static let branchIdleDays = "branchIdleDays"
        static let alwaysKeepBranches = "alwaysKeepBranches"
        static let minIdleDays = "newWorktreeGraceDays"
        static let simIdleDays = "simulatorIdleDays"
        static let prLimit = "pullRequestLimit"
        static let spotlight = "findGradleProjectsWithSpotlight"
        static let notifyFound = "notifyFoundSpace"
        static let notifyAgentRequests = "notifyAgentRequests"
        static let agentsRemoveWithoutAsking = "agentsRemoveWithoutAsking"
        static let shareUsageData = "shareUsageData"
        static let warnLowSpace = "warnLowSpace"
        static let lowSpaceThreshold = "lowSpaceThreshold"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        onboarded = defaults.bool(forKey: Key.onboarded)
        askedForNotifications = defaults.bool(forKey: Key.askedForNotifications)
        language = AppLanguage(rawValue: defaults.string(forKey: Key.language) ?? "") ?? .system
        projectFolders = defaults.stringArray(forKey: Key.projectFolders) ?? []
        tieDevicesToTasks = defaults.object(forKey: Key.tieDevices) as? Bool ?? true
        devicePrefixes = defaults.stringArray(forKey: Key.devicePrefixes) ?? []
        ignoredProblems = defaults.data(forKey: Key.ignoredProblems).flatMap { try? JSONDecoder().decode([ScanProblem].self, from: $0) } ?? []
        gitHub = Self.gitHubMode(in: defaults)
        terminalCommand = defaults.object(forKey: Key.terminalCommand) as? Bool ?? false
        terminalLink = defaults.string(forKey: Key.terminalLink)
        terminalLinkMark = defaults.string(forKey: Key.terminalLinkMark)
        terminalCommandDecided = defaults.bool(forKey: Key.terminalCommandDecided)
        showInMenuBar = defaults.object(forKey: Key.showInMenuBar) as? Bool ?? true
        openAtLogin = defaults.object(forKey: Key.openAtLogin) as? Bool ?? false
        if let raw = defaults.string(forKey: Key.scanFrequency), let f = ScanFrequency(rawValue: raw) {
            scanFrequency = f
        } else {
            // Daily scans turned off before Settings existed stay off.
            scanFrequency = defaults.object(forKey: Key.legacyScanDaily) as? Bool == false ? .manual : .daily
        }
        lastScanAt = defaults.object(forKey: Key.lastScanAt) as? Date
        appearance = Appearance(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? .system
        menuBarIcon = MenuBarIcon(rawValue: defaults.string(forKey: Key.menuBarIcon) ?? "") ?? .logo
        deleteMergedBranches = defaults.object(forKey: Key.deleteBranches) as? Bool ?? true
        findBranches = defaults.object(forKey: Key.findBranches) as? Bool ?? true
        branchIdleDays = defaults.object(forKey: Key.branchIdleDays) as? Int ?? 90
        alwaysKeepBranches = defaults.stringArray(forKey: Key.alwaysKeepBranches) ?? Self.defaultAlwaysKeep
        newWorktreeGraceDays = defaults.object(forKey: Key.minIdleDays) as? Int ?? 1
        simulatorIdleDays = defaults.object(forKey: Key.simIdleDays) as? Int ?? 30
        pullRequestLimit = defaults.object(forKey: Key.prLimit) as? Int ?? 500
        findGradleProjectsWithSpotlight = defaults.object(forKey: Key.spotlight) as? Bool ?? true
        notifyFoundSpace = defaults.object(forKey: Key.notifyFound) as? Bool ?? false
        notifyAgentRequests = defaults.object(forKey: Key.notifyAgentRequests) as? Bool ?? true
        agentsRemoveWithoutAsking = defaults.bool(forKey: Key.agentsRemoveWithoutAsking)
        shareUsageData = defaults.object(forKey: Key.shareUsageData) as? Bool ?? true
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
        ScanOptions(scanDirs: projectFolders, devicePrefixes: tieDevicesToTasks ? devicePrefixes : [], usesDefaultFolders: false,
                    keepBranches: !deleteMergedBranches,
                    // The CLI's own defaults are left out, so an older CLI without these flags still runs.
                    minIdle: newWorktreeGraceDays == 1 ? nil : newWorktreeGraceDays * 24 * 3600,
                    simIdle: simulatorIdleDays == 30 ? nil : simulatorIdleDays * 24 * 3600,
                    prLimit: Self.clampedPRLimit(pullRequestLimit) == 500 ? nil : Self.clampedPRLimit(pullRequestLimit),
                    noDiscover: !findGradleProjectsWithSpotlight,
                    noBranches: !findBranches,
                    branchIdle: branchIdleDays == 90 ? nil : branchIdleDays * 24 * 3600,
                    alwaysKeep: alwaysKeepBranches == Self.defaultAlwaysKeep ? nil : alwaysKeepBranches)
    }

    /// gh reads 1 to 5000 pull requests at a time.
    nonisolated public static func clampedPRLimit(_ n: Int) -> Int { min(5000, max(1, n)) }

    /// A background scan is due: the user chose a pace, and it has passed since the last one.
    public func backgroundScanDue(now: Date = .now) -> Bool {
        guard onboarded, let interval = scanFrequency.interval else { return false }
        guard let last = lastScanAt else { return true }
        return now.timeIntervalSince(last) >= interval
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

    /// Adds a branch name or pattern to the ones always kept: trimmed, not twice, no
    /// spaces inside (git allows none in a branch's name).
    @discardableResult
    public func addAlwaysKeep(_ raw: String) -> Bool {
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, alwaysKeepIssue(p) == nil else { return false }
        alwaysKeepBranches.append(p)
        return true
    }

    /// Why a name or pattern can't be added.
    public enum AlwaysKeepIssue: Sendable { case hasSpaces, alreadyListed }

    public func alwaysKeepIssue(_ raw: String) -> AlwaysKeepIssue? {
        let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.contains(where: \.isWhitespace) { return .hasSpaces }
        return alwaysKeepBranches.contains(p) ? .alreadyListed : nil
    }

    public func removeAlwaysKeep(_ p: String) { alwaysKeepBranches.removeAll { $0 == p } }

    /// The entry that keeps a branch, if any.
    public func alwaysKeepPattern(for branch: String) -> String? {
        alwaysKeepBranches.first { BranchPattern.matches($0, branch) }
    }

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
