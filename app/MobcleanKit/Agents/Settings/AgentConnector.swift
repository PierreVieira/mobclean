import Foundation
import Observation

/// Settings > Agents: which agents are on this Mac, and the steps to connect and
/// disconnect them. It gives access in `AgentStore` and edits the agents' own settings.
@MainActor
@Observable
public final class AgentConnector {
    public enum Status: Hashable, Sendable {
        case notConnected
        case connected
        /// Its settings start mobclean from where it was, or from another copy of it.
        case elsewhere(oldIsThere: Bool)
        /// It has access, but its settings don't start mobclean.
        case linesMissing
        /// It has access, and its settings can't be read.
        case unknown(SettingsProblem)
        /// Set up by hand: mobclean doesn't know its settings.
        case byHand
    }

    public struct Row: Hashable, Sendable, Identifiable {
        public var id: String { connection.id }
        public var connection: AgentConnection
        /// Nil for one set up by hand.
        public var agent: SupportedAgent?
        /// Where its settings are, from `~`.
        public var file: String?
        public var status: Status

        public var isConnected: Bool { status != .notConnected }
    }

    /// What connecting writes, as it was when it was shown.
    public struct Plan: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            case add
            /// Our lines are there, with the path of another copy.
            case move
            /// There is a `mobclean` that starts something else.
            case replace
            /// Our lines are there already: nothing to write.
            case nothing
        }

        public let agent: SupportedAgent
        public let kind: Kind
        public let lines: [SettingsLine]
        /// The file doesn't exist yet.
        public let isNew: Bool
        let snapshot: SettingsFile.Snapshot
        let result: [UInt8]
    }

    /// Settings that can't be edited, and why.
    public struct Obstacle: Error, Hashable, Sendable {
        public let agent: SupportedAgent
        public let problem: SettingsProblem
    }

    /// What the sheet shows.
    public enum Step: Hashable, Sendable {
        case connect(Plan)
        case cantConnect(Obstacle)
        case connected(SupportedAgent)
        case disconnect(AgentConnection)
        /// Access is gone, and the lines are still in the agent's settings.
        case linesLeft(Obstacle)
        case setUp
        /// The command of one set up by hand.
        case command(AgentConnection)
        /// mobclean's own list of agents couldn't be written.
        case notSaved(AgentConnection)
    }

    public enum NameIssue: Hashable, Sendable { case invalid, taken }

    public private(set) var rows: [Row] = []
    public private(set) var step: Step?
    /// The file changed while its lines were on screen: these are the new ones.
    public private(set) var hasNewLines = false

    public let store: AgentStore
    public let helper: HelperPath

    @ObservationIgnored public var usage: UsageTracker?
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let applications: [URL]
    /// Where the `mobclean` command is linked, for settings that name it without a path.
    @ObservationIgnored private let commandFolders: [String]
    @ObservationIgnored private let copies: SettingsCopies
    /// The file as it was when its lines were last worked out.
    @ObservationIgnored private var stamp: SettingsFile.Stamp?
    /// How many times in a row the file couldn't be read while its lines were on screen.
    @ObservationIgnored private var failedLooks = 0

    /// `home` has no default: only the app itself gives the user's.
    public init(store: AgentStore, helper: HelperPath, home: URL, applications: [URL], commandFolders: [String] = [], directory: URL) {
        self.store = store
        self.helper = helper
        self.home = home
        self.applications = applications
        self.commandFolders = commandFolders
        copies = SettingsCopies(folder: directory.appendingPathComponent("agent-settings-copies", isDirectory: true))
    }

    // MARK: - What is there

    /// Reads the connections and the settings of the connected agents again. The pane does
    /// it when it shows: nothing is read at launch.
    public func refresh() {
        store.reload()
        let supported = SupportedAgent.allCases.compactMap { agent -> Row? in
            let isConnected = store.connection(agent.id) != nil
            guard isConnected || agent.isFound(home: home, applications: applications) else { return nil }
            let status = isConnected ? status(agent) : .notConnected
            // Set up by hand as "grok-build", before mobclean knew Grok Build: its settings
            // may be elsewhere, so it stays as it was.
            if agent == .grokBuild, status == .linesMissing, let connection = store.connection(agent.id) {
                return Row(connection: connection, status: .byHand)
            }
            return Row(connection: store.connection(agent.id) ?? agent.connection, agent: agent, file: path(agent), status: status)
        }
        let byHand = store.connections.filter { SupportedAgent(rawValue: $0.id) == nil }.map { Row(connection: $0, status: .byHand) }
        let new = supported + byHand
        if rows != new { rows = new }
    }

    private func status(_ agent: SupportedAgent) -> Status {
        do {
            let (_, document) = try read(agent)
            switch owner(document.entry, agent) {
            case .nobody, .another: return .linesMissing
            case .thisCopy: return .connected
            case .otherCopy(let path):
                // From a disk image, the other copy is the one to keep.
                guard helper.path != nil else { return .connected }
                return .elsewhere(oldIsThere: FileManager.default.isExecutableFile(atPath: path))
            }
        } catch {
            return .unknown(error)
        }
    }

    public func url(_ agent: SupportedAgent) -> URL { home.appendingPathComponent(agent.settingsPath) }
    public func path(_ agent: SupportedAgent) -> String { "~/" + agent.settingsPath }

    private func read(_ agent: SupportedAgent) throws(SettingsProblem) -> (SettingsFile.Snapshot, any SettingsDocument) {
        let snapshot = try SettingsFile(url: url(agent)).read()
        do {
            return (snapshot, try agent.document(snapshot.bytes ?? []))
        } catch let error as SettingsSyntaxError {
            throw .syntax(error)
        } catch let error as UneditableEntry {
            throw .uneditable(line: error.line)
        } catch {
            throw .unreadable(error.localizedDescription)
        }
    }

    private enum Owner { case nobody, thisCopy, otherCopy(String), another }

    /// An entry is mobclean's when it starts a mobclean.app's command as this agent, by its
    /// path or by a link to it, such as Homebrew's.
    private func owner(_ entry: FoundEntry?, _ agent: SupportedAgent) -> Owner {
        guard let entry else { return .nobody }
        guard let command = entry.command, entry.arguments == Self.arguments(agent.id) else { return .another }
        if command == helper.path || startsHelper(command) { return .thisCopy }
        return command.hasPrefix("/") && command.hasSuffix(HelperPath.inBundle) ? .otherCopy(command) : .another
    }

    private func startsHelper(_ command: String) -> Bool {
        guard let helper = helper.path else { return false }
        let files = FileManager.default
        let found = command.hasPrefix("/") ? command
            : command.contains("/") ? nil : commandFolders.lazy.map { $0 + "/" + command }.first(where: files.fileExists(atPath:))
        guard let found, files.fileExists(atPath: found) else { return false }
        return URL(fileURLWithPath: found).resolvingSymlinksInPath().path == URL(fileURLWithPath: helper).resolvingSymlinksInPath().path
    }

    // MARK: - Connect

    /// Shows what connecting this agent writes. It writes nothing.
    public func askToConnect(_ agent: SupportedAgent) {
        hasNewLines = false
        step = look(agent)
    }

    private func look(_ agent: SupportedAgent) -> Step? {
        // The screen says why it can't, instead of offering it.
        guard let path = helper.path else { return nil }
        failedLooks = 0
        // Before reading: a write in between shows the next time.
        stamp = SettingsFile(url: url(agent)).stamp
        do {
            return .connect(try plan(agent, path))
        } catch {
            return .cantConnect(Obstacle(agent: agent, problem: error))
        }
    }

    private func plan(_ agent: SupportedAgent, _ path: String) throws(SettingsProblem) -> Plan {
        let (snapshot, document) = try read(agent)
        let new = ServerEntry(command: path, arguments: Self.arguments(agent.id))
        let kind: Plan.Kind, change: SettingsChange
        switch owner(document.entry, agent) {
        case .nobody: (kind, change) = (.add, document.setting(new))
        case .another: (kind, change) = (.replace, document.setting(new))
        case .otherCopy: (kind, change) = (.move, document.moving(to: path) ?? document.setting(new))
        case .thisCopy:
            (kind, change) = (.nothing, SettingsChange(edits: [], lines: (document.entry?.lines ?? []).map { SettingsLine(.same, $0) }))
        }
        let result = change.applied(to: snapshot.bytes ?? [])
        // The result has to read back with the entry it was meant to have.
        guard let after = try? agent.document(result).entry, kind == .nothing || after.command == new.command, after.arguments == new.arguments else {
            throw .uneditable(line: 1)
        }
        return Plan(agent: agent, kind: kind, lines: change.lines, isNew: snapshot.bytes == nil, snapshot: snapshot, result: result)
    }

    /// Keeps the shown lines those of the file: some agents write theirs all the time.
    public func lookAgain() {
        guard case .connect(let shown) = step else { return }
        // The same file: nothing to read again.
        let agent = shown.agent, failed = failedLooks
        if failed == 0, SettingsFile(url: url(agent)).stamp == stamp { return }
        let now = look(agent)
        // Read halfway through a write, it has an error it won't have the next time.
        if case .cantConnect = now, failed < 2 {
            failedLooks = failed + 1
            return
        }
        guard now != step else { return }
        // Another part of the file changed: what is shown still holds.
        if case .connect(let new) = now, new.lines == shown.lines, new.kind == shown.kind { step = now; return }
        hasNewLines = true
        step = now
    }

    /// Writes what `plan` shows, after giving the agent access.
    public func connect(_ plan: Plan) {
        guard case .connect(let shown) = step else { return }
        // The lines on screen changed under the click.
        guard shown.lines == plan.lines, shown.kind == plan.kind else { return }
        let agent = plan.agent
        let before = store.connection(agent.id)
        do {
            // Access first: if this stops halfway, no agent has lines that don't work.
            try store.connect(agent.connection)
        } catch {
            step = .notSaved(agent.connection)
            return
        }
        do {
            if shown.kind != .nothing { try write(shown.result, over: shown.snapshot, of: agent) }
            step = .connected(agent)
            if before == nil { usage?.track(.agentConnected(agent.id)) }
        } catch {
            // Back to how it was. If even that fails, the agent shows as connected with
            // its lines missing, which offers to finish or to disconnect.
            if before == nil { try? store.disconnect(agent.id) }
            if error == .changed {
                hasNewLines = true
                step = look(agent)
            } else {
                step = .cantConnect(Obstacle(agent: agent, problem: error))
            }
        }
        refresh()
    }

    private func write(_ bytes: [UInt8], over snapshot: SettingsFile.Snapshot, of agent: SupportedAgent) throws(SettingsProblem) {
        let file = url(agent)
        try SettingsFile(url: file).write(bytes, over: snapshot) { [copies] in
            try copies.save($0, of: agent.id, fileExtension: file.pathExtension)
        }
        copies.dropOld(of: agent.id)
    }

    // MARK: - Disconnect

    public func askToDisconnect(_ connection: AgentConnection) { step = .disconnect(connection) }

    /// Takes the access away first, whatever happens to the agent's settings after.
    public func disconnect(_ connection: AgentConnection) {
        do {
            try store.disconnect(connection.id)
        } catch {
            step = .notSaved(connection)
            return
        }
        usage?.track(.agentDisconnected(connection.id))
        step = nil
        if let agent = SupportedAgent(rawValue: connection.id) { removeLines(agent) }
        refresh()
    }

    /// Tries again to take mobclean's lines out of the settings of an agent with no access.
    public func removeLines(_ agent: SupportedAgent) {
        // Something may write the file at the same time; the edit is only ours.
        var problem = takeLinesOut(agent)
        var attempts = 1
        while problem == .changed, attempts < 3 {
            problem = takeLinesOut(agent)
            attempts += 1
        }
        step = problem.map { .linesLeft(Obstacle(agent: agent, problem: $0)) }
    }

    /// Why our lines are still there; nil when they aren't.
    private func takeLinesOut(_ agent: SupportedAgent) -> SettingsProblem? {
        do {
            let (snapshot, document) = try read(agent)
            switch owner(document.entry, agent) {
            // What starts something else was never mobclean's to take out.
            case .nobody, .another: return nil
            case .thisCopy, .otherCopy: break
            }
            guard let change = document.removing() else { return nil }
            try write(change.applied(to: snapshot.bytes ?? []), over: snapshot, of: agent)
            return nil
        } catch {
            return error
        }
    }

    // MARK: - By hand

    public func askToSetUp() { step = .setUp }
    public func showCommand(_ connection: AgentConnection) { step = .command(connection) }

    /// The id a name suggests: "My Agent" is `my-agent`.
    public static func suggestedID(_ name: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
        let words = plain.lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
        return String(words.joined(separator: "-").prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    public func issue(id: String) -> NameIssue? {
        guard AgentConnection.isValid(id: id) else { return .invalid }
        // The names of the agents mobclean knows are for them.
        return store.connection(id) != nil || SupportedAgent(rawValue: id) != nil ? .taken : nil
    }

    /// Gives access to an agent whose settings the user edits.
    public func setUp(name: String, id: String) {
        let connection = AgentConnection(id: id, name: name.onOneLine)
        guard issue(id: id) == nil, !connection.name.isEmpty else { return }
        do {
            try store.connect(connection)
            usage?.track(.agentConnected(connection.id))
            step = nil
        } catch {
            step = .notSaved(connection)
        }
        refresh()
    }

    public static func arguments(_ id: String) -> [String] { ["mcp", "--agent", id] }

    /// The whole command, to paste where a shell reads it.
    public func commandLine(_ id: String) -> String? {
        helper.path.map { path in
            let isPlain = path.range(of: #"^[A-Za-z0-9_@%+=:,./-]+$"#, options: .regularExpression) != nil
            let first = isPlain ? path : "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
            return ([first] + Self.arguments(id)).joined(separator: " ")
        }
    }

    public func close() {
        step = nil
        hasNewLines = false
        refresh()
    }
}
