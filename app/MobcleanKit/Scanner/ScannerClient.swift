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

    public init(scanDirs: [String] = [], devicePrefixes: [String] = [], noFetch: Bool = false) {
        self.scanDirs = scanDirs
        self.devicePrefixes = devicePrefixes
        self.noFetch = noFetch
    }

    /// Folders where people keep their repositories, under the home folder.
    public static let usualProjectFolders = [
        "StudioProjects", "AndroidStudioProjects", "Developer", "Projects", "projects", "src", "code", "Code",
        "git", "repos", "workspace", "dev", "Documents/GitHub",
    ]

    /// The usual project folders that exist in `home`.
    public static func defaultScanDirs(home: String, isDirectory: (String) -> Bool) -> [String] {
        usualProjectFolders.map { (home as NSString).appendingPathComponent($0) }.filter(isDirectory)
    }
}

/// Where a running scan is.
public struct ScanProgress: Hashable, Sendable, Decodable {
    /// What it is looking at, such as "worktrees" or "simulators".
    public var phase: String
    public var message: String?
    /// Steps done and to do, when the CLI knows them.
    public var done: Int?
    public var total: Int?
    /// What the scan found so far, when the CLI says.
    public var removeBytes: Int64?
    public var reviewBytes: Int64?

    public init(phase: String, message: String? = nil, done: Int? = nil, total: Int? = nil,
                removeBytes: Int64? = nil, reviewBytes: Int64? = nil) {
        self.phase = phase
        self.message = message
        self.done = done
        self.total = total
        self.removeBytes = removeBytes
        self.reviewBytes = reviewBytes
    }

    enum CodingKeys: String, CodingKey {
        case phase, message, done, total
        case removeBytes = "remove_bytes"
        case reviewBytes = "review_bytes"
    }

    /// The sidebar section a phase is about, if any.
    public var section: SidebarSection? {
        switch phase {
        case "worktrees", "leftovers": .worktrees
        case "emulators", "android": .android
        case "simulators", "ios": .ios
        case "xcode", "derived_data": .xcode
        case "toolchains", "gradle": .gradle
        case "agent", "agent_data": .agent
        default: nil
        }
    }

    /// 0…1, or nil when the total is unknown.
    public var fraction: Double? {
        guard let done, let total, total > 0 else { return nil }
        return min(1, max(0, Double(done) / Double(total)))
    }
}

/// Why the scanner could not do what it was asked. Nothing is removed on an error.
public enum ScannerError: Error, Hashable, Sendable, LocalizedError {
    /// No mobclean binary in MOBCLEAN_CLI, the PATH or the usual install folders.
    case cliNotFound
    /// The CLI ran and failed.
    /// `log` is everything it printed on standard error, for "Show Log".
    case failed(status: Int32, message: String, log: String = "")
    /// The CLI printed something this app cannot read.
    case unreadableOutput(String)
    /// A fixture file is missing or broken.
    case fixture(String)

    public var errorDescription: String? {
        switch self {
        case .cliNotFound: "The mobclean command-line tool was not found."
        case .failed(let status, let message, _):
            message.isEmpty ? "mobclean exited with status \(status)." : message
        case .unreadableOutput(let detail): "mobclean printed something the app can't read: \(detail)"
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
    /// `options` are the ones of the scan that listed the ids.
    func clean(ids: [String], options: ScanOptions) async throws -> CleanResult
    func history() async throws -> [HistoryRecord]
    /// Makes a removed emulator or simulator again, empty.
    func recreate(id: String) async throws -> RecreateResult
    /// Free and total space of the volume the home folder is on.
    func diskSpace() async -> DiskSpace?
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
