import Foundation

/// The `mobclean` command in Terminal: a link to the CLI inside the app.
public enum TerminalCommandStatus: Hashable, Sendable {
    /// Linked to this app's CLI, at this path (by this app or by Homebrew's cask).
    case linked(String)
    /// A link left by a copy of the app that moved or is gone: it is replaced when the
    /// command is turned on.
    case stale(String)
    /// Another `mobclean` is on this Mac (a Homebrew formula or `go install` one): a link
    /// would lose to it or hide it, so it's left as it is.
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
    /// The app never links there.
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
            if let written = try? fm.destinationOfSymbolicLink(atPath: link) {
                if written == cli { return .linked(link) }
                // A relative link is read from its own folder, as the system does: Homebrew
                // links a formula's command as ../Cellar/…, which read from another folder
                // would look dangling, and be replaced.
                let dest = written.hasPrefix("/") ? written : URL(fileURLWithPath: dir).appendingPathComponent(written).standardizedFileURL.path
                if dest == cli { return .linked(link) }
                // Dangling, or into another copy of this app: ours, from before a move.
                if !fm.fileExists(atPath: dest) || dest.hasSuffix("mobclean.app/Contents/Helpers/mobclean") { return .stale(link) }
                return .other(link)
            }
            if fm.fileExists(atPath: link) { return .other(link) }
        }
        let own = URL(fileURLWithPath: cli).resolvingSymlinksInPath().path
        let another = alsoSearched.lazy.map { $0 + "/mobclean" }.first { path in
            var isFolder: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue && fm.isExecutableFile(atPath: path)
                && URL(fileURLWithPath: path).resolvingSymlinksInPath().path != own
        }
        return another.map { .other($0) } ?? .off
    }

    /// A link's own identity: its inode and when it was made, not its destination's.
    public static func mark(of link: String) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: link), a[.type] as? FileAttributeType == .typeSymbolicLink,
              let inode = a[.systemFileNumber] as? Int, let made = a[.creationDate] as? Date else { return nil }
        return "\(inode)-\(made.timeIntervalSince1970)"
    }

    /// Links the command without being asked, and returns the link it made. It makes none
    /// when any other mobclean, or a link left by one, is found, or no folder can take it:
    /// those are for the user to settle with the switch.
    public func linkByDefault() -> String? {
        guard let cli, status() == .off else { return nil }
        return try? makeLink(to: cli)
    }

    /// A new link in the first writable folder. It fails if something is already there.
    private func makeLink(to cli: String) throws -> String {
        guard let dir = folders.first(where: FileManager.default.isWritableFile(atPath:)) else {
            throw TerminalCommandError.noWritableFolder
        }
        do {
            try FileManager.default.createSymbolicLink(atPath: dir + "/mobclean", withDestinationPath: cli)
        } catch {
            throw TerminalCommandError.failed(error.localizedDescription)
        }
        return dir + "/mobclean"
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
        case .off: return .linked(try makeLink(to: cli))
        }
    }
}
