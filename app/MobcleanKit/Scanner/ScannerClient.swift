import Foundation

/// What the user set that changes what a scan finds. A clean gets the same options
/// as the scan that listed its ids, or the CLI may not find them.
public struct ScanOptions: Hashable, Sendable {
    /// Folders whose git repositories are scanned. Empty: the usual project folders
    /// of the home folder that exist (see `defaultScanDirs`).
    public var scanDirs: [String]
    /// Only devices named `<prefix><task>` are task devices.
    public var devicePrefixes: [String]
    /// Skips `git fetch`: faster and offline, but merged branches may look unmerged.
    public var noFetch: Bool
    /// With no `scanDirs`, scan the usual project folders. Off when the user chose the
    /// folders: none chosen means no worktrees are scanned.
    public var usesDefaultFolders: Bool
    /// Keeps the local branch of a removed worktree (`--keep-branches`).
    public var keepBranches: Bool
    /// How long a worktree with no commits is left alone, in seconds (`--min-idle`).
    public var minIdle: Int?
    /// How long a simulator not tied to a task may sit unused before it is
    /// suggested, in seconds; 0 turns it off (`--sim-idle`).
    public var simIdle: Int?
    /// Pull requests to read per repository (`--pr-limit`).
    public var prLimit: Int?
    /// Only the scanned repositories count as Gradle users (`--no-discover`).
    public var noDiscover: Bool
    /// Leaves out branches with no worktree (`--no-branches`).
    public var noBranches: Bool
    /// How long a branch with no PR goes untouched before it is suggested, in seconds;
    /// 0 never suggests one (`--branch-idle`).
    public var branchIdle: Int?
    /// Branches never to suggest, the whole list; nil for the CLI's own (`--always-keep`).
    public var alwaysKeep: [String]?

    public init(scanDirs: [String] = [], devicePrefixes: [String] = [], noFetch: Bool = false, usesDefaultFolders: Bool = true,
                keepBranches: Bool = false, minIdle: Int? = nil, simIdle: Int? = nil, prLimit: Int? = nil, noDiscover: Bool = false,
                noBranches: Bool = false, branchIdle: Int? = nil, alwaysKeep: [String]? = nil) {
        self.scanDirs = scanDirs
        self.devicePrefixes = devicePrefixes
        self.noFetch = noFetch
        self.usesDefaultFolders = usesDefaultFolders
        self.keepBranches = keepBranches
        self.minIdle = minIdle
        self.simIdle = simIdle
        self.prLimit = prLimit
        self.noDiscover = noDiscover
        self.noBranches = noBranches
        self.branchIdle = branchIdle
        self.alwaysKeep = alwaysKeep
    }

    /// Folders where people keep their repositories, under the home folder.
    public static let usualProjectFolders = [
        // One spelling each: APFS is case-insensitive, so ~/Code and ~/code are one folder.
        // Nothing inside Documents or Desktop, which would bring up a privacy prompt.
        "StudioProjects", "AndroidStudioProjects", "Developer", "Projects", "src", "code",
        "git", "repos", "workspace", "dev",
    ]

    /// The usual project folders that exist in `home`.
    public static func defaultScanDirs(home: String, isDirectory: (String) -> Bool) -> [String] {
        usualProjectFolders.map { (home as NSString).appendingPathComponent($0) }.filter(isDirectory)
    }
}

/// One `--progress` event of the CLI: a line of NDJSON on standard error.
public struct ScanProgress: Hashable, Sendable, Decodable {
    /// `phase_start`, `phase_end`, `measuring`, `measured`, `clean_start`, `item_started`,
    /// `item_removed`, `item_failed`, `item_skipped` or `clean_end`.
    public var event: String
    /// The step, such as `fetch`, `simulators` or `measure`.
    public var phase: String
    public var repo: String?
    public var done: Int?
    public var total: Int?
    /// What a phase found.
    public var items: Int?
    public var id: String?
    public var name: String?
    public var bytes: Int64?
    /// What the items the measure phase leaves out hold: their size is known. In its `phase_start`.
    public var knownBytes: Int64?
    /// What the measure phase counted so far, over all its items.
    public var countedBytes: Int64?
    public var error: String?
    public var freedBytes: Int64?

