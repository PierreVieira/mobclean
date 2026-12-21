import Foundation
import Observation

/// mobclean's data folder, as the CLI finds it (internal/scan/history.go, DataDir).
public enum MobcleanFolder {
    public static func url(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["MOBCLEAN_HOME"], !dir.isEmpty { return URL(fileURLWithPath: dir, isDirectory: true) }
        return home(environment: environment).appendingPathComponent("Library/Application Support/mobclean", isDirectory: true)
    }

    /// The user's home folder. A run with another `HOME` stays inside it.
    public static func home(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory(), isDirectory: true)
    }
}

/// An agent the user connected: what its settings start is `mobclean mcp --agent ID`.
public struct AgentConnection: Codable, Hashable, Sendable, Identifiable {
    /// Such as `claude-code`: lowercase letters, digits and single hyphens, 64 at most.
    public var id: String
    /// What approvals and the history call it, such as "Claude Code".
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The name on one short line, for the screens that ask to approve something. The file
    /// it comes from can be written by others.
    public var displayName: String {
        let name = self.name.onOneLine
        return name.isEmpty ? id : name.count <= 40 ? name : name.prefix(39) + "…"
    }

    /// What `mobclean mcp --agent` takes.
    public static func isValid(id: String) -> Bool {
        id.utf8.count <= 64 && id.range(of: "^[a-z0-9]+(-[a-z0-9]+)*\\z", options: .regularExpression) != nil
    }
}

/// The agents connected to mobclean, and what the app tells their servers: the file
/// `agents.json` (docs/agent-socket.md). Servers read it before every call, with the
/// app closed too. Only the app writes it.
@MainActor
@Observable
public final class AgentStore {
    public enum StoreError: Error, Hashable, Sendable {
        case invalidID(String)
        /// The file is damaged or of a newer version. It is left as it is, so nothing in
        /// it is lost, and no agent has access meanwhile.
        case unreadable
    }

    struct File: Codable, Hashable {
        struct Scan: Codable, Hashable {
            var folders: [String] = []
            var devicePrefixes: [String] = []

            enum CodingKeys: String, CodingKey {
                case folders
                case devicePrefixes = "device_prefixes"
            }

            init(folders: [String] = [], devicePrefixes: [String] = []) {
                self.folders = folders
                self.devicePrefixes = devicePrefixes
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
                devicePrefixes = try c.decodeIfPresent([String].self, forKey: .devicePrefixes) ?? []
            }
        }

        static let version = 1
        var version = File.version
        var connections: [AgentConnection] = []
        var scan = Scan()

        init() {}

        /// Only the version must be there, as for the server.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version)
            connections = try c.decodeIfPresent([AgentConnection].self, forKey: .connections) ?? []
            scan = try c.decodeIfPresent(Scan.self, forKey: .scan) ?? Scan()
        }
    }

    public private(set) var connections: [AgentConnection] = []
    /// The file is there and can't be read.
    public private(set) var isUnreadable = false
    /// `agents.json`, to show it when it can't be read.
    public var fileURL: URL { url }
    /// Told when a connection goes, after it did: its open requests are canceled then.
    @ObservationIgnored var onDisconnect: ((String) -> Void)?

    @ObservationIgnored private let url: URL
    @ObservationIgnored private var file = File()

    public init(directory: URL) {
        url = directory.appendingPathComponent("agents.json")
        reload()
    }

    /// Reads the file again: another copy of the app can have changed it. An agent that is
    /// gone from it was disconnected, here too.
    public func reload() {
        let before = connections
        do {
            file = try read()
            isUnreadable = false
        } catch {
            file = File()
            isUnreadable = true
        }
        guard connections != file.connections else { return }
        connections = file.connections
        for old in before where connection(old.id) == nil { onDisconnect?(old.id) }
    }

    public func connection(_ id: String) -> AgentConnection? { connections.first { $0.id == id } }

    /// Lets an agent in, or renames one that is.
    public func connect(_ connection: AgentConnection) throws {
        guard AgentConnection.isValid(id: connection.id) else { throw StoreError.invalidID(connection.id) }
        try change { file in
            if let i = file.connections.firstIndex(where: { $0.id == connection.id }) {
                file.connections[i] = connection
            } else {
                file.connections.append(connection)
            }
        }
    }

    /// Takes an agent's access away: a session it has open loses it on its next call.
    public func disconnect(_ id: String) throws {
        try change { $0.connections.removeAll { $0.id == id } }
        onDisconnect?(id)
    }

    /// The folders and prefixes a scan uses when the agent names no folder.
    func setScan(folders: [String], devicePrefixes: [String]) throws {
        try change { $0.scan = File.Scan(folders: folders, devicePrefixes: devicePrefixes) }
    }

    private func change(_ edit: (inout File) -> Void) throws {
        reload()
        guard !isUnreadable else { throw StoreError.unreadable }
        var new = file
        edit(&new)
        guard new != file else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(new)
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        // Private from its first byte, and whole from the first time it has its name.
        let draft = folder.appendingPathComponent(".agents-\(UUID().uuidString)")
        guard files.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(draft.path, url.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? files.removeItem(at: draft)
            throw error
        }
        file = new
        connections = new.connections
    }

    private func read() throws -> File {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return File()
        }
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.version == File.version else { throw StoreError.unreadable }
        return file
    }
}

extension String {
    /// Without line breaks and the invisible characters that reorder or hide text: a name
    /// read from the disk must not look like something else where the user approves it.
    public var onOneLine: String {
        let shown = unicodeScalars.map { scalar -> Character in
            // Joiners stay: emoji sequences and some scripts need them.
            if scalar == "\u{200C}" || scalar == "\u{200D}" { return Character(scalar) }
            return switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: " "
            default: Character(scalar)
            }
        }
        return String(shown).split(separator: " ").joined(separator: " ")
    }
}
