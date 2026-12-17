import Foundation

/// The `mobclean` command in Terminal: a link to the CLI inside the app.
public enum TerminalCommandStatus: Hashable, Sendable {
    /// Linked to this app's CLI, at this path.
    case linked(String)
    /// A `mobclean` that is not this app's is on the PATH (a Homebrew or `go install` one).
    case other(String)
    case off
    /// This build has no CLI inside it to link to.
    case unavailable
}

public enum TerminalCommandError: Error, Hashable, Sendable, LocalizedError {
    /// No folder on the PATH that the user can write to.
    case noWritableFolder
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noWritableFolder: "No folder on your PATH can take the command. Create ~/.local/bin and add it to your PATH."
        case .failed(let m): m
        }
    }
}

/// Links and unlinks the command, in the first folder of the PATH the user can write to.
public struct TerminalCommandInstaller: Sendable {
    public var cli: String?
    public var folders: [String]
    public var fileManager: @Sendable () -> FileManager

    public init(cli: String?, folders: [String], fileManager: @escaping @Sendable () -> FileManager = { .default }) {
        self.cli = cli
        self.folders = folders
        self.fileManager = fileManager
    }

    /// The folders to try: Homebrew's, then /usr/local/bin, then ~/.local/bin.
    public static func defaultFolders(home: String) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin"]
    }

    public func status() -> TerminalCommandStatus {
        guard let cli else { return .unavailable }
        let fm = fileManager()
        for dir in folders {
            let link = dir + "/mobclean"
            if let dest = try? fm.destinationOfSymbolicLink(atPath: link) {
                return dest == cli ? .linked(link) : .other(link)
            }
            if fm.fileExists(atPath: link) { return .other(link) }
        }
        return .off
    }

    public func set(_ on: Bool) throws -> TerminalCommandStatus {
        guard let cli else { return .unavailable }
        let fm = fileManager()
        if on {
            if case .linked = status() { return status() }
            for dir in folders where fm.isWritableFile(atPath: dir) && !fm.fileExists(atPath: dir + "/mobclean") {
                do {
                    try fm.createSymbolicLink(atPath: dir + "/mobclean", withDestinationPath: cli)
                    return .linked(dir + "/mobclean")
                } catch {
                    throw TerminalCommandError.failed(error.localizedDescription)
                }
            }
            throw TerminalCommandError.noWritableFolder
        }
        // Only this app's own link is removed; another mobclean is left alone.
        if case .linked(let link) = status() {
            do { try fm.removeItem(atPath: link) } catch { throw TerminalCommandError.failed(error.localizedDescription) }
        }
        return status()
    }
}