    public init(event: String = "phase_start", phase: String, repo: String? = nil, done: Int? = nil, total: Int? = nil,
                items: Int? = nil, id: String? = nil, name: String? = nil, bytes: Int64? = nil, countedBytes: Int64? = nil,
                knownBytes: Int64? = nil, error: String? = nil, freedBytes: Int64? = nil) {
        self.event = event
        self.phase = phase
        self.repo = repo
        self.done = done
        self.total = total
        self.items = items
        self.id = id
        self.name = name
        self.bytes = bytes
        self.countedBytes = countedBytes
        self.knownBytes = knownBytes
        self.error = error
        self.freedBytes = freedBytes
    }

    enum CodingKeys: String, CodingKey {
        case event, phase, repo, done, total, items, id, name, bytes, error
        case countedBytes = "counted_bytes"
        case knownBytes = "known_bytes"
        case freedBytes = "freed_bytes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        event = try c.decodeIfPresent(String.self, forKey: .event) ?? ""
        phase = try c.decodeIfPresent(String.self, forKey: .phase) ?? ""
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        done = try c.decodeIfPresent(Int.self, forKey: .done)
        total = try c.decodeIfPresent(Int.self, forKey: .total)
        items = try c.decodeIfPresent(Int.self, forKey: .items)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes)
        countedBytes = try c.decodeIfPresent(Int64.self, forKey: .countedBytes)
        knownBytes = try c.decodeIfPresent(Int64.self, forKey: .knownBytes)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        freedBytes = try c.decodeIfPresent(Int64.self, forKey: .freedBytes)
    }

    /// The step of the scanning screen and the sidebar section of this event's phase.
    public var step: ScanStep? { ScanPhase.step(of: phase) }
    public var section: SidebarSection? { ScanPhase.section(of: phase) }

    /// What was measured so far, in words: it goes up while one big item is read and
    /// `done` stands still. Nil before anything was counted.
    public var counted: String? {
        guard let countedBytes, countedBytes > 0 else { return nil }
        return ByteFormat.string(countedBytes)
    }

    /// How far a phase that counts is, in words: "5 of 12", with what was counted so far when
    /// the measuring says it, "5 of 12 · 7.3 GB". Nil for a phase that counts nothing.
    public var countLine: String? {
        guard let done, let total else { return nil }
        let count = kitString("\(done) of \(total)")
        return counted.map { count + " · " + $0 } ?? count
    }

    /// Whether this event of the measuring says more than `shown`, an event of the same
    /// measuring: more items done, or as many and more bytes counted.
    func countsFurther(than shown: ScanProgress) -> Bool {
        guard phase == shown.phase, total == shown.total else { return false }
        let (now, before) = (done ?? 0, shown.done ?? 0)
        return now > before || (now == before && (countedBytes ?? 0) > (shown.countedBytes ?? 0))
    }

    /// A late event of the measuring that `shown` is already past. Each event hops to the main
    /// actor on its own, so one can come after a later one: showing it would take the count back.
    func isBehind(_ shown: ScanProgress?) -> Bool {
        guard let shown, event == "measuring" || event == "measured", phase == shown.phase, total == shown.total else { return false }
        return !countsFurther(than: shown)
    }

    /// 0…1, or nil when the total is unknown.
    public var fraction: Double? {
        guard let done, let total, total > 0 else { return nil }
        return min(1, max(0, Double(done) / Double(total)))
    }
}

/// The steps the scanning screen lists, in the order the CLI runs them.
public enum ScanStep: String, CaseIterable, Sendable, Identifiable {
    case fetch, pullRequests, worktrees, simulators, xcode, gradle, caches, sizes

    public var id: String { rawValue }
}

