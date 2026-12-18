import Foundation

/// The `mobclean` command in Terminal: a link to the CLI inside the app.
public enum TerminalCommandStatus: Hashable, Sendable {
    /// Linked to this app's CLI, at this path (by this app or by Homebrew's cask).
    case linked(String)
    /// A link left by a copy of the app that moved or is gone: it is replaced when the
    /// command is turned on.
    case stale(String)
    /// Another `mobclean` comes first (a Homebrew formula or `go install` one).
    case other(String)
    case off
    /// This build has no CLI inside it to link to.
    case unavailable

    public var isLinked: Bool { if case .linked = self { true } else { false } }
}

public enum TerminalCommandError: Error, Hashable, Sendable, LocalizedError {
    /// No folder on the PATH that the user can write to.
    case noWritableFolder
    /// Another mobclean would still run first.
    case shadowed(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noWritableFolder: kitString("No folder on your PATH can take the command. Create ~/.local/bin and add it to your PATH.")
        case .shadowed(let path): kitString("\(path) is another mobclean, and Terminal would still run it first.")
        case .failed(let m): m
        }
    }
}

/// Links and unlinks the command, in the first of `folders` the user can write to.
public struct TerminalCommandInstaller: Sendable {
    public var cli: String?
    /// Where to look and link, in the order Terminal finds them.
    public var folders: [String]
    /// Other folders where the user may already have a mobclean, such as `go install`'s.
    /// Only `linkByDefault` looks there.
    public var alsoSearched: [String]

    public init(cli: String?, folders: [String], alsoSearched: [String] = []) {
        self.cli = cli
        self.folders = folders
        self.alsoSearched = alsoSearched
    }

    /// Homebrew's folders, then /usr/local/bin, then ~/.local/bin.
    public static func defaultFolders(home: String) -> [String] {
        ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin"]
    }

    public func status() -> TerminalCommandStatus {
        guard let cli else { return .unavailable }
        let fm = FileManager.default
        for dir in folders {
            let link = dir + "/mobclean"
            if let dest = try? fm.destinationOfSymbolicLink(atPath: link) {
                if dest == cli { return .linked(link) }
                // Dangling, or into another copy of this app: ours, from before a move.
                if !fm.fileExists(atPath: dest) || dest.hasSuffix("mobclean.app/Contents/Helpers/mobclean") { return .stale(link) }
                return .other(link)
            }
            if fm.fileExists(atPath: link) { return .other(link) }
        }
        return .off
    }

    /// Links the command without being asked, and returns the link it made. It makes none
    /// when any other mobclean, or a link left by one, is found, or no folder can take it:
    /// those are for the user to settle with the switch.
    public func linkByDefault() -> String? {
        guard let cli, status() == .off else { return nil }
        let own = URL(fileURLWithPath: cli).resolvingSymlinksInPath().path
        let hasAnother = alsoSearched.contains { dir in
            let path = dir + "/mobclean"
            return FileManager.default.fileExists(atPath: path) && URL(fileURLWithPath: path).resolvingSymlinksInPath().path != own
        }
        guard !hasAnother, case .linked(let link) = try? set(true, ownedLink: nil) else { return nil }
        return link
    }

    /// Turns the command on: a link in the first writable folder, or in place of a
    /// stale one. Off removes only `ownedLink`, the one this app made; a link
    /// Homebrew's cask made stays.
    public func set(_ on: Bool, ownedLink: String?) throws -> TerminalCommandStatus {
        guard let cli else { return .unavailable }
        let fm = FileManager.default
        let current = status()
        guard on else {
            if case .linked(let link) = current, link == ownedLink {
                do { try fm.removeItem(atPath: link) } catch { throw TerminalCommandError.failed(error.localizedDescription) }
            }
            return status()
        }
        switch current {
        case .linked, .unavailable: return current
        case .other(let path): throw TerminalCommandError.shadowed(path)
        case .stale(let link):
            do {
                try fm.removeItem(atPath: link)
                try fm.createSymbolicLink(atPath: link, withDestinationPath: cli)
            } catch {
                throw TerminalCommandError.failed(error.localizedDescription)
            }
            return .linked(link)
        case .off:
            for dir in folders where fm.isWritableFile(atPath: dir) {
                do {
                    try fm.createSymbolicLink(atPath: dir + "/mobclean", withDestinationPath: cli)
                    return .linked(dir + "/mobclean")
                } catch {
                    throw TerminalCommandError.failed(error.localizedDescription)
                }
            }
            throw TerminalCommandError.noWritableFolder
        }
    }
}
