import Foundation
import Observation

/// What agents can ask this app, put together: the connections, the socket and the
/// requests. One for the app's life.
@MainActor
@Observable
public final class AgentService {
    public enum Status: Hashable, Sendable {
        case off
        case listening
        /// Another copy of mobclean takes the requests; this one does when it quits.
        case anotherCopy
        case failed(String)
    }

    public let store: AgentStore
    public let requests: AgentRequests
    /// Settings > Agents.
    public let connector: AgentConnector
    public private(set) var status: Status = .off

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let retry: Duration
    @ObservationIgnored private var socket: AgentSocket?
    @ObservationIgnored private var watchesFolders = false
    @ObservationIgnored private var fixtures: [FixtureRequest] = []
    @ObservationIgnored private var starting: Task<Void, Never>?

    /// `helper` is the CLI inside the app: the only program that can ask. `home` is where
    /// the agents' settings are.
    public convenience init(scanner: any ScannerClient, preferences: Preferences, helper: URL, home: URL = MobcleanFolder.home(),
                            directory: URL = MobcleanFolder.url()) {
        self.init(scanner: scanner, preferences: preferences, directory: directory, check: .bundled(helper: helper), home: home,
                  path: HelperPath(),
                  applications: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")],
                  commandFolders: TerminalCommandInstaller.defaultFolders(home: home.path))
    }

    /// For previews and e2e: the requests of a JSON file arrive as if agents had sent them,
    /// and wait for the user like any other. It listens to nobody and keeps its files in a
    /// temporary folder. It takes a `FixtureScanner` only, which removes nothing real.
    ///
    /// `home` is a folder with agents' settings, and with the `agents.json` to start from:
    /// what is connected and disconnected is a copy of it.
    public convenience init(scanner: FixtureScanner, preferences: Preferences, requests file: URL?, home: URL? = nil) throws {
        let fixtures = try file.map { try JSONDecoder().decode([FixtureRequest].self, from: Data(contentsOf: $0)) } ?? []
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("mobclean-agents-\(UUID().uuidString)", isDirectory: true)
        let copy = folder.appendingPathComponent("home", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        if let home {
            try files.copyItem(at: home, to: copy)
            try? files.moveItem(at: copy.appendingPathComponent("agents.json"), to: folder.appendingPathComponent("agents.json"))
        }
        self.init(scanner: scanner, preferences: preferences, directory: folder, check: PeerCheck { _ in "fixtures answer nobody" },
                  home: copy, path: .usable("/Applications/mobclean.app/Contents/Helpers/mobclean"))
        socket = nil
        self.fixtures = fixtures
        for f in fixtures where store.connection(f.agent.id) == nil { try store.connect(f.agent) }
    }

    struct FixtureRequest: Decodable {
        var agent: AgentConnection
        /// `restore` or `recreate`; missing: `clean`.
        var op: String?
        var ids: [String]
        /// How long after the launch it arrives.
        var after_ms: Int?
        /// It arrives once the user lets safe items go without asking.
        var once_without_asking: Bool?
    }

    init(scanner: any ScannerClient, preferences: Preferences, directory: URL, check: PeerCheck, home: URL? = nil,
         path: HelperPath = .missing, applications: [URL] = [], commandFolders: [String] = [], retry: Duration = .seconds(15)) {
        self.preferences = preferences
        self.retry = retry
        store = AgentStore(directory: directory)
        // Without a home, one of its own: never the user's by accident.
        connector = AgentConnector(store: store, helper: path, home: home ?? directory.appendingPathComponent("home"),
                                   applications: applications, commandFolders: commandFolders, directory: directory)
        requests = AgentRequests(scanner: scanner, preferences: preferences)
        store.onDisconnect = { [weak requests] in requests?.cancel(agent: $0) }
        requests.beforeApproving = { [weak store] in store?.reload() }
        requests.isConnected = { [weak store] in store?.connection($0) != nil }
        socket = AgentSocket(directory: directory, check: check) { [weak self] call in
            await self?.answer(call) ?? AgentReply(error: .notReady)
        }
    }

    /// Takes requests from now on, and tells servers the project folders.
    public func start() {
        for f in fixtures {
            Task {
                try? await Task.sleep(for: .milliseconds(f.after_ms ?? 0))
                while f.once_without_asking == true, !preferences.agentsRemoveWithoutAsking { try? await Task.sleep(for: .milliseconds(100)) }
                _ = try? requests.submit(f.op.flatMap(AgentRequest.Purpose.init) ?? .clean, ids: f.ids, from: f.agent)
            }
        }
        fixtures = []
        guard starting == nil, let socket else { return }
        starting = Task { [weak self, retry] in
            while !Task.isCancelled {
                do {
                    try socket.start()
                    self?.status = .listening
                    self?.shareFolders()
                    return
                } catch {
                    let status: Status = error as? AgentSocket.SocketError == .inUse ? .anotherCopy : .failed(String(describing: error))
                    if self?.status != status {
                        self?.status = status
                        AgentSocket.log.error("agents can't ask this copy of mobclean: \(String(describing: error), privacy: .public)")
                    }
                }
                try? await Task.sleep(for: retry)
            }
        }
    }

    public func stop() {
        starting?.cancel()
        starting = nil
        socket?.stop()
        status = .off
    }

    /// A scan that names no folder uses the app's: written now, and when they change. Only
    /// the copy that answers agents writes them.
    private func shareFolders() {
        guard status == .listening else { return }
        if !watchesFolders {
            watchesFolders = true
            withObservationTracking {
                _ = (preferences.projectFolders, preferences.scanOptions.devicePrefixes)
            } onChange: { [weak self] in
                Task { @MainActor in
                    self?.watchesFolders = false
                    self?.shareFolders()
                }
            }
        }
        let (folders, prefixes) = (preferences.projectFolders, preferences.scanOptions.devicePrefixes)
        // A damaged file is left alone; `store.isUnreadable` says so.
        try? store.setScan(folders: folders, devicePrefixes: prefixes)
    }

    /// Every call is checked against the connections as they are now.
    func answer(_ call: AgentCall) async -> AgentReply {
        guard preferences.onboarded else { return AgentReply(error: .notReady) }
        store.reload()
        guard let agent = store.connection(call.connection) else { return AgentReply(error: .notConnected(call.connection)) }
        switch call.operation {
        case .clean(let ids):
            do {
                return AgentReply(request: .init(try requests.submit(ids: ids, from: agent)))
            } catch {
                return AgentReply(error: error)
            }
        case .bringBack(let purpose, let id):
            do {
                return AgentReply(request: .init(try requests.submit(purpose, ids: [id], from: agent)))
            } catch {
                return AgentReply(error: error)
            }
        case .status(let id, let wait):
            guard let r = await requests.settled(id, agent: agent.id, wait: wait) else { return AgentReply(error: .unknownRequest) }
            return AgentReply(request: .init(r))
        }
    }
}