/// The CLI's phases (docs/cli-json.md, "progress"), in one table: the step each one
/// belongs to, and the sidebar section it fills.
public enum ScanPhase {
    static let table: [String: (step: ScanStep, section: SidebarSection?)] = [
        "processes": (.fetch, nil),
        "fetch": (.fetch, nil),
        "pull_requests": (.pullRequests, nil),
        "branches": (.worktrees, .branches),
        "worktrees": (.worktrees, .worktrees),
        "leftovers": (.worktrees, .worktrees),
        "emulators": (.worktrees, .android),
        "simulators": (.simulators, .ios),
        "deriveddata": (.xcode, .xcode),
        "xcode": (.xcode, .xcode),
        "toolchain": (.gradle, .gradle),
        "build_caches": (.caches, .caches),
        "agent_data": (.caches, .agent),
        "history": (.sizes, nil),
        "measure": (.sizes, nil),
    ]

    public static func step(of phase: String) -> ScanStep? { table[phase]?.step }
    public static func section(of phase: String) -> SidebarSection? { table[phase]?.section }
}

/// Why the scanner could not do what it was asked. Nothing is removed on an error.
public enum ScannerError: Error, Hashable, Sendable, LocalizedError {
    /// No mobclean binary in MOBCLEAN_CLI, the PATH or the usual install folders.
    case cliNotFound
    /// The CLI ran and failed.
    /// `log` is everything it printed on standard error, for "Show Log".
    case failed(status: Int32, message: String, log: String = "")
    /// A branch can't be restored as asked: `code` is `branch_exists` (`existing` has the
    /// name) or `saved_copy_gone`.
    case restoreRefused(code: String, message: String, existing: ExistingBranch?)
    /// What it was asked for wasn't wanted any more when its turn came.
    case notStarted
    /// The CLI printed something this app cannot read.
    case unreadableOutput(String)
    /// A fixture file is missing or broken.
    case fixture(String)

    public var errorDescription: String? {
        switch self {
        case .cliNotFound: kitString("The mobclean command-line tool was not found.")
        case .failed(let status, let message, _):
            message.isEmpty ? kitString("mobclean exited with status \(Int(status)).") : message
        case .restoreRefused(_, let message, _): message
        case .notStarted: "Not started"
        case .unreadableOutput(let detail): kitString("mobclean printed something the app can’t read: \(detail)")
        case .fixture(let detail): "Fixture: \(detail)"
        }
    }
}

