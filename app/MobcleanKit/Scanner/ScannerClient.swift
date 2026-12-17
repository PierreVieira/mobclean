import Foundation

/// What the user set that changes what a scan finds.
public struct ScanOptions: Hashable, Sendable {
    /// Folders whose git repositories are scanned, besides the defaults.
    public var scanDirs: [String]
    /// Only devices named `<prefix><task>` are task devices.
    public var devicePrefixes: [String]

    public init(scanDirs: [String] = [], devicePrefixes: [String] = []) {
        self.scanDirs = scanDirs
        self.devicePrefixes = devicePrefixes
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

    public init(phase: String, message: String? = nil, done: Int? = nil, total: Int? = nil) {
        self.phase = phase
        self.message = message
        self.done = done
        self.total = total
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
    case failed(status: Int32, message: String)
    /// The CLI printed something this app cannot read.
    case unreadableOutput(String)
    /// A fixture file is missing or broken.
    case fixture(String)

    public var errorDescription: String? {
        switch self {
        case .cliNotFound: "The mobclean command-line tool was not found."
        case .failed(let status, let message):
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
    func clean(ids: [String]) async throws -> CleanResult
    func history() async throws -> [HistoryRecord]
    /// Makes a removed emulator or simulator again, empty.
    func recreate(id: String) async throws -> RecreateResult
}