/// Everything the app asks of mobclean. The real one runs the CLI; the fixture one
/// reads JSON files. How the CLI is found and launched, and which folders it may
/// read, stay behind this protocol so distribution choices can change them.
public protocol ScannerClient: Sendable {
    func scan(options: ScanOptions, progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanReport
    /// Removes exactly these items. REVIEW items named here go too; KEEP items never do.
    /// A branch is named with its commit (`Item.cleanID`); the result names it by id alone.
    /// `options` are the ones of the scan that listed the ids. `progress` gets each item
    /// as it starts, goes or fails; `stop` asks it to stop after the item being removed.
    func clean(ids: [String], options: ScanOptions, stop: ProcessInterrupt?,
               progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult
    /// Removes items an agent asked for, each one only while its verdict and reason are still
    /// the stated ones: the rest come back skipped, as `changed`. The history records whose
    /// request it `answers`. `mayStart` is asked at the last moment, once nothing else is
    /// running: with false, nothing starts and it throws `ScannerError.notStarted`.
    func clean(approved: [ApprovedItem], answering answers: RequestAnswer, options: ScanOptions, stop: ProcessInterrupt?,
               mayStart: @escaping @Sendable () async -> Bool,
               progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> CleanResult
    func history() async throws -> [HistoryRecord]
    /// Adds an agent's request that removed nothing to the history.
    func record(_ request: RequestRecord) async throws
    /// Makes a removed emulator or simulator again, empty. The history records whose
    /// request it `answers`, if an agent asked.
    func recreate(id: String, answering answers: RequestAnswer?) async throws -> RecreateResult
    /// Brings a removed worktree back, with its saved work: in `path` or where it was,
    /// on `branch` (a new one) or its own. Or a deleted branch, by its saved commit's ref,
    /// under `branch` or its own name.
    func restore(id: String, path: String?, branch: String?, answering answers: RequestAnswer?) async throws -> RestoreResult
    /// Deletes the saved commits of deleted branches, by ref: they can't be restored after.
    func deleteCopies(refs: [String]) async throws -> DeleteCopiesResult
    /// Free and total space of the volume the home folder is on.
    func diskSpace() async -> DiskSpace?
    /// How many git repositories are under a folder, as a scan would find them.
    func inspect(folder: String) async -> FolderSummary
    /// Whether the GitHub CLI is installed and signed in.
    func gitHubStatus() async -> GitHubStatus
    /// The tools mobclean reads: Xcode, the Android SDK, Spotlight.
    func tools() async -> ToolsStatus
    /// The CLI's version, as `mobclean version` prints it.
    func cliVersion() async -> String?
    /// The privacy policy or the terms, in one of `AppLocale.supported`. Asks mobclean.app
    /// for the current text, so call it only when the user opens one; `offline` reads the
    /// copy on this Mac.
    func legal(_ text: LegalText, language: String, offline: Bool) async throws -> LegalDocument
    /// Whether `mobclean` in Terminal is this app's CLI.
    func terminalCommand() async -> TerminalCommandStatus
    /// What tells this very link from one made later at the same path (Homebrew's cask
    /// replaces the app's). Nil when there's no link there.
    func terminalLinkMark(_ link: String) async -> String?
    /// Links `mobclean` in Terminal if no other one is on this Mac, and returns the link it
    /// made. Never fails: the user didn't ask for it.
    func linkTerminalCommandByDefault() async -> String?
    /// Links `mobclean` in Terminal to the CLI inside the app, or removes `ownedLink`,
    /// the link the app made.
    func setTerminalCommand(_ on: Bool, ownedLink: String?) async throws -> TerminalCommandStatus
}

extension ScannerClient {
    /// The user's own.
    func recreate(id: String) async throws -> RecreateResult { try await recreate(id: id, answering: nil) }
    func restore(id: String, path: String?, branch: String?) async throws -> RestoreResult {
        try await restore(id: id, path: path, branch: branch, answering: nil)
    }
}

/// A project folder, as onboarding and Settings show it.
public struct FolderSummary: Hashable, Sendable, Codable {
    public var exists: Bool
    public var repositories: Int

    public init(exists: Bool, repositories: Int) {
        self.exists = exists
        self.repositories = repositories
    }
}

/// The GitHub CLI on this Mac.
public struct GitHubStatus: Hashable, Sendable, Codable {
    public var installed: Bool
    public var signedIn: Bool
    public var account: String?

    public init(installed: Bool, signedIn: Bool, account: String? = nil) {
        self.installed = installed
        self.signedIn = signedIn
        self.account = account
    }
}

/// The tools mobclean reads, as found on this Mac.
public struct ToolsStatus: Hashable, Sendable, Codable {
    /// "Xcode 27.3", or nil without Xcode's command line tools.
    public var xcode: String?
    /// The Android SDK's folder, or nil.
    public var androidSDK: String?
    /// Spotlight indexes the data volume; nil when unknown.
    public var spotlight: Bool?

    public init(xcode: String? = nil, androidSDK: String? = nil, spotlight: Bool? = nil) {
        self.xcode = xcode
        self.androidSDK = androidSDK
        self.spotlight = spotlight
    }

    enum CodingKeys: String, CodingKey {
        case xcode, spotlight
        case androidSDK = "android_sdk"
    }
}

/// Space on a volume.
public struct DiskSpace: Hashable, Sendable, Codable {
    public var name: String
    public var free: Int64
    public var total: Int64

    public init(name: String, free: Int64, total: Int64) {
        self.name = name
        self.free = free
        self.total = total
    }

    /// 0…1 of the volume in use.
    public var usedFraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(total - free) / Double(total)))
    }

    /// Reads the volume of a folder: its name, what is free for important use, its size.
    public static func of(_ url: URL) -> DiskSpace? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity,
              let free = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return DiskSpace(name: v.volumeName ?? "", free: free, total: Int64(total))
    }
}
